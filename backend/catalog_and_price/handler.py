"""Stage 2 Lambda: Multilingual Auto-Cataloger & Dynamic Pricing Engine.

Fetches the studio product image from S3 and optional reference pricing rows
from DynamoDB, calls Amazon Bedrock Converse API (amazon.nova-lite-v1:0), and
returns a validated English/Hindi SEO catalog listing + price recommendation.
"""

from __future__ import annotations

import json
import logging
import os
import re
from decimal import Decimal
from typing import Any

import boto3
from boto3.dynamodb.conditions import Key
from botocore.exceptions import BotoCoreError, ClientError

logger = logging.getLogger(__name__)
logger.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

DEFAULT_REGION = "ap-south-1"
DEFAULT_TABLE_NAME = "ArtisanCatalog"
# ap-south-1 serves Amazon Nova Lite via APAC Geo cross-region inference profile
DEFAULT_MODEL_ID = "apac.amazon.nova-lite-v1:0"
LABOUR_PER_DAY_INR = 350

SYSTEM_PROMPT = (
    "You are an expert Indian handicraft e-commerce merchandiser and pricing "
    "analyst helping rural and semi-urban artisans sell on ONDC, GeM, and B2B "
    "marketplaces. You understand Indian regional languages and Hindi-English "
    "code-mixed speech (e.g., 'silk', 'katan', 'zari', 'piece', 'rupees'). "
    "Analyze the provided studio product photo, artisan voice transcript, raw "
    "material cost, and reference category pricing. "
    "Respond ONLY with a single valid JSON object—no markdown fences, no "
    "commentary outside JSON."
)


def _decimal_to_native(obj: Any) -> Any:
    """Recursively convert DynamoDB Decimal values into int or float."""
    if isinstance(obj, Decimal):
        return int(obj) if obj % 1 == 0 else float(obj)
    if isinstance(obj, list):
        return [_decimal_to_native(item) for item in obj]
    if isinstance(obj, dict):
        return {k: _decimal_to_native(v) for k, v in obj.items()}
    return obj


def _detect_image_format(image_bytes: bytes, object_key: str) -> str:
    """Detect Bedrock Converse image format from magic bytes, then key suffix."""
    if image_bytes.startswith(b"\xff\xd8\xff"):
        return "jpeg"
    if image_bytes.startswith(b"\x89PNG\r\n\x1a\n"):
        return "png"
    if image_bytes.startswith(b"RIFF") and image_bytes[8:12] == b"WEBP":
        return "webp"
    if image_bytes.startswith((b"GIF87a", b"GIF89a")):
        return "gif"

    ext = object_key.rsplit(".", 1)[-1].lower() if "." in object_key else ""
    if ext in {"jpg", "jpeg"}:
        return "jpeg"
    if ext in {"png", "webp", "gif"}:
        return ext
    return "jpeg"


def _fetch_s3_image(s3_client: Any, bucket: str, key: str) -> tuple[bytes, str]:
    """Download image bytes from S3 and determine its Bedrock-compatible format."""
    response = s3_client.get_object(Bucket=bucket, Key=key)
    image_bytes = response["Body"].read()
    if not image_bytes:
        raise ValueError(f"S3 object s3://{bucket}/{key} is empty.")
    return image_bytes, _detect_image_format(image_bytes, key)


def _fetch_pricing_reference(
    dynamodb_resource: Any,
    table_name: str,
    craft_category: str | None,
    material_tier: str | None,
) -> list[dict[str, Any]]:
    """Query optional reference pricing rows from ArtisanCatalog."""
    if not craft_category:
        return []

    pk = f"CATEGORY#{craft_category.strip().upper()}"
    table = dynamodb_resource.Table(table_name)

    try:
        if material_tier:
            sk = f"TIER#{material_tier.strip().upper()}"
            resp = table.get_item(Key={"PK": pk, "SK": sk})
            item = resp.get("Item")
            return [_decimal_to_native(item)] if item else []

        resp = table.query(KeyConditionExpression=Key("PK").eq(pk), Limit=5)
        items = resp.get("Items", [])
        return [_decimal_to_native(item) for item in items]
    except (ClientError, BotoCoreError) as exc:
        logger.warning("DynamoDB pricing reference lookup failed (continuing without it): %s", exc)
        return []


