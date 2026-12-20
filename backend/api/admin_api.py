"""SAHAJ admin API: verify listings, manage products, orders and artisans.

Every /admin/* route sits behind the API Gateway Cognito JWT authorizer (template.yaml).
This module re-checks that the caller is in the Cognito group "admins".
"""

from __future__ import annotations

from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
from typing import Any, Callable

from boto3.dynamodb.conditions import Attr, Key

import artisan_auth

ADMIN_GROUP = "admins"
VERIFICATION_STATES = ("PENDING", "VERIFIED", "REJECTED")
ORDER_STATUSES = ("RECEIVED", "CONFIRMED", "PREPARING", "READY_FOR_PICKUP", "SHIPPED", "DELIVERED", "CANCELLED")
# Older orders use these; the portal shows them under the nearest step of the chain.
LEGACY_ORDER_STATUS = {"DISPATCHED_INDIA_POST": "SHIPPED"}
EDITABLE_TEXT = ("titleEn", "titleHi", "titleLocal", "category", "craftCategory", "material", "dimensions")
EDITABLE_LISTS = ("descEn", "descHi", "descLocal", "tags")
MAX_TEXT = 300


def _claims(event: dict[str, Any]) -> dict[str, Any]:
    return ((event.get("requestContext") or {}).get("authorizer") or {}).get("jwt", {}).get("claims") or {}


def _groups(claims: dict[str, Any]) -> list[str]:
    raw = claims.get("cognito:groups", [])
    if isinstance(raw, list):
        return [str(g) for g in raw]
    # HTTP API passes array claims as a string such as "[admins]" or "[admins editors]".
    return [g for g in str(raw).strip("[]").replace(",", " ").split() if g]


def admin_identity(event: dict[str, Any]) -> str | None:
    """Returns the admin's email/username, or None if the caller is not an admin."""
    claims = _claims(event)
    if ADMIN_GROUP not in _groups(claims):
        return None
    return str(claims.get("email") or claims.get("cognito:username") or claims.get("sub") or "admin")


def _now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _scan_all(table: Any, **kwargs: Any) -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    while True:
        resp = table.scan(**kwargs)
        items.extend(resp.get("Items", []))
        if "LastEvaluatedKey" not in resp:
            return items
        kwargs["ExclusiveStartKey"] = resp["LastEvaluatedKey"]


def _product_key(body: dict[str, Any]) -> dict[str, str]:
    phone = str(body.get("artisanPhone") or "").strip()
    product_id = str(body.get("productId") or "").strip()
    if not phone or not product_id:
        raise ValueError("artisanPhone and productId are required.")
    return {"PK": f"ARTISAN#{phone}", "SK": f"PRODUCT#{product_id}"}


def _phone_from_pk(pk: str) -> str:
    return pk.split("#", 1)[1] if "#" in pk else pk


def _verification(item: dict[str, Any]) -> str:
    v = item.get("verificationStatus")
    if v in VERIFICATION_STATES:
        return v
    return "PENDING" if item.get("status") == "APPROVED" else "NOT_SUBMITTED"


