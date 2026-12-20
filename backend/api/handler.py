"""Stage 5 Lambda: Zero-Auth HTTP API Gateway v2 Handler for SAHAJ.

Designed for friction-free testing and hackathon demos (no Cognito/JWT blocker).
Uses header 'x-artisan-phone' or defaults to '+919876543210'.

Environment: MEDIA_BUCKET, TABLE_NAME, STATE_MACHINE_ARN (optional), and
ENHANCER_FUNCTION_NAME (name/ARN of the image_enhancer container Lambda, used by
POST /enhance-image; this Lambda's role needs lambda:InvokeFunction on it).
"""

from __future__ import annotations

import base64
import binascii
import json
import logging
import os
import uuid
from datetime import datetime, timezone
from decimal import Decimal
from typing import Any

import boto3
from boto3.dynamodb.conditions import Attr, Key
from botocore.exceptions import BotoCoreError, ClientError

import admin_api
import sarvam_stt
import speech_tts  # noqa: E402  (server voices for languages phones lack)

logger = logging.getLogger(__name__)
logger.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

DEFAULT_REGION = "ap-south-1"
DEFAULT_TABLE = "ArtisanCatalog"
DEFAULT_ARTISAN_PHONE = "+919876543210"

CORS_HEADERS = {
    "Content-Type": "application/json",
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Methods": "GET,POST,OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type,x-artisan-phone,Authorization",
}


def _decimal_to_native(obj: Any) -> Any:
    if isinstance(obj, Decimal):
        return int(obj) if obj % 1 == 0 else float(obj)
    if isinstance(obj, list):
        return [_decimal_to_native(x) for x in obj]
    if isinstance(obj, dict):
        return {k: _decimal_to_native(v) for k, v in obj.items()}
    return obj


def _to_dynamo_safe(obj: Any) -> Any:
    if isinstance(obj, float):
        return Decimal(str(obj))
    if isinstance(obj, list):
        return [_to_dynamo_safe(x) for x in obj]
    if isinstance(obj, dict):
        return {k: _to_dynamo_safe(v) for k, v in obj.items()}
    return obj


def _response(status_code: int, body: Any) -> dict[str, Any]:
    return {
        "statusCode": status_code,
        "headers": CORS_HEADERS,
        "body": json.dumps(_decimal_to_native(body), ensure_ascii=False),
    }


def _parse_body(event: dict[str, Any]) -> dict[str, Any]:
    raw_body = event.get("body")
    if not raw_body:
        return {}
    if isinstance(raw_body, dict):
        return raw_body
    return json.loads(raw_body)


def _get_artisan_phone(event: dict[str, Any]) -> str:
    headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    return str(headers.get("x-artisan-phone") or DEFAULT_ARTISAN_PHONE).strip()


def _presign_get_url(s3_client: Any, bucket: str, key: str | None) -> str:
    if not bucket or not key:
        return ""
    try:
        return s3_client.generate_presigned_url(
            "get_object",
            Params={"Bucket": bucket, "Key": key},
            ExpiresIn=3600,
        )
    except Exception:
        return ""


def _handle_presign(body: dict[str, Any], s3_client: Any, bucket: str) -> dict[str, Any]:
    if not bucket:
        return _response(400, {"error": "MEDIA_BUCKET environment variable is not configured."})

    file_type = str(body.get("fileType") or "image").lower()
    ext = str(body.get("extension") or ("m4a" if file_type == "audio" else "jpg")).lstrip(".")
    prefix = "audio" if file_type == "audio" else "raw"
    key = f"{prefix}/{uuid.uuid4().hex}.{ext}"
    content_type = "audio/mp4" if file_type == "audio" else "image/jpeg"

    upload_url = s3_client.generate_presigned_url(
        "put_object",
        Params={"Bucket": bucket, "Key": key, "ContentType": content_type},
        ExpiresIn=900,
    )
    return _response(200, {"key": key, "uploadUrl": upload_url, "bucket": bucket})