def _build_user_prompt(
    transcript: str,
    craft_category: str | None,
    raw_material_cost: float | None,
    pricing_refs: list[dict[str, Any]],
    target_language: str | None = None,
    craft_days: int | None = None,
) -> str:
    """Construct the structured multimodal user prompt for Amazon Nova Lite."""
    cost_str = f"INR {raw_material_cost:.2f}" if raw_material_cost is not None else "Not specified"
    cat_str = craft_category or "Infer from image and transcript"
    ref_str = json.dumps(pricing_refs, ensure_ascii=False) if pricing_refs else "None available"
    days_str = (
        f"{craft_days} days of artisan labour (value labour at about INR {LABOUR_PER_DAY_INR}/day)"
        if craft_days
        else "Not specified"
    )
    local_schema = ""
    local_rule = ""
    if target_language and target_language not in ("English", "Hindi"):
        local_schema = (
            f'  "title_local": "The same product title written in {target_language}, in its native script",\n'
            f'  "description_local": ["The same 4 bullets written in {target_language}, in its native script"],\n'
        )
        local_rule = (
            f"- title_local and description_local must be natural, simple {target_language} "
            "that a village artisan understands.\n"
        )

    return (
        "Analyze the attached studio product photo and the artisan's voice note "
        "transcript below, then generate an e-commerce catalog listing and price "
        "recommendation.\n\n"
        f"Artisan Voice Transcript: {transcript}\n"
        f"Craft Category Hint: {cat_str}\n"
        f"Reported Raw Material Cost: {cost_str}\n"
        f"Time Spent Making It: {days_str}\n"
        f"DynamoDB Reference Pricing Rows: {ref_str}\n\n"
        "Return ONLY a JSON object matching this exact schema:\n"
        "{\n"
        '  "title_en": "Concise SEO product title in English (max 80 chars)",\n'
        '  "title_hi": "Natural, SEO-friendly Hindi product title in Devanagari",\n'
        '  "description_en": [\n'
        '    "Bullet 1: weave / craft technique and origin",\n'
        '    "Bullet 2: material, color, and pattern details observed in photo",\n'
        '    "Bullet 3: ideal use / occasion / B2B appeal",\n'
        '    "Bullet 4: care instructions"\n'
        "  ],\n"
        '  "description_hi": [\n'
        '    "Hindi bullet 1 (Devanagari): weave / craft technique",\n'
        '    "Hindi bullet 2 (Devanagari): material, color, and pattern",\n'
        '    "Hindi bullet 3 (Devanagari): use / occasion",\n'
        '    "Hindi bullet 4 (Devanagari): care instructions"\n'
        "  ],\n"
        f"{local_schema}"
        '  "tags": ["8 to 10 lowercase SEO search keywords"],\n'
        '  "category": "Standard ONDC/GeM handicraft category name",\n'
        '  "pricing": {\n'
        '    "min": 0,\n'
        '    "optimal": 0,\n'
        '    "max": 0,\n'
        '    "reason_en": "1-sentence breakdown of raw material + artisan labor + marketplace margin in INR",\n'
        '    "reason_hi": "1-sentence price explanation in simple Hindi (Devanagari)"\n'
        "  }\n"
        "}\n\n"
        "Rules:\n"
        "- All prices must be realistic INR numbers with min <= optimal <= max.\n"
        "- Price must cover raw material cost plus the artisan's labour days, plus a fair margin.\n"
        f"{local_rule}"
        "- Provide 8 to 10 relevant search tags.\n"
        "- Output valid JSON only."
    )


