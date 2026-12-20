"""Local test runner for Stage 2 (catalog_and_price/handler.py).

Supports:
  --mode mock (default): Zero-cost offline tests verifying happy path, markdown/
                         trailing-comma JSON recovery, and malformed-output fallback.
  --mode aws           : Live invocation against S3, DynamoDB, and Amazon Bedrock
                         (amazon.nova-lite-v1:0) in ap-south-1.
"""

from __future__ import annotations

import argparse
import io
import json
import os
import sys
from decimal import Decimal
from pathlib import Path
from typing import Any
from unittest.mock import MagicMock, patch

# Ensure local handler import works regardless of working directory
CURRENT_DIR = Path(__file__).resolve().parent
if str(CURRENT_DIR) not in sys.path:
    sys.path.insert(0, str(CURRENT_DIR))

import handler  # noqa: E402

# Minimal valid 1x1 JPEG header + EOI bytes for offline mock image reads
SAMPLE_JPEG_BYTES = (
    b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
    b"\xff\xdb\x00C\x00\x08\x06\x06\x07\x06\x05\x08\x07\x07\x07\t\t\x08\n\x0c"
    b"\x14\r\x0c\x0b\x0b\x0c\x19\x12\x13\x0f\xff\xd9"
)


def _load_sample_event(event_path: Path) -> dict[str, Any]:
    with event_path.open("r", encoding="utf-8") as fp:
        return json.load(fp)


def _assert_valid_schema(result: dict[str, Any]) -> None:
    required_keys = {
        "status",
        "title_en",
        "title_hi",
        "description_en",
        "description_hi",
        "tags",
        "category",
        "pricing",
    }
    missing = required_keys - set(result.keys())
    assert not missing, f"Missing keys in output: {missing}"
    assert isinstance(result["description_en"], list) and len(result["description_en"]) >= 2
    assert isinstance(result["description_hi"], list) and len(result["description_hi"]) >= 2
    assert isinstance(result["tags"], list) and 8 <= len(result["tags"]) <= 10

    pricing = result["pricing"]
    assert pricing["min"] <= pricing["optimal"] <= pricing["max"], f"Unordered prices: {pricing}"
    assert pricing["reason_en"] and pricing["reason_hi"]


def _build_mock_boto3(bedrock_reply_text: str):
    """Build mocked S3, DynamoDB, and Bedrock Runtime clients."""
    mock_s3 = MagicMock()
    mock_s3.get_object.return_value = {"Body": io.BytesIO(SAMPLE_JPEG_BYTES)}

    mock_table = MagicMock()
    mock_table.get_item.return_value = {
        "Item": {
            "PK": "CATEGORY#HANDLOOM_STOLE",
            "SK": "TIER#BANARASI_SILK",
            "craftLabel": "Banarasi Silk Stole / Dupatta",
            "baseMinPrice": Decimal("1400"),
            "baseMaxPrice": Decimal("3200"),
            "typicalMarginPct": Decimal("35"),
        }
    }
    mock_ddb = MagicMock()
    mock_ddb.Table.return_value = mock_table

    mock_bedrock = MagicMock()
    mock_bedrock.converse.return_value = {
        "output": {"message": {"content": [{"text": bedrock_reply_text}]}},
        "usage": {"inputTokens": 420, "outputTokens": 260, "totalTokens": 680},
    }

    def client_factory(service_name: str, **kwargs: Any) -> Any:
        if service_name == "s3":
            return mock_s3
        if service_name == "bedrock-runtime":
            return mock_bedrock
        raise ValueError(f"Unexpected boto3.client({service_name})")

    def resource_factory(service_name: str, **kwargs: Any) -> Any:
        if service_name == "dynamodb":
            return mock_ddb
        raise ValueError(f"Unexpected boto3.resource({service_name})")

    return client_factory, resource_factory, mock_bedrock