def _handle_enhance_image(body: dict[str, Any], s3_client: Any, region: str, bucket: str) -> dict[str, Any]:
    """Upload a base64 photo to raw/, run the image enhancer Lambda on it, return the studio shot.

    rembg + Pillow live in the separate Docker-image Lambda (backend/image_enhancer), so this
    zip-packaged API Lambda only moves bytes and invokes it synchronously.
    """
    enhancer_fn = os.environ.get("ENHANCER_FUNCTION_NAME", "").strip()
    if not bucket:
        return _response(400, {"error": "MEDIA_BUCKET environment variable is not configured."})
    if not enhancer_fn:
        return _response(503, {"error": "ENHANCER_FUNCTION_NAME environment variable is not configured."})

    b64 = str(body.get("imageBase64") or "").split(",")[-1].strip()
    if not b64:
        return _response(400, {"error": "imageBase64 is required"})
    try:
        raw_bytes = base64.b64decode(b64, validate=True)
    except (binascii.Error, ValueError):
        return _response(400, {"error": "imageBase64 is not valid base64"})

    image_id = uuid.uuid4().hex[:12]
    raw_key = f"raw/{image_id}.jpg"
    studio_key = f"studio/{image_id}.jpg"
    s3_client.put_object(Bucket=bucket, Key=raw_key, Body=raw_bytes, ContentType="image/jpeg")

    lambda_client = boto3.client("lambda", region_name=region)
    invoke = lambda_client.invoke(
        FunctionName=enhancer_fn,
        InvocationType="RequestResponse",
        Payload=json.dumps({"bucket": bucket, "rawImageKey": raw_key, "studioImageKey": studio_key}),
    )
    result = json.loads(invoke["Payload"].read() or b"{}")
    if invoke.get("FunctionError"):
        logger.error("Image enhancer failed: %s", result)
        return _response(502, {"error": "Image enhancer failed", "details": result.get("errorMessage", "")})

    studio_key = result.get("studioImageKey") or studio_key
    studio_bytes = s3_client.get_object(Bucket=bucket, Key=studio_key)["Body"].read()
    return _response(
        200,
        {
            "status": "OK",
            "rawImageKey": raw_key,
            "studioImageKey": studio_key,
            "studioImageUrl": _presign_get_url(s3_client, bucket, studio_key),
            "studioImageBase64": base64.b64encode(studio_bytes).decode("ascii"),
            "quality": result.get("quality", {}),
            "backgroundMethod": result.get("backgroundMethod", ""),
        },
    )


LANGUAGE_NAMES = {
    "en": "English", "hi": "Hindi", "bn": "Bengali", "te": "Telugu", "mr": "Marathi",
    "ta": "Tamil", "ur": "Urdu", "gu": "Gujarati", "kn": "Kannada", "or": "Odia",
    "ml": "Malayalam", "pa": "Punjabi", "as": "Assamese", "mai": "Maithili",
    "sat": "Santali (Devanagari script)", "ks": "Kashmiri", "ne": "Nepali", "kok": "Konkani",
    "sd": "Sindhi", "doi": "Dogri", "mni": "Manipuri (Bengali script)", "brx": "Bodo", "sa": "Sanskrit",
}
LABOUR_PER_DAY_INR = 350


def _invoke_json(region: str, function_name: str, payload: dict[str, Any]) -> dict[str, Any]:
    """Invoke another Lambda synchronously; raise RuntimeError if it errored."""
    client = boto3.client("lambda", region_name=region)
    resp = client.invoke(
        FunctionName=function_name,
        InvocationType="RequestResponse",
        Payload=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
    )
    result = json.loads(resp["Payload"].read() or b"{}")
    if resp.get("FunctionError"):
        raise RuntimeError(f"{function_name} failed: {result.get('errorMessage', result)}")
    return result