def _extract_json_object(raw_text: str) -> dict[str, Any]:
    """Extract and parse a JSON object even if wrapped in markdown or prose."""
    cleaned = raw_text.strip()

    # Strip ```json ... ``` or ``` ... ``` fences if present
    fence_match = re.search(r"```(?:json)?\s*([\s\S]*?)```", cleaned, flags=re.IGNORECASE)
    if fence_match:
        cleaned = fence_match.group(1).strip()

    # Direct parse attempt
    try:
        parsed = json.loads(cleaned)
        if isinstance(parsed, dict):
            return parsed
    except json.JSONDecodeError:
        pass

    # Balanced-brace scan to isolate the outermost JSON object
    start = cleaned.find("{")
    if start == -1:
        raise ValueError("No JSON object found in model output.")

    depth = 0
    in_string = False
    escaped = False
    end = -1

    for idx in range(start, len(cleaned)):
        ch = cleaned[idx]
        if escaped:
            escaped = False
            continue
        if ch == "\\" and in_string:
            escaped = True
            continue
        if ch == '"':
            in_string = not in_string
            continue
        if not in_string:
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    end = idx
                    break

    candidate = cleaned[start : end + 1] if end != -1 else cleaned[start:]
    # Repair trailing commas before } or ]
    candidate = re.sub(r",\s*([}\]])", r"\1", candidate)

    parsed = json.loads(candidate)
    if not isinstance(parsed, dict):
        raise ValueError("Parsed JSON root is not an object.")
    return parsed


def _normalize_bullets(value: Any, fallback: list[str]) -> list[str]:
    """Normalize bullet descriptions whether the LLM returned a list or string."""
    if isinstance(value, list):
        items = [str(x).strip(" -*\t\n") for x in value if str(x).strip()]
        return items or fallback
    if isinstance(value, str) and value.strip():
        lines = [line.strip(" -*\u2022\t") for line in value.splitlines() if line.strip()]
        return lines or fallback
    return fallback


def _normalize_tags(value: Any, category: str) -> list[str]:
    """Ensure tags is a clean list of 8-10 unique search keywords."""
    if isinstance(value, list):
        raw_tags = [str(t).strip().lower() for t in value if str(t).strip()]
    elif isinstance(value, str):
        raw_tags = [t.strip().lower() for t in value.split(",") if t.strip()]
    else:
        raw_tags = []

    seen: set[str] = set()
    tags: list[str] = []
    for tag in raw_tags:
        if tag not in seen:
            seen.add(tag)
            tags.append(tag)

    defaults = [
        category.lower(),
        "indian handicraft",
        "handmade",
        "artisan made",
        "authentic craft",
        "b2b wholesale",
        "traditional india",
        "gift item",
    ]
    for d in defaults:
        if len(tags) >= 8:
            break
        if d not in seen:
            seen.add(d)
            tags.append(d)

    return tags[:10]


def _coerce_price(value: Any) -> float | None:
    """Parse numeric price from int, float, or formatted currency string."""
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return float(value) if value > 0 else None
    if isinstance(value, str):
        numeric = re.sub(r"[^\d.]", "", value)
        if numeric:
            try:
                val = float(numeric)
                return val if val > 0 else None
            except ValueError:
                return None
    return None


def _normalize_pricing(
    raw_pricing: Any,
    raw_material_cost: float | None,
    pricing_refs: list[dict[str, Any]],
) -> dict[str, Any]:
    """Validate and enforce ordered numeric min <= optimal <= max pricing."""
    pricing_dict = raw_pricing if isinstance(raw_pricing, dict) else {}

    ref_min = float(pricing_refs[0].get("baseMinPrice", 500)) if pricing_refs else 500.0
    ref_max = float(pricing_refs[0].get("baseMaxPrice", 1500)) if pricing_refs else 1500.0
    base_cost = raw_material_cost if (raw_material_cost and raw_material_cost > 0) else None

    default_min = round(max(ref_min, (base_cost * 1.35) if base_cost else ref_min))
    default_opt = round(max(default_min * 1.25, (base_cost * 1.75) if base_cost else (ref_min + ref_max) / 2))
    default_max = round(max(default_opt * 1.25, ref_max))

    p_min = _coerce_price(pricing_dict.get("min")) or default_min
    p_opt = _coerce_price(pricing_dict.get("optimal")) or default_opt
    p_max = _coerce_price(pricing_dict.get("max")) or default_max

    ordered = sorted([round(p_min), round(p_opt), round(p_max)])
    reason_en = str(pricing_dict.get("reason_en") or "").strip() or (
        "Estimated from raw material cost, artisan craft hours, and standard marketplace margin."
    )
    reason_hi = str(pricing_dict.get("reason_hi") or "").strip() or (
        "कच्चे माल की लागत, कारीगरी के समय और बाज़ार मार्जिन के आधार पर सुझाई गई कीमत।"
    )

    return {
        "min": ordered[0],
        "optimal": ordered[1],
        "max": ordered[2],
        "reason_en": reason_en,
        "reason_hi": reason_hi,
    }