def run_mock_tests(event: dict[str, Any]) -> None:
    """Run offline unit-style verification for Stage 2 without spending AWS credits."""
    clean_llm_json = json.dumps(
        {
            "title_en": "Handwoven Maroon Banarasi Katan Silk Stole with Zari Border",
            "title_hi": "ज़री बॉर्डर के साथ हस्तनिर्मित मैरून बनारसी कतान सिल्क स्टोल",
            "description_en": [
                "Authentic handloom Banarasi Katan silk weave crafted by Varanasi artisans.",
                "Rich maroon drape accented with intricate golden zari border motifs.",
                "Ideal for festive wear, weddings, gifting, and boutique B2B sourcing.",
                "Care: Dry clean only; store folded in breathable muslin cloth.",
            ],
            "description_hi": [
                "वाराणसी के कुशल कारीगरों द्वारा पारंपरिक हैंडलूम कतान सिल्क बुनाई।",
                "सुनहरे ज़री बॉर्डर और आकर्षक मैरून रंग में प्रीमियम फिनिश।",
                "त्योहारों, शादी-ब्याह, उपहार और B2B बुटीक ऑर्डर के लिए उत्तम।",
                "देखभाल: केवल ड्राई क्लीन करें और सूती मलमल के कपड़े में रखें।",
            ],
            "tags": [
                "banarasi silk stole",
                "katan silk dupatta",
                "handloom maroon stole",
                "golden zari border",
                "indian handloom",
                "varanasi silk",
                "artisan ethnic wear",
                "festive silk wrap",
                "b2b handloom",
            ],
            "category": "Handloom Textiles & Stoles",
            "pricing": {
                "min": 1550,
                "optimal": 2150,
                "max": 2950,
                "reason_en": "Covers INR 900 raw silk & zari cost, 4 days of handloom labor, and standard marketplace margin.",
                "reason_hi": "₹900 कच्चे रेशम की लागत, 4 दिन की कारीगरी और मार्केटप्लेस मार्जिन को ध्यान में रखकर सुझाई गई कीमत।",
            },
        },
        ensure_ascii=False,
    )

    print("=== [Test 1/3] Happy Path (Mocked S3 + DynamoDB + Bedrock Nova Lite) ===")
    c_factory, r_factory, mock_bedrock = _build_mock_boto3(clean_llm_json)
    with patch("handler.boto3.client", side_effect=c_factory), patch("handler.boto3.resource", side_effect=r_factory):
        res1 = handler.lambda_handler(event, None)
    _assert_valid_schema(res1)
    assert res1["status"] == "OK"
    assert mock_bedrock.converse.call_args.kwargs["modelId"] == "apac.amazon.nova-lite-v1:0"
    print(json.dumps(res1, indent=2, ensure_ascii=False))
    print("[OK] Test 1 passed.\n")

    print("=== [Test 2/3] Markdown Fence + Trailing Comma Recovery ===")
    messy_llm_json = (
        "Here is your catalog JSON:\n```json\n"
        + clean_llm_json[:-1]
        + ',\n}\n```\nHope this helps!'
    )
    c_factory, r_factory, _ = _build_mock_boto3(messy_llm_json)
    with patch("handler.boto3.client", side_effect=c_factory), patch("handler.boto3.resource", side_effect=r_factory):
        res2 = handler.lambda_handler(event, None)
    _assert_valid_schema(res2)
    assert res2["status"] == "OK"
    print("[OK] Test 2 passed (recovered clean JSON from fenced + trailing-comma reply).\n")

    print("=== [Test 3/3] Malformed Non-JSON Fallback Safety ===")
    c_factory, r_factory, _ = _build_mock_boto3("Sorry, I cannot process this right now.")
    with patch("handler.boto3.client", side_effect=c_factory), patch("handler.boto3.resource", side_effect=r_factory):
        res3 = handler.lambda_handler(event, None)
    _assert_valid_schema(res3)
    assert res3["status"] == "FALLBACK"
    print("[OK] Test 3 passed (safe FALLBACK payload returned without crashing pipeline).\n")


def run_aws_test(event: dict[str, Any], local_image: str | None) -> None:
    """Run live Stage 2 invocation against AWS S3, DynamoDB, and Bedrock Nova Lite."""
    import boto3

    bucket = os.environ.get("MEDIA_BUCKET") or event.get("bucket")
    region = os.environ.get("AWS_REGION", "ap-south-1")
    if not bucket:
        raise SystemExit("Set MEDIA_BUCKET environment variable or 'bucket' in sample_event.json.")

    event["bucket"] = bucket
    if local_image:
        img_path = Path(local_image)
        if not img_path.is_file():
            raise SystemExit(f"Image file not found: {img_path}")
        s3 = boto3.client("s3", region_name=region)
        print(f"[INFO] Uploading {img_path} -> s3://{bucket}/{event['studioImageKey']} ...")
        s3.upload_file(str(img_path), bucket, event["studioImageKey"])

    print(f"[INFO] Invoking handler.lambda_handler against AWS ({region})...")
    result = handler.lambda_handler(event, None)
    _assert_valid_schema(result)
    print(json.dumps(result, indent=2, ensure_ascii=False))


def main() -> None:
    parser = argparse.ArgumentParser(description="Local Stage 2 test runner")
    parser.add_argument("--mode", choices=["mock", "aws"], default="mock")
    parser.add_argument("--event", default=str(CURRENT_DIR / "sample_event.json"))
    parser.add_argument("--image", default=None, help="Optional local image to upload in --mode aws")
    args = parser.parse_args()

    event = _load_sample_event(Path(args.event))
    if args.mode == "mock":
        run_mock_tests(event)
    else:
        run_aws_test(event, args.image)


if __name__ == "__main__":
    main()