def _fallback_pricing(raw_cost: float, craft_days: int) -> dict[str, Any]:
    labour = craft_days * LABOUR_PER_DAY_INR
    p_min = round(max(150, raw_cost * 1.25 + labour))
    p_opt = round(max(p_min + 100, raw_cost * 1.6 + labour * 1.25))
    p_max = round(max(p_opt + 150, raw_cost * 2.2 + labour * 1.6))
    days = f" + {craft_days} days of craft labour (INR {labour})" if craft_days else " + artisan craft hours"
    return {
        "min": p_min,
        "optimal": p_opt,
        "max": p_max,
        "reason_en": f"Calculated from INR {int(raw_cost)} raw material cost{days} + ONDC/B2B margin.",
        "reason_hi": f"₹{int(raw_cost)} कच्चे माल की लागत, कारीगरी के समय और बाज़ार मार्जिन के आधार पर सुझाई गई कीमत।",
    }


def _handle_process(
    event: dict[str, Any],
    body: dict[str, Any],
    region: str,
    table_name: str,
    bucket: str,
    s3_client: Any = None,
) -> dict[str, Any]:
    """Create a draft listing.

    1. Async (Step Functions): when the app uploaded a voice recording (audioKey) plus a raw
       photo key and STATE_MACHINE_ARN is set -> 202 PROCESSING.
    2. Sync AI (default on AWS): photo -> S3 -> enhancer Lambda (unless the studio image already
       exists) -> Bedrock Nova Lite catalog Lambda (listing + price + local-language title) ->
       Polly readback Lambda -> DynamoDB draft -> 200 with the product, which the app shows at once.
    3. No AI configured: deterministic draft so the flow never breaks.
    """
    artisan_phone = _get_artisan_phone(event)
    product_id = str(body.get("productId") or uuid.uuid4().hex[:12])
    now_iso = datetime.now(timezone.utc).isoformat()
    s3_client = s3_client or boto3.client("s3", region_name=region)

    raw_keys = list(body.get("rawImageKeys") or ([body["rawImageKey"]] if body.get("rawImageKey") else []))
    language = str(body.get("language") or "hi")
    category = str(body.get("category") or "").strip()
    craft_category = str(body.get("craftCategory") or "").strip() or None
    material = str(body.get("material") or "").strip()
    dimensions = str(body.get("dimensions") or "").strip()
    transcript = str(body.get("transcript") or "").strip()
    try:
        raw_cost = float(body.get("rawMaterialCost") or 0)
    except (TypeError, ValueError):
        raw_cost = 0.0
    try:
        craft_days = max(0, int(body.get("craftDays") or 0))
    except (TypeError, ValueError):
        craft_days = 0

    # ---- 1. async Step Functions path (voice recording uploaded to S3)
    state_machine_arn = os.environ.get("STATE_MACHINE_ARN", "").strip()
    if state_machine_arn and raw_keys and body.get("audioKey"):
        sfn = boto3.client("stepfunctions", region_name=region)
        execution = sfn.start_execution(
            stateMachineArn=state_machine_arn,
            input=json.dumps(
                {
                    "bucket": bucket,
                    "artisanPhone": artisan_phone,
                    "productId": product_id,
                    "rawImageKey": raw_keys[0],
                    "studioImageKey": str(body.get("studioImageKey") or f"studio/{product_id}.jpg"),
                    "audioKey": body.get("audioKey", ""),
                    "transcribeLanguageCode": body.get("transcribeLanguageCode", "hi-IN"),
                    "transcriptFallback": transcript or "Handmade product",
                    "craftCategory": craft_category or "HANDICRAFT",
                    "materialTier": body.get("materialTier") or "",
                    "rawMaterialCost": raw_cost or 500,
                    "language": language,
                }
            ),
        )
        return _response(202, {"status": "PROCESSING", "productId": product_id,
                               "executionArn": execution["executionArn"]})

    # ---- 2. synchronous AI pipeline
    studio_key = str(body.get("studioImageKey") or "").strip()
    b64 = str(body.get("imageBase64") or "").split(",")[-1].strip()
    if b64 and bucket and not raw_keys:
        try:
            raw_bytes = base64.b64decode(b64, validate=True)
        except (binascii.Error, ValueError):
            return _response(400, {"error": "imageBase64 is not valid base64"})
        raw_key = f"raw/{product_id}.jpg"
        s3_client.put_object(Bucket=bucket, Key=raw_key, Body=raw_bytes, ContentType="image/jpeg")
        raw_keys = [raw_key]

    enhancer_fn = os.environ.get("ENHANCER_FUNCTION_NAME", "").strip()
    if not studio_key and raw_keys and enhancer_fn and bucket:
        try:
            enh = _invoke_json(region, enhancer_fn, {"bucket": bucket, "rawImageKey": raw_keys[0],
                                                     "studioImageKey": f"studio/{product_id}.jpg"})
            studio_key = enh.get("studioImageKey") or f"studio/{product_id}.jpg"
        except Exception as exc:  # enhancer failure must not lose the listing
            logger.warning("Enhancer failed, using raw photo: %s", exc)
    if not studio_key and raw_keys:
        studio_key = raw_keys[0]

    notes = [transcript]
    if material:
        notes.append(f"Material: {material}")
    if dimensions:
        notes.append(f"Size: {dimensions}")
    if craft_days:
        notes.append(f"Took {craft_days} days to make")
    full_transcript = ". ".join(x for x in notes if x) or "Handmade product by an Indian artisan"

    catalog: dict[str, Any] = {}
    catalog_fn = os.environ.get("CATALOG_FUNCTION_NAME", "").strip()
    if catalog_fn and studio_key and bucket:
        try:
            catalog = _invoke_json(region, catalog_fn, {
                "bucket": bucket,
                "studioImageKey": studio_key,
                "transcript": full_transcript,
                "craftCategory": craft_category,
                "materialTier": body.get("materialTier") or None,
                "rawMaterialCost": raw_cost or None,
                "craftDays": craft_days,
                "targetLanguageName": LANGUAGE_NAMES.get(language, ""),
            })
        except Exception as exc:
            logger.warning("Catalog Lambda failed, using fallback listing: %s", exc)

    label = category or (craft_category or "Handicraft").replace("_", " ").title()
    pricing = catalog.get("pricing") or _fallback_pricing(raw_cost or 500, craft_days)
    title_en = catalog.get("title_en") or f"Handcrafted {material + ' ' if material else ''}{label}".strip()
    title_hi = catalog.get("title_hi") or f"हस्तनिर्मित {label}"
    desc_en = catalog.get("description_en") or [
        f"Authentic {label.lower()} made by hand by an Indian artisan.",
        f"Material: {material or 'traditional natural material'}; size: {dimensions or 'standard'}.",
        f"Artisan note: {transcript or 'Made with traditional village techniques.'}",
        "Care: keep dry and clean gently.",
    ]
    desc_hi = catalog.get("description_hi") or [
        f"भारतीय कारीगर द्वारा हाथ से बना {label}।",
        "पारंपरिक तकनीक, टिकाऊ गुणवत्ता।",
        "रिटेल, उपहार और थोक B2B ऑर्डर के लिए उपयुक्त।",
        "देखभाल: सूखी जगह पर रखें।",
    ]

    readback_key = ""
    readback_fn = os.environ.get("READBACK_FUNCTION_NAME", "").strip()
    if readback_fn and bucket:
        try:
            rb = _invoke_json(region, readback_fn, {
                "bucket": bucket, "productId": product_id,
                "language": "en" if language == "en" else "hi",
                "title_en": title_en, "title_hi": title_hi, "optimalPrice": pricing.get("optimal", 0),
            })
            readback_key = rb.get("readbackAudioKey", "")
        except Exception as exc:
            logger.warning("Readback Lambda failed (non-fatal): %s", exc)

    item = {
        "PK": f"ARTISAN#{artisan_phone}",
        "SK": f"PRODUCT#{product_id}",
        "productId": product_id,
        "status": "DRAFT",
        "language": language,
        "category": label if category else (catalog.get("category") or label),
        "craftCategory": craft_category or "",
        "material": material,
        "dimensions": dimensions,
        "rawMaterialCost": raw_cost,
        "craftDays": craft_days,
        "rawImageKeys": raw_keys,
        "rawImageKey": raw_keys[0] if raw_keys else "",
        "studioImageKey": studio_key,
        "readbackAudioKey": readback_key,
        "transcript": transcript,
        "titleEn": title_en,
        "titleHi": title_hi,
        "descEn": desc_en,
        "descHi": desc_hi,
        "titleLocal": catalog.get("title_local", ""),
        "descLocal": catalog.get("description_local", []),
        "localLanguage": language if catalog.get("title_local") else "",
        "tags": catalog.get("tags") or [label.lower(), "handmade india", "ondc artisan"],
        "suggestedPriceMin": pricing.get("min", 0),
        "suggestedPriceOptimal": pricing.get("optimal", 0),
        "suggestedPriceMax": pricing.get("max", 0),
        "priceReason": pricing.get("reason_en", ""),
        "priceReasonHi": pricing.get("reason_hi", ""),
        "finalPrice": pricing.get("optimal", 0),
        "aiSource": "bedrock" if catalog.get("status") == "OK" else ("bedrock_fallback" if catalog else "rules"),
        "angles": body.get("angles") or [],
        "createdAt": now_iso,
    }
    ddb = boto3.resource("dynamodb", region_name=region)
    ddb.Table(table_name).put_item(Item=_to_dynamo_safe(item))

    product = dict(item)
    product["studioImageUrl"] = _presign_get_url(s3_client, bucket, studio_key)
    product["readbackAudioUrl"] = _presign_get_url(s3_client, bucket, readback_key)
    return _response(200, {"status": "DRAFT", "product": product})