def handle_admin(
    method: str,
    path: str,
    event: dict[str, Any],
    body: dict[str, Any],
    table: Any,
    presign: Callable[[str | None], str],
    to_native: Callable[[Any], Any],
    respond: Callable[[int, Any], dict[str, Any]],
) -> dict[str, Any]:
    admin = admin_identity(event)
    if admin is None:
        return respond(403, {"error": "Admin access only."})

    try:
        if method == "GET" and path == "/admin/stats":
            return respond(200, _stats(table, to_native))
        if method == "GET" and path == "/admin/listings":
            params = event.get("queryStringParameters") or {}
            return respond(200, _list_listings(table, params, presign, to_native))
        if method == "POST" and path == "/admin/listings/verify":
            return respond(200, _verify(table, body, admin, presign, to_native))
        if method == "POST" and path == "/admin/listings/update":
            return respond(200, _update(table, body, admin, presign, to_native))
        if method == "POST" and path == "/admin/listings/delete":
            table.delete_item(Key=_product_key(body), ConditionExpression="attribute_exists(PK)")
            return respond(200, {"deleted": True})
        if method == "GET" and path == "/admin/orders":
            return respond(200, _list_orders(table, presign, to_native))
        if method == "POST" and path == "/admin/orders/status":
            return respond(200, _order_status(table, body, admin, to_native))
        if method == "GET" and path == "/admin/artisans":
            return respond(200, _artisans(table, to_native))
        if method == "GET" and path == "/admin/artisan":
            phone = str((event.get("queryStringParameters") or {}).get("phone") or "").strip()
            return respond(200, _artisan_detail(table, phone, presign, to_native))
        if method == "POST" and path == "/admin/artisans/status":
            enabled = body.get("enabled")
            if not isinstance(enabled, bool):
                raise ValueError("enabled must be true or false.")
            profile = artisan_auth.set_account_enabled(table, str(body.get("artisanPhone") or ""), enabled, admin)
            return respond(200, {"profile": profile})
    except artisan_auth.AuthError as exc:
        return respond(exc.status, {"error": str(exc)})
    except ValueError as exc:
        return respond(400, {"error": str(exc)})
    except table.meta.client.exceptions.ConditionalCheckFailedException:
        return respond(404, {"error": "Item not found."})
    return respond(404, {"error": f"Admin route not found: {method} {path}"})


def _stats(table: Any, to_native: Callable[[Any], Any]) -> dict[str, Any]:
    items = [to_native(x) for x in _scan_all(table, FilterExpression=Attr("PK").begins_with("ARTISAN#"))]
    products = [x for x in items if str(x.get("SK", "")).startswith("PRODUCT#")]
    orders = [x for x in items if str(x.get("SK", "")).startswith("ORDER#")]
    by_verification: dict[str, int] = {}
    for p in products:
        by_verification[_verification(p)] = by_verification.get(_verification(p), 0) + 1
    by_order_status: dict[str, int] = {}
    for o in orders:
        s = LEGACY_ORDER_STATUS.get(o.get("status"), o.get("status") or "RECEIVED")
        by_order_status[s] = by_order_status.get(s, 0) + 1
    return {
        "artisans": len({x["PK"] for x in items}),
        "products": len(products),
        "drafts": sum(1 for p in products if p.get("status") != "APPROVED"),
        "verification": by_verification,
        "orders": len(orders),
        "orderStatus": by_order_status,
        "orderValueInr": sum(float(o.get("totalAmountInr") or 0) for o in orders),
    }


def _decorate_product(item: dict[str, Any], presign: Callable[[str | None], str]) -> dict[str, Any]:
    item["artisanPhone"] = _phone_from_pk(item.get("PK", ""))
    item["verificationStatus"] = _verification(item)
    item["studioImageUrl"] = presign(item.get("studioImageKey"))
    item["rawImageUrl"] = presign(item.get("rawImageKey"))
    item["readbackAudioUrl"] = presign(item.get("readbackAudioKey"))
    return item


def _list_listings(table: Any, params: dict[str, Any], presign: Callable[[str | None], str],
                   to_native: Callable[[Any], Any]) -> dict[str, Any]:
    want = str(params.get("verification") or "PENDING").upper()
    items = [to_native(x) for x in _scan_all(table, FilterExpression=Attr("SK").begins_with("PRODUCT#"))]
    items = [_decorate_product(x, presign) for x in items]
    if want == "DRAFT":
        items = [x for x in items if x["verificationStatus"] == "NOT_SUBMITTED"]
    elif want != "ALL":
        items = [x for x in items if x["verificationStatus"] == want]
    items.sort(key=lambda x: str(x.get("approvedAt") or x.get("createdAt") or ""), reverse=True)
    return {"items": items, "count": len(items)}


