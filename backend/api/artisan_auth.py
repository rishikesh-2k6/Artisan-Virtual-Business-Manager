"""Artisan accounts: sign-up, login and profile, on Amazon Cognito + DynamoDB.

- The Cognito username is the artisan's mobile number in E.164 form (+91XXXXXXXXXX).
  Accounts are created by this Lambda (AdminCreateUser + a permanent password), so the
  user pool does not allow public sign-up and no SMS or email is needed.
- Phone ownership is checked in the app with a test-mode OTP (no SMS budget). Real SMS
  OTP needs a DLT-registered sender; see AWS_SETUP.md.
- Only the last 4 digits of Aadhaar reach the server; the app checks the full number
  (format + Verhoeff checksum) on the phone and never sends it.
- The profile lives in the catalog table: PK=ARTISAN#<phone>, SK=PROFILE.
- Every other artisan route is protected by the API Gateway JWT authorizer; the phone
  is read from the verified token (`artisan_phone_from_claims`), never from a header.
"""

from __future__ import annotations

import os
import re
import secrets
import string
from datetime import datetime, timezone
from typing import Any

PHONE_RE = re.compile(r"^\+91[6-9]\d{9}$")
CRAFTS = ("occ_weaver", "occ_potter", "occ_wood", "occ_embroidery", "occ_metal", "occ_painter")
PROFILE_FIELDS = ("name", "craft", "language", "district", "state")
MAX_NAME = 60


class AuthError(Exception):
    def __init__(self, status: int, code: str, message: str):
        super().__init__(message)
        self.status = status
        self.code = code


def _now() -> str:
    return datetime.now(timezone.utc).isoformat()


def normalize_phone(raw: Any) -> str:
    digits = re.sub(r"\D", "", str(raw or ""))
    if len(digits) == 10:
        digits = "91" + digits
    phone = "+" + digits
    if not PHONE_RE.match(phone):
        raise AuthError(400, "invalid_phone", "Enter a valid 10-digit Indian mobile number.")
    return phone


def _check_password(password: str) -> None:
    if len(password) < 8 or not re.search(r"[A-Za-z]", password) or not re.search(r"\d", password):
        raise AuthError(400, "weak_password", "Password needs at least 8 characters, with letters and numbers.")
    if len(password) > 128:
        raise AuthError(400, "weak_password", "Password is too long.")


def _clean_text(value: Any, limit: int) -> str:
    text = re.sub(r"[\x00-\x1f<>]", "", str(value or "")).strip()
    return text[:limit]


def _config() -> tuple[str, str, str]:
    pool = os.environ.get("ARTISAN_USER_POOL_ID", "")
    client = os.environ.get("ARTISAN_USER_POOL_CLIENT_ID", "")
    if not pool or not client:
        raise AuthError(503, "auth_not_configured", "Artisan login is not configured on this server.")
    return pool, client, os.environ.get("AWS_REGION", "ap-south-1")


def _cognito(region: str) -> Any:
    import boto3

    return boto3.client("cognito-idp", region_name=region)


def _tokens(result: dict[str, Any], refresh_token: str | None = None) -> dict[str, Any]:
    auth = result.get("AuthenticationResult") or {}
    if not auth.get("IdToken"):
        raise AuthError(401, "login_failed", "Login could not be completed.")
    return {
        "idToken": auth["IdToken"],
        "refreshToken": auth.get("RefreshToken") or refresh_token or "",
        "expiresIn": int(auth.get("ExpiresIn") or 3600),
    }


def _error_code(exc: Exception) -> str:
    return str(getattr(exc, "response", {}).get("Error", {}).get("Code", ""))


# --------------------------------------------------------------------------- profile
def profile_key(phone: str) -> dict[str, str]:
    return {"PK": f"ARTISAN#{phone}", "SK": "PROFILE"}


def public_profile(item: dict[str, Any] | None, phone: str) -> dict[str, Any]:
    item = item or {}
    return {
        "phone": phone,
        "name": item.get("name", ""),
        "craft": item.get("craft", ""),
        "language": item.get("language", "en"),
        "district": item.get("district", ""),
        "state": item.get("state", ""),
        "aadhaarLast4": item.get("aadhaarLast4", ""),
        "accountStatus": item.get("accountStatus", "ACTIVE"),
        "createdAt": item.get("createdAt", ""),
    }