def _handle_list_listings(
    event: dict[str, Any],
    ddb: Any,
    s3_client: Any,
    table_name: str,
    bucket: str,
) -> dict[str, Any]:
    artisan_phone = _get_artisan_phone(event)
    params = event.get("queryStringParameters") or {}
    category_filter = (params.get("category") or "").strip().lower()

    table = ddb.Table(table_name)
    resp = table.query(
        KeyConditionExpression=Key("PK").eq(f"ARTISAN#{artisan_phone}")
        & Key("SK").begins_with("PRODUCT#")
    )
    items = [_decimal_to_native(x) for x in resp.get("Items", [])]

    if category_filter and category_filter != "all":
        items = [x for x in items if category_filter in str(x.get("category", "")).lower()]

    for item in items:
        item["studioImageUrl"] = _presign_get_url(s3_client, bucket, item.get("studioImageKey"))
        item["rawImageUrl"] = _presign_get_url(s3_client, bucket, item.get("rawImageKey"))
        item["readbackAudioUrl"] = _presign_get_url(s3_client, bucket, item.get("readbackAudioKey"))

    return _response(200, {"items": items, "count": len(items)})


def _handle_approve(
    event: dict[str, Any],
    product_id: str,
    body: dict[str, Any],
    ddb: Any,
    table_name: str,
) -> dict[str, Any]:
    artisan_phone = _get_artisan_phone(event)
    table = ddb.Table(table_name)
    final_price = body.get("finalPrice")

    update_expr = "SET #st = :approved, approvedAt = :ts"
    expr_vals: dict[str, Any] = {
        ":approved": "APPROVED",
        ":ts": datetime.now(timezone.utc).isoformat(),
    }
    if _admin_verification_required():
        # Goes to the admin portal's review queue; only VERIFIED listings reach buyers.
        update_expr += ", verificationStatus = :pending, verificationNote = :empty"
        expr_vals[":pending"] = "PENDING"
        expr_vals[":empty"] = ""
    if final_price is not None:
        update_expr += ", finalPrice = :fp"
        expr_vals[":fp"] = Decimal(str(final_price))

    resp = table.update_item(
        Key={"PK": f"ARTISAN#{artisan_phone}", "SK": f"PRODUCT#{product_id}"},
        UpdateExpression=update_expr,
        ExpressionAttributeNames={"#st": "status"},
        ExpressionAttributeValues=expr_vals,
        ReturnValues="ALL_NEW",
    )
    return _response(200, {"status": "APPROVED", "product": resp.get("Attributes", {})})


