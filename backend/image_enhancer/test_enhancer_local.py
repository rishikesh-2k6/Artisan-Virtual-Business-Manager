"""Offline local test for Stage 3 (image_enhancer/handler.py)."""

from __future__ import annotations

import io
import json
import sys
from pathlib import Path
from unittest.mock import MagicMock, patch

from PIL import Image, ImageDraw

CURRENT_DIR = Path(__file__).resolve().parent
if str(CURRENT_DIR) not in sys.path:
    sys.path.insert(0, str(CURRENT_DIR))

import handler  # noqa: E402


def _make_sample_product_photo() -> bytes:
    """Create a synthetic cluttered product photo (dark background + colorful center)."""
    img = Image.new("RGB", (640, 480), (48, 42, 36))
    draw = ImageDraw.Draw(img)
    draw.rectangle([180, 90, 460, 390], fill=(165, 32, 48), outline=(228, 185, 65), width=8)
    draw.line([180, 140, 460, 140], fill=(240, 200, 80), width=6)
    draw.line([180, 340, 460, 340], fill=(240, 200, 80), width=6)
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=90)
    return buf.getvalue()


def main() -> None:
    raw_bytes = _make_sample_product_photo()
    uploaded: dict[str, bytes] = {}

    mock_s3 = MagicMock()
    mock_s3.get_object.return_value = {"Body": io.BytesIO(raw_bytes)}

    def fake_put_object(**kwargs):
        uploaded[kwargs["Key"]] = kwargs["Body"]
        return {}

    mock_s3.put_object.side_effect = fake_put_object

    event = {
        "bucket": "artisan-media-123456789012",
        "rawImageKey": "raw/sample_stole.jpg",
    }

    with patch("handler.boto3.client", return_value=mock_s3):
        result = handler.lambda_handler(event, None)

    out_bytes = uploaded["studio/sample_stole.jpg"]
    out_img = Image.open(io.BytesIO(out_bytes))
    assert out_img.size == (1024, 1024), f"Expected 1024x1024, got {out_img.size}"

    print(json.dumps(result, indent=2))
    print(f"[OK] Output image verified: {out_img.size}, {len(out_bytes)} bytes")


if __name__ == "__main__":
    main()
