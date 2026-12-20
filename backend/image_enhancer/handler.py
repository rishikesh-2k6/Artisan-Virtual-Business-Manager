"""Stage 3 Lambda: AI Image Enhancer & Studio (Docker Container Image).

Downloads a raw product photo from S3, runs blur & lighting quality checks,
removes cluttered backgrounds with rembg (with a safe Pillow fallback if
memory limits are hit), enhances exposure/contrast, centers the product on a
1024x1024 pure #FFFFFF studio canvas, and uploads to studio/<filename>.jpg.
"""

from __future__ import annotations

import io
import logging
import os
from pathlib import Path
from typing import Any

import boto3
import numpy as np
from PIL import Image, ImageEnhance, ImageOps

logger = logging.getLogger(__name__)
logger.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

DEFAULT_REGION = "ap-south-1"
STUDIO_SIZE = 1024
CANVAS_PADDING_RATIO = 0.84  # Product occupies up to 84% of 1024x1024 studio frame
MIN_SHARPNESS_SCORE = 45.0
MIN_BRIGHTNESS = 45.0
MAX_BRIGHTNESS = 235.0

os.environ.setdefault("U2NET_HOME", "/tmp/.u2net")

_REMBG_SESSION: Any = None


def _get_rembg_session() -> Any:
    """Lazy-load lightweight u2netp rembg session, preferring baked /var/task/.u2net."""
    global _REMBG_SESSION
    if _REMBG_SESSION is not None:
        return _REMBG_SESSION

    if Path("/var/task/.u2net").exists():
        os.environ["U2NET_HOME"] = "/var/task/.u2net"
    else:
        os.environ["U2NET_HOME"] = "/tmp/.u2net"

    from rembg import new_session

    _REMBG_SESSION = new_session("u2netp")
    return _REMBG_SESSION


def assess_image_quality(image: Image.Image) -> dict[str, Any]:
    """Check image sharpness (Laplacian variance) and brightness for retake hints."""
    gray = np.asarray(image.convert("L"), dtype=np.float32)
    # 2D discrete Laplacian via numpy slicing (zero OpenCV dependency needed)
    laplacian = (
        gray[:-2, 1:-1]
        + gray[2:, 1:-1]
        + gray[1:-1, :-2]
        + gray[1:-1, 2:]
        - 4.0 * gray[1:-1, 1:-1]
    )
    sharpness = float(np.var(laplacian))
    brightness = float(np.mean(gray))

    warnings: list[str] = []
    if sharpness < MIN_SHARPNESS_SCORE:
        warnings.append("blurry_image")
    if brightness < MIN_BRIGHTNESS:
        warnings.append("low_light")
    elif brightness > MAX_BRIGHTNESS:
        warnings.append("overexposed")

    return {
        "sharpnessScore": round(sharpness, 2),
        "brightnessScore": round(brightness, 2),
        "qualityOk": len(warnings) == 0,
        "warnings": warnings,
    }


MAX_CONTRAST_GAIN = 1.6


def _gentle_contrast_stretch(rgb: Image.Image) -> Image.Image:
    """Stretch brightness using the 1st-99th luminance percentiles, same gain on every channel.

    ImageOps.autocontrast stretches each channel separately (grey walls turn cyan) and has no
    gain limit (a low-contrast photo gets blown out), so the gain here is capped.
    """
    arr = np.asarray(rgb, dtype=np.float32)
    lum = arr @ np.array([0.299, 0.587, 0.114], dtype=np.float32)
    lo, hi = np.percentile(lum, [1, 99])
    if hi - lo < 1:
        return rgb
    gain = min(MAX_CONTRAST_GAIN, 255.0 / (hi - lo))
    mid = (lo + hi) / 2.0
    new_lum = (lum - mid) * gain + 127.5
    out = arr + (new_lum - lum)[..., None]  # same shift on R, G, B keeps the product's true colour
    return Image.fromarray(np.clip(out, 0, 255).astype(np.uint8), "RGB")