def _admin_verification_required() -> bool:
    return os.environ.get("REQUIRE_ADMIN_VERIFICATION", "").lower() == "true"


def _handle_storefront(ddb: Any, s3_client: Any, table_name: str, bucket: str) -> dict[str, Any]:
    table = ddb.Table(table_name)
    visible = Attr("SK").begins_with("PRODUCT#") & Attr("status").eq("APPROVED")
    if _admin_verification_required():
        visible = visible & Attr("verificationStatus").eq("VERIFIED")
    items = [_decimal_to_native(x) for x in admin_api._scan_all(table, FilterExpression=visible)]
    for item in items:
        item["studioImageUrl"] = _presign_get_url(s3_client, bucket, item.get("studioImageKey"))
    return _response(200, {"items": items, "count": len(items)})


def _handle_dispatch_order(
    event: dict[str, Any],
    order_id: str,
    body: dict[str, Any],
    ddb: Any,
    table_name: str,
    s3_client: Any = None,
    bucket: str = "",
) -> dict[str, Any]:
    artisan_phone = _get_artisan_phone(event)
    table = ddb.Table(table_name)
    photo_key = str(body.get("dispatchPhotoKey") or "")
    photo_b64 = str(body.get("dispatchPhotoBase64") or "").split(",")[-1]
    if photo_b64 and bucket and s3_client is not None:
        # proof-of-dispatch photo goes to S3; only its key is stored on the order
        try:
            photo_bytes = base64.b64decode(photo_b64, validate=True)
        except (binascii.Error, ValueError):
            return _response(400, {"error": "dispatchPhotoBase64 is not valid base64"})
        photo_key = f"dispatch/{order_id}_{uuid.uuid4().hex[:8]}.jpg"
        s3_client.put_object(Bucket=bucket, Key=photo_key, Body=photo_bytes, ContentType="image/jpeg")
    tracking_id = f"EP{uuid.uuid4().hex[:9].upper()}IN"
    now_iso = datetime.now(timezone.utc).isoformat()

    updates = {
        "orderId": order_id,
        "status": "DISPATCHED_INDIA_POST",
        "carrier": "India Post (Dak Ghar Niryat / Speed Post)",
        "trackingNumber": tracking_id,
        "liveLocation": {
            "latitude": body.get("latitude", 25.3176),
            "longitude": body.get("longitude", 82.9739),
            "addressNote": body.get("addressNote", "Artisan Village Pickup Point"),
        },
        "dispatchPhotoKey": photo_key,
        "dispatchedAt": now_iso,
        "updatedAt": now_iso,
    }
    # update_item (not put_item) so buyer/product fields already on the order are kept
    names = {f"#a{i}": k for i, k in enumerate(updates)}
    values = {f":v{i}": v for i, v in enumerate(_to_dynamo_safe(updates).values())}
    resp = table.update_item(
        Key={"PK": f"ARTISAN#{artisan_phone}", "SK": f"ORDER#{order_id}"},
        UpdateExpression="SET " + ", ".join(f"#a{i} = :v{i}" for i in range(len(updates))),
        ExpressionAttributeNames=names,
        ExpressionAttributeValues=values,
        ReturnValues="ALL_NEW",
    )
    return _response(200, resp.get("Attributes", updates))