def get_profile(table: Any, phone: str) -> dict[str, Any]:
    item = table.get_item(Key=profile_key(phone)).get("Item")
    return public_profile(item, phone)


def update_profile(table: Any, phone: str, body: dict[str, Any]) -> dict[str, Any]:
    updates: dict[str, Any] = {}
    if "name" in body:
        name = _clean_text(body.get("name"), MAX_NAME)
        if len(name) < 2:
            raise AuthError(400, "invalid_name", "Enter your name.")
        updates["name"] = name
    if "craft" in body:
        if body.get("craft") not in CRAFTS:
            raise AuthError(400, "invalid_craft", "Choose your craft.")
        updates["craft"] = body["craft"]
    for key in ("language", "district", "state"):
        if key in body:
            updates[key] = _clean_text(body.get(key), 40)
    if not updates:
        return get_profile(table, phone)
    updates["updatedAt"] = _now()
    names = {f"#{k}": k for k in updates}
    values = {f":{k}": v for k, v in updates.items()}
    table.update_item(
        Key=profile_key(phone),
        UpdateExpression="SET " + ", ".join(f"#{k} = :{k}" for k in updates),
        ExpressionAttributeNames=names,
        ExpressionAttributeValues=values,
    )
    return get_profile(table, phone)


# --------------------------------------------------------------------------- auth
def signup(table: Any, body: dict[str, Any]) -> dict[str, Any]:
    pool, client_id, region = _config()
    phone = normalize_phone(body.get("phone"))
    password = str(body.get("password") or "")
    _check_password(password)
    name = _clean_text(body.get("name"), MAX_NAME)
    if len(name) < 2:
        raise AuthError(400, "invalid_name", "Enter your name.")
    craft = str(body.get("craft") or "")
    if craft not in CRAFTS:
        raise AuthError(400, "invalid_craft", "Choose your craft.")
    last4 = re.sub(r"\D", "", str(body.get("aadhaarLast4") or ""))
    if len(last4) != 4:
        raise AuthError(400, "invalid_aadhaar", "Aadhaar check is missing.")

    cognito = _cognito(region)
    try:
        cognito.admin_create_user(
            UserPoolId=pool,
            Username=phone,
            MessageAction="SUPPRESS",  # no SMS/email: the password is set right below
            TemporaryPassword="Tmp1" + "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(16)),
            UserAttributes=[{"Name": "name", "Value": name}],
        )
    except Exception as exc:
        if _error_code(exc) == "UsernameExistsException":
            raise AuthError(409, "account_exists", "An account with this mobile number already exists. Please log in.") from exc
        if _error_code(exc) == "InvalidPasswordException":
            raise AuthError(400, "weak_password", "Password needs at least 8 characters, with letters and numbers.") from exc
        raise
    try:
        cognito.admin_set_user_password(UserPoolId=pool, Username=phone, Password=password, Permanent=True)
    except Exception as exc:
        cognito.admin_delete_user(UserPoolId=pool, Username=phone)  # do not leave a half-made account
        if _error_code(exc) == "InvalidPasswordException":
            raise AuthError(400, "weak_password", "Password needs at least 8 characters, with letters and numbers.") from exc
        raise

    now = _now()
    table.put_item(Item={
        **profile_key(phone),
        "name": name,
        "craft": craft,
        "language": _clean_text(body.get("language") or "en", 10),
        "district": _clean_text(body.get("district"), 40),
        "state": _clean_text(body.get("state"), 40),
        "aadhaarLast4": last4,
        "phoneVerification": "TEST_OTP",
        "accountStatus": "ACTIVE",
        "createdAt": now,
        "updatedAt": now,
    })
    result = login({"phone": phone, "password": password}, table)
    result["created"] = True
    return result


def login(body: dict[str, Any], table: Any) -> dict[str, Any]:
    _, client_id, region = _config()
    phone = normalize_phone(body.get("phone"))
    password = str(body.get("password") or "")
    if not password:
        raise AuthError(400, "missing_password", "Enter your password.")
    try:
        result = _cognito(region).initiate_auth(
            ClientId=client_id,
            AuthFlow="USER_PASSWORD_AUTH",
            AuthParameters={"USERNAME": phone, "PASSWORD": password},
        )
    except Exception as exc:
        code = _error_code(exc)
        if code in ("NotAuthorizedException", "UserNotFoundException"):
            if "disabled" in str(exc).lower():
                raise AuthError(403, "account_blocked", "This account is blocked. Please contact SAHAJ support.") from exc
            raise AuthError(401, "login_failed", "Wrong mobile number or password.") from exc
        if code == "TooManyRequestsException" or code == "LimitExceededException":
            raise AuthError(429, "too_many_attempts", "Too many tries. Please wait a few minutes.") from exc
        raise
    tokens = _tokens(result)
    return {**tokens, "profile": get_profile(table, phone)}