def _auto_enhance_lighting(image: Image.Image) -> Image.Image:
    """Apply gentle auto-contrast, brightness normalization, and subtle sharpness."""
    rgb = image.convert("RGB")
    gray_mean = float(np.mean(np.asarray(rgb.convert("L"), dtype=np.float32)))

    if gray_mean < 95:
        factor = min(1.38, 115.0 / max(gray_mean, 30.0))
        rgb = ImageEnhance.Brightness(rgb).enhance(factor)
    elif gray_mean > 205:
        rgb = ImageEnhance.Brightness(rgb).enhance(0.9)

    rgb = _gentle_contrast_stretch(rgb)
    rgb = ImageEnhance.Color(rgb).enhance(1.06)
    rgb = ImageEnhance.Sharpness(rgb).enhance(1.15)
    return rgb


def _remove_background_with_fallback(image: Image.Image) -> tuple[Image.Image, str]:
    """Remove background via rembg; fall back to Pillow center crop on failure."""
    try:
        from rembg import remove

        session = _get_rembg_session()
        rgba = remove(image.convert("RGBA"), session=session)
        return rgba, "rembg_u2netp"
    except Exception as exc:
        logger.warning("rembg failed or unavailable (%s); using Pillow auto-crop fallback.", exc)
        # Safe fallback: trim outer 6% edge margin and keep opaque RGBA
        w, h = image.size
        crop_box = (int(w * 0.06), int(h * 0.06), int(w * 0.94), int(h * 0.94))
        cropped = image.crop(crop_box).convert("RGBA")
        return cropped, "pillow_fallback"


def _place_on_white_studio_canvas(foreground_rgba: Image.Image) -> Image.Image:
    """Trim transparent margins and center product on a 1024x1024 #FFFFFF canvas."""
    alpha = foreground_rgba.getchannel("A")
    bbox = alpha.getbbox()
    subject = foreground_rgba.crop(bbox) if bbox else foreground_rgba

    max_dim = int(STUDIO_SIZE * CANVAS_PADDING_RATIO)
    subject.thumbnail((max_dim, max_dim), Image.Resampling.LANCZOS)

    canvas = Image.new("RGB", (STUDIO_SIZE, STUDIO_SIZE), (255, 255, 255))
    offset_x = (STUDIO_SIZE - subject.width) // 2
    offset_y = (STUDIO_SIZE - subject.height) // 2
    canvas.paste(subject.convert("RGB"), (offset_x, offset_y), subject.getchannel("A"))
    return canvas


def enhance_image_bytes(raw_bytes: bytes) -> tuple[bytes, dict[str, Any]]:
    """Run full enhancement pipeline on raw image bytes and return JPEG bytes + metrics."""
    original = ImageOps.exif_transpose(Image.open(io.BytesIO(raw_bytes)))
    quality = assess_image_quality(original)
    lit = _auto_enhance_lighting(original)
    cutout, bg_method = _remove_background_with_fallback(lit)
    studio_img = _place_on_white_studio_canvas(cutout)

    out_buf = io.BytesIO()
    studio_img.save(out_buf, format="JPEG", quality=92, optimize=True)
    return out_buf.getvalue(), {"quality": quality, "backgroundMethod": bg_method}


def lambda_handler(event: dict[str, Any], context: Any) -> dict[str, Any]:
    """AWS Lambda entrypoint for Stage 3 AI Image Enhancer & Studio."""
    region = os.environ.get("AWS_REGION", DEFAULT_REGION)
    bucket = str(event.get("bucket") or os.environ.get("MEDIA_BUCKET") or "").strip()
    raw_key = str(event.get("rawImageKey") or "").strip()

    if not bucket:
        raise ValueError("Missing S3 bucket: set 'MEDIA_BUCKET' or pass 'bucket' in event.")
    if not raw_key:
        raise ValueError("Missing required input: 'rawImageKey'.")

    filename = Path(raw_key).stem
    studio_key = str(event.get("studioImageKey") or f"studio/{filename}.jpg")

    s3 = boto3.client("s3", region_name=region)
    obj = s3.get_object(Bucket=bucket, Key=raw_key)
    raw_bytes = obj["Body"].read()

    studio_bytes, details = enhance_image_bytes(raw_bytes)
    s3.put_object(
        Bucket=bucket,
        Key=studio_key,
        Body=studio_bytes,
        ContentType="image/jpeg",
    )

    return {
        "status": "OK",
        "bucket": bucket,
        "rawImageKey": raw_key,
        "studioImageKey": studio_key,
        "studioSize": f"{STUDIO_SIZE}x{STUDIO_SIZE}",
        "outputBytes": len(studio_bytes),
        **details,
    }