def _handle_list_orders(event: dict[str, Any], ddb: Any, table_name: str) -> dict[str, Any]:
    artisan_phone = _get_artisan_phone(event)
    table = ddb.Table(table_name)
    resp = table.query(
        KeyConditionExpression=Key("PK").eq(f"ARTISAN#{artisan_phone}")
        & Key("SK").begins_with("ORDER#")
    )
    items = [_decimal_to_native(x) for x in resp.get("Items", [])]
    return _response(200, {"items": items, "count": len(items)})


def _handle_speak(event: dict[str, Any]) -> dict[str, Any]:
    """Text -> MP3 for app languages Android has no voice for (Polly / Sarvam)."""
    try:
        body = _parse_body(event)
        result = speech_tts.synthesize(str(body.get("text") or ""), body.get("language"))
    except json.JSONDecodeError:
        return _response(400, {"error": "Body must be JSON."})
    except speech_tts.SpeechError as exc:
        logger.warning("Speech synthesis failed: %s", exc)
        return _response(exc.status, {"error": str(exc)})
    return _response(200, result)


def _handle_transcribe(event: dict[str, Any]) -> dict[str, Any]:
    """Voice bot answer -> text with Sarvam saaras:v4, in the artisan's language."""
    try:
        body = _parse_body(event)
        result = sarvam_stt.transcribe_base64(
            body.get("audioBase64", ""), body.get("language"), body.get("fileName") or "answer.m4a")
    except json.JSONDecodeError:
        return _response(400, {"error": "Body must be JSON."})
    except sarvam_stt.TranscriptionError as exc:
        logger.warning("Transcription failed: %s", exc)
        return _response(exc.status, {"error": str(exc)})
    return _response(200, result)