def _build_fallback_result(
    transcript: str,
    craft_category: str | None,
    raw_material_cost: float | None,
    pricing_refs: list[dict[str, Any]],
    error_reason: str,
) -> dict[str, Any]:
    """Return a schema-valid fallback listing so malformed LLM output never crashes Step Functions."""
    category = (craft_category or "Handcrafted Artisan Product").replace("_", " ").title()
    snippet = transcript.strip()[:120] or "Handcrafted item by local Indian artisan."

    return {
        "status": "FALLBACK",
        "parseWarning": error_reason,
        "title_en": f"Handcrafted {category}",
        "title_hi": f"हस्तनिर्मित {category}",
        "description_en": [
            f"Authentic {category.lower()} crafted by skilled Indian artisans.",
            f"Artisan note: {snippet}",
            "Suitable for retail, gifting, and bulk B2B sourcing.",
            "Handle with care; clean gently according to material type.",
        ],
        "description_hi": [
            f"कुशल भारतीय कारीगरों द्वारा तैयार प्रामाणिक {category}।",
            "पारंपरिक तकनीक और उच्च गुणवत्ता वाली सामग्री से निर्मित।",
            "रिटेल, उपहार और थोक B2B ऑर्डर के लिए उपयुक्त।",
            "सावधानी से संभालें और सामग्री के अनुसार हल्की सफाई करें।",
        ],
        "tags": _normalize_tags([], category),
        "category": category,
        "pricing": _normalize_pricing({}, raw_material_cost, pricing_refs),
    }


def _validate_and_normalize(
    parsed: dict[str, Any],
    transcript: str,
    craft_category: str | None,
    raw_material_cost: float | None,
    pricing_refs: list[dict[str, Any]],
) -> dict[str, Any]:
    """Enforce strict output schema on parsed Bedrock JSON."""
    category = str(parsed.get("category") or craft_category or "Handicrafts").strip()
    title_en = str(parsed.get("title_en") or "").strip() or f"Handcrafted {category}"
    title_hi = str(parsed.get("title_hi") or "").strip() or f"हस्तनिर्मित {category}"

    fallback_bullets_en = [
        f"Authentic handcrafted {category.lower()} made by Indian artisans.",
        f"Details from artisan: {transcript.strip()[:120]}",
    ]
    fallback_bullets_hi = [
        f"भारतीय कारीगरों द्वारा हस्तनिर्मित {category}।",
        "पारंपरिक कारीगरी और टिकाऊ गुणवत्ता।",
    ]

    return {
        "status": "OK",
        "title_en": title_en[:120],
        "title_hi": title_hi[:120],
        "description_en": _normalize_bullets(parsed.get("description_en"), fallback_bullets_en),
        "description_hi": _normalize_bullets(parsed.get("description_hi"), fallback_bullets_hi),
        "tags": _normalize_tags(parsed.get("tags"), category),
        "category": category,
        "pricing": _normalize_pricing(parsed.get("pricing"), raw_material_cost, pricing_refs),
        "title_local": str(parsed.get("title_local") or "").strip()[:160],
        "description_local": _normalize_bullets(parsed.get("description_local"), [])
        if parsed.get("description_local")
        else [],
    }