def _verify(table: Any, body: dict[str, Any], admin: str, presign: Callable[[str | None], str],
            to_native: Callable[[Any], Any]) -> dict[str, Any]:
    decision = str(body.get("decision") or "").upper()
    if decision not in ("VERIFIED", "REJECTED", "PENDING"):
        raise ValueError("decision must be VERIFIED, REJECTED or PENDING.")
    note = str(body.get("note") or "").strip()[:MAX_TEXT]
    if decision == "REJECTED" and not note:
        raise ValueError("Give the artisan a reason when rejecting a listing.")
    resp = table.update_item(
        Key=_product_key(body),
        UpdateExpression="SET verificationStatus = :v, verificationNote = :n, verifiedBy = :by, verifiedAt = :ts",
        ConditionExpression="attribute_exists(PK)",
        ExpressionAttributeValues={":v": decision, ":n": note, ":by": admin, ":ts": _now()},
        ReturnValues="ALL_NEW",
    )
    return {"product": _decorate_product(to_native(resp["Attributes"]), presign)}


def _update(table: Any, body: dict[str, Any], admin: str, presign: Callable[[str | None], str],
            to_native: Callable[[Any], Any]) -> dict[str, Any]:
    fields = body.get("fields") or {}
    if not isinstance(fields, dict) or not fields:
        raise ValueError("fields is required.")
    sets, names, values = ["editedBy = :by", "editedAt = :ts"], {}, {":by": admin, ":ts": _now()}
    for i, (name, value) in enumerate(fields.items()):
        if name in EDITABLE_TEXT:
            clean: Any = str(value or "").strip()[:MAX_TEXT]
        elif name in EDITABLE_LISTS:
            if not isinstance(value, list):
                raise ValueError(f"{name} must be a list.")
            clean = [str(v).strip()[:MAX_TEXT] for v in value if str(v).strip()][:10]
        elif name == "finalPrice":
            try:
                clean = Decimal(str(value))
            except (InvalidOperation, ValueError):
                raise ValueError("finalPrice must be a number.") from None
            if clean <= 0 or clean > 10_000_000:
                raise ValueError("finalPrice is out of range.")
        else:
            raise ValueError(f"Field '{name}' cannot be edited.")
        names[f"#f{i}"] = name
        values[f":v{i}"] = clean
        sets.append(f"#f{i} = :v{i}")
    resp = table.update_item(
        Key=_product_key(body),
        UpdateExpression="SET " + ", ".join(sets),
        ConditionExpression="attribute_exists(PK)",
        ExpressionAttributeNames=names,
        ExpressionAttributeValues=values,
        ReturnValues="ALL_NEW",
    )
    return {"product": _decorate_product(to_native(resp["Attributes"]), presign)}


def _list_orders(table: Any, presign: Callable[[str | None], str], to_native: Callable[[Any], Any]) -> dict[str, Any]:
    items = [to_native(x) for x in _scan_all(table, FilterExpression=Attr("SK").begins_with("ORDER#"))]
    for o in items:
        o["artisanPhone"] = _phone_from_pk(o.get("PK", ""))
        o["status"] = LEGACY_ORDER_STATUS.get(o.get("status"), o.get("status") or "RECEIVED")
        o["dispatchPhotoUrl"] = presign(o.get("dispatchPhotoKey"))
    items.sort(key=lambda x: str(x.get("updatedAt") or ""), reverse=True)
    return {"items": items, "count": len(items), "statuses": list(ORDER_STATUSES)}


def _order_status(table: Any, body: dict[str, Any], admin: str, to_native: Callable[[Any], Any]) -> dict[str, Any]:
    phone = str(body.get("artisanPhone") or "").strip()
    order_id = str(body.get("orderId") or "").strip()
    status = str(body.get("status") or "").upper()
    if not phone or not order_id:
        raise ValueError("artisanPhone and orderId are required.")
    if status not in ORDER_STATUSES:
        raise ValueError(f"status must be one of {', '.join(ORDER_STATUSES)}.")
    expr = "SET #st = :s, updatedAt = :ts, statusUpdatedBy = :by, statusHistory = list_append(if_not_exists(statusHistory, :empty), :h)"
    values: dict[str, Any] = {":s": status, ":ts": _now(), ":by": admin, ":empty": [],
                              ":h": [{"status": status, "at": _now(), "by": admin}]}
    tracking = str(body.get("trackingNumber") or "").strip()[:40]
    if tracking:
        expr += ", trackingNumber = :t"
        values[":t"] = tracking
    resp = table.update_item(
        Key={"PK": f"ARTISAN#{phone}", "SK": f"ORDER#{order_id}"},
        UpdateExpression=expr,
        ConditionExpression="attribute_exists(PK)",
        ExpressionAttributeNames={"#st": "status"},
        ExpressionAttributeValues=values,
        ReturnValues="ALL_NEW",
    )
    return {"order": to_native(resp["Attributes"])}