def lambda_handler(event: dict[str, Any], context: Any) -> dict[str, Any]:
    """AWS API Gateway HTTP API (v2) Lambda entrypoint."""
    method = (
        event.get("requestContext", {}).get("http", {}).get("method")
        or event.get("httpMethod")
        or "GET"
    ).upper()
    path = (event.get("rawPath") or event.get("path") or "/").rstrip("/") or "/"

    if method == "OPTIONS":
        return _response(200, {"ok": True})

    region = os.environ.get("AWS_REGION", DEFAULT_REGION)
    table_name = os.environ.get("TABLE_NAME", DEFAULT_TABLE)
    bucket = os.environ.get("MEDIA_BUCKET", "")

    if path == "/health":
        return _response(200, {"status": "ok", "region": region, "auth": "disabled_for_testing",
                               "speechToText": "sarvam" if sarvam_stt.is_configured() else "device_only",
                               "serverVoices": speech_tts.supported_languages()})

    if method == "POST" and path == "/transcribe":
        return _handle_transcribe(event)
    if method == "POST" and path == "/speak":
        return _handle_speak(event)

    s3_client = boto3.client("s3", region_name=region)
    ddb = boto3.resource("dynamodb", region_name=region)

    try:
        body = _parse_body(event)
        if path.startswith("/admin/"):
            return admin_api.handle_admin(
                method, path, event, body, ddb.Table(table_name),
                lambda key: _presign_get_url(s3_client, bucket, key), _decimal_to_native, _response)
        if method == "POST" and path == "/presign":
            return _handle_presign(body, s3_client, bucket)
        if method == "POST" and path == "/enhance-image":
            return _handle_enhance_image(body, s3_client, region, bucket)
        if method == "GET" and path == "/orders":
            return _handle_list_orders(event, ddb, table_name)
        if method == "POST" and path == "/process":
            return _handle_process(event, body, region, table_name, bucket, s3_client)
        if method == "GET" and path == "/listings":
            return _handle_list_listings(event, ddb, s3_client, table_name, bucket)
        if method == "POST" and path.startswith("/listings/") and path.endswith("/approve"):
            product_id = path.split("/")[2]
            return _handle_approve(event, product_id, body, ddb, table_name)
        if method == "GET" and path == "/storefront":
            return _handle_storefront(ddb, s3_client, table_name, bucket)
        if method == "POST" and path.startswith("/orders/") and path.endswith("/dispatch"):
            order_id = path.split("/")[2]
            return _handle_dispatch_order(event, order_id, body, ddb, table_name, s3_client, bucket)

        return _response(404, {"error": f"Route not found: {method} {path}"})
    except (ClientError, BotoCoreError, ValueError, json.JSONDecodeError) as exc:
        logger.exception("API handler error")
        return _response(500, {"error": str(exc)})