def lambda_handler(event: dict[str, Any], context: Any) -> dict[str, Any]:
    """AWS Lambda entrypoint for Bedrock Nova Lite cataloging and dynamic pricing."""
    region = os.environ.get("AWS_REGION", DEFAULT_REGION)
    table_name = os.environ.get("TABLE_NAME", DEFAULT_TABLE_NAME)
    model_id = os.environ.get("BEDROCK_MODEL_ID", DEFAULT_MODEL_ID)

    studio_image_key = str(event.get("studioImageKey") or "").strip()
    transcript = str(event.get("transcript") or "").strip()
    bucket = str(event.get("bucket") or os.environ.get("MEDIA_BUCKET") or "").strip()

    if not studio_image_key:
        raise ValueError("Missing required input: 'studioImageKey'.")
    if not transcript:
        raise ValueError("Missing required input: 'transcript'.")
    if not bucket:
        raise ValueError("Missing S3 bucket: set 'MEDIA_BUCKET' env var or pass 'bucket' in event.")

    craft_category = event.get("craftCategory")
    material_tier = event.get("materialTier")
    raw_material_cost = _coerce_price(event.get("rawMaterialCost"))
    target_language = str(event.get("targetLanguageName") or "").strip() or None
    try:
        craft_days = int(event.get("craftDays") or 0) or None
    except (TypeError, ValueError):
        craft_days = None

    s3_client = boto3.client("s3", region_name=region)
    dynamodb_resource = boto3.resource("dynamodb", region_name=region)
    bedrock_client = boto3.client("bedrock-runtime", region_name=region)

    image_bytes, image_format = _fetch_s3_image(s3_client, bucket, studio_image_key)
    pricing_refs = _fetch_pricing_reference(dynamodb_resource, table_name, craft_category, material_tier)
    user_prompt = _build_user_prompt(
        transcript, craft_category, raw_material_cost, pricing_refs, target_language, craft_days
    )

    token_usage: dict[str, Any] = {}
    try:
        response = bedrock_client.converse(
            modelId=model_id,
            system=[{"text": SYSTEM_PROMPT}],
            messages=[
                {
                    "role": "user",
                    "content": [
                        {
                            "image": {
                                "format": image_format,
                                "source": {"bytes": image_bytes},
                            }
                        },
                        {"text": user_prompt},
                    ],
                }
            ],
            inferenceConfig={"temperature": 0.2, "maxTokens": 2000 if target_language else 1200},
        )
        token_usage = response.get("usage", {})
        content_blocks = response.get("output", {}).get("message", {}).get("content", [])
        raw_text = "\n".join(block["text"] for block in content_blocks if "text" in block)

        parsed_json = _extract_json_object(raw_text)
        result = _validate_and_normalize(
            parsed=parsed_json,
            transcript=transcript,
            craft_category=craft_category,
            raw_material_cost=raw_material_cost,
            pricing_refs=pricing_refs,
        )
    except (ValueError, json.JSONDecodeError) as parse_exc:
        logger.warning("Malformed Bedrock output, returning safe fallback: %s", parse_exc)
        result = _build_fallback_result(
            transcript=transcript,
            craft_category=craft_category,
            raw_material_cost=raw_material_cost,
            pricing_refs=pricing_refs,
            error_reason=f"LLM JSON parse failure: {parse_exc}",
        )
    except (ClientError, BotoCoreError) as aws_exc:
        logger.error("Bedrock converse call failed: %s", aws_exc)
        result = _build_fallback_result(
            transcript=transcript,
            craft_category=craft_category,
            raw_material_cost=raw_material_cost,
            pricing_refs=pricing_refs,
            error_reason=f"Bedrock invocation error: {aws_exc}",
        )

    result["metadata"] = {
        "modelId": model_id,
        "region": region,
        "bucket": bucket,
        "studioImageKey": studio_image_key,
        "referencePricingCount": len(pricing_refs),
        "tokenUsage": token_usage,
    }
    return result