def refresh(body: dict[str, Any]) -> dict[str, Any]:
    _, client_id, region = _config()
    token = str(body.get("refreshToken") or "")
    if not token:
        raise AuthError(400, "missing_token", "refreshToken is required.")
    try:
        result = _cognito(region).initiate_auth(
            ClientId=client_id, AuthFlow="REFRESH_TOKEN_AUTH", AuthParameters={"REFRESH_TOKEN": token})
    except Exception as exc:
        if _error_code(exc) == "NotAuthorizedException":
            raise AuthError(401, "session_expired", "Please log in again.") from exc
        raise
    return _tokens(result, refresh_token=token)


def set_account_enabled(table: Any, phone: str, enabled: bool, admin: str) -> dict[str, Any]:
    """Admin: block or unblock an artisan (Cognito sign-in + profile flag)."""
    pool, _, region = _config()
    phone = normalize_phone(phone)
    cognito = _cognito(region)
    try:
        if enabled:
            cognito.admin_enable_user(UserPoolId=pool, Username=phone)
        else:
            cognito.admin_disable_user(UserPoolId=pool, Username=phone)
            cognito.admin_user_global_sign_out(UserPoolId=pool, Username=phone)
    except Exception as exc:
        if _error_code(exc) == "UserNotFoundException":
            raise AuthError(404, "not_found", "This artisan has no login account.") from exc
        raise
    table.update_item(
        Key=profile_key(phone),
        UpdateExpression="SET accountStatus = :s, accountStatusBy = :by, updatedAt = :t",
        ExpressionAttributeValues={":s": "ACTIVE" if enabled else "BLOCKED", ":by": admin, ":t": _now()},
    )
    return get_profile(table, phone)


def delete_account(table: Any, phone: str, media: tuple[Any, str]) -> dict[str, Any]:
    """Artisan deletes their own account (Play Store + DPDP Act requirement).

    Removes the login, the profile, every product and its photos/audio, and usage
    counters. Orders stay: buyers and India Post still need them.
    """
    from boto3.dynamodb.conditions import Key

    pool, _, region = _config() if os.environ.get("ARTISAN_AUTH", "").lower() == "cognito" else ("", "", "")
    items: list[dict[str, Any]] = []
    kwargs: dict[str, Any] = {"KeyConditionExpression": Key("PK").eq(f"ARTISAN#{phone}")}
    while True:
        resp = table.query(**kwargs)
        items.extend(resp.get("Items", []))
        if "LastEvaluatedKey" not in resp:
            break
        kwargs["ExclusiveStartKey"] = resp["LastEvaluatedKey"]
    s3, bucket = media
    keys = []
    deleted = 0
    with table.batch_writer() as batch:
        for x in items:
            sk = str(x.get("SK", ""))
            if sk.startswith("ORDER#"):
                continue
            for k in ("rawImageKey", "studioImageKey", "readbackAudioKey", "audioKey"):
                if x.get(k):
                    keys.append(str(x[k]))
            keys.extend(str(k) for k in (x.get("rawImageKeys") or []) if k)
            batch.delete_item(Key={"PK": x["PK"], "SK": x["SK"]})
            deleted += 1
    for key in keys:
        if bucket and s3 is not None:
            try:
                s3.delete_object(Bucket=bucket, Key=key)
            except Exception:  # a missing photo must not stop the deletion
                pass
    if pool:
        try:
            _cognito(region).admin_delete_user(UserPoolId=pool, Username=phone)
        except Exception as exc:
            if _error_code(exc) != "UserNotFoundException":
                raise
    return {"deleted": True, "items": deleted, "files": len(keys)}


def artisan_phone_from_claims(event: dict[str, Any]) -> str | None:
    """The phone of the logged-in artisan, from the token API Gateway already verified."""
    claims = ((event.get("requestContext") or {}).get("authorizer") or {}).get("jwt", {}).get("claims") or {}
    username = str(claims.get("cognito:username") or "")
    return username if PHONE_RE.match(username) else None