def _artisans(table: Any, to_native: Callable[[Any], Any]) -> dict[str, Any]:
    items = [to_native(x) for x in _scan_all(table, FilterExpression=Attr("PK").begins_with("ARTISAN#"))]
    people: dict[str, dict[str, Any]] = {}
    for x in items:
        phone = _phone_from_pk(x["PK"])
        p = people.setdefault(phone, {"artisanPhone": phone, "products": 0, "verified": 0, "pending": 0,
                                      "orders": 0, "orderValueInr": 0.0, "languages": set(), "lastActive": ""})
        sk = str(x.get("SK", ""))
        if sk == "PROFILE":
            prof = artisan_auth.public_profile(x, phone)
            p.update({k: prof[k] for k in ("name", "craft", "district", "state", "aadhaarLast4",
                                           "accountStatus", "createdAt")})
            p["hasAccount"] = True
            if prof["language"]:
                p["languages"].add(prof["language"])
        elif sk.startswith("PRODUCT#"):
            p["products"] += 1
            v = _verification(x)
            p["verified"] += v == "VERIFIED"
            p["pending"] += v == "PENDING"
            if x.get("localLanguage") or x.get("language"):
                p["languages"].add(str(x.get("localLanguage") or x.get("language")))
        elif sk.startswith("ORDER#"):
            p["orders"] += 1
            p["orderValueInr"] += float(x.get("totalAmountInr") or 0)
        stamps = [str(x.get(k) or "") for k in ("updatedAt", "createdAt", "approvedAt", "editedAt", "verifiedAt")]
        p["lastActive"] = max([p["lastActive"], *stamps])
    out = []
    for p in people.values():
        p["languages"] = sorted(p["languages"])
        p.setdefault("hasAccount", False)
        p.setdefault("name", "")
        p.setdefault("accountStatus", "ACTIVE" if p["hasAccount"] else "NO_ACCOUNT")
        out.append(p)
    out.sort(key=lambda p: p["lastActive"], reverse=True)
    return {"items": out, "count": len(out)}



def _artisan_detail(table: Any, phone: str, presign: Callable[[str | None], str],
                    to_native: Callable[[Any], Any]) -> dict[str, Any]:
    """One artisan: profile, every product (with photos) and every order."""
    if not phone:
        raise ValueError("phone is required.")
    items: list[dict[str, Any]] = []
    kwargs: dict[str, Any] = {"KeyConditionExpression": Key("PK").eq(f"ARTISAN#{phone}")}
    while True:
        resp = table.query(**kwargs)
        items.extend(to_native(x) for x in resp.get("Items", []))
        if "LastEvaluatedKey" not in resp:
            break
        kwargs["ExclusiveStartKey"] = resp["LastEvaluatedKey"]
    if not items:
        raise table.meta.client.exceptions.ConditionalCheckFailedException(
            {"Error": {"Code": "ConditionalCheckFailedException", "Message": "not found"}}, "Query")
    profile_item = next((x for x in items if x.get("SK") == "PROFILE"), None)
    products = [_decorate_product(x, presign) for x in items if str(x.get("SK", "")).startswith("PRODUCT#")]
    products.sort(key=lambda x: str(x.get("createdAt") or ""), reverse=True)
    orders = [x for x in items if str(x.get("SK", "")).startswith("ORDER#")]
    for o in orders:
        o["status"] = LEGACY_ORDER_STATUS.get(o.get("status"), o.get("status") or "RECEIVED")
    orders.sort(key=lambda x: str(x.get("createdAt") or ""), reverse=True)
    return {
        "profile": {**artisan_auth.public_profile(profile_item, phone), "hasAccount": profile_item is not None},
        "products": products,
        "orders": orders,
    }
