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
from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageOps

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


MAX_CONTRAST_GAIN = 1.35


def _gentle_contrast_stretch(rgb: Image.Image, subject: np.ndarray | None = None) -> Image.Image:
    """Stretch brightness using the 1st-99th luminance percentiles, same gain on every channel.

    ImageOps.autocontrast stretches each channel separately (grey walls turn cyan) and has no
    gain limit (a low-contrast photo gets blown out), so the gain here is capped.
    """
    arr = np.asarray(rgb, dtype=np.float32)
    lum = arr @ np.array([0.299, 0.587, 0.114], dtype=np.float32)
    sample = lum[subject] if subject is not None and subject.any() else lum
    lo, hi = np.percentile(sample, [1, 99])
    if hi - lo < 1:
        return rgb
    gain = min(MAX_CONTRAST_GAIN, 255.0 / (hi - lo))
    # Pivot on the photo's own average brightness: stretching around mid-grey (127.5)
    # darkened products shot against light walls.
    mean = float(sample.mean())
    new_lum = (lum - mean) * gain + mean
    out = arr + (new_lum - lum)[..., None]  # same shift on R, G, B keeps the product's true colour
    return Image.fromarray(np.clip(out, 0, 255).astype(np.uint8), "RGB")


def _auto_enhance_lighting(image: Image.Image, alpha: Image.Image | None = None) -> Image.Image:
    """Apply gentle auto-contrast, brightness normalization, and subtle sharpness.

    With [alpha] (the cut-out), light is measured on the product only, so a bright wall
    or cloth around it no longer makes a dark product darker.
    """
    rgb = image.convert("RGB")
    gray = np.asarray(rgb.convert("L"), dtype=np.float32)
    subject = np.asarray(alpha, dtype=np.uint8) > 128 if alpha is not None else None
    if subject is not None and subject.mean() < 0.01:
        subject = None
    gray_mean = float(gray[subject].mean() if subject is not None else gray.mean())

    if gray_mean < 95:
        factor = min(1.38, 115.0 / max(gray_mean, 30.0))
        rgb = ImageEnhance.Brightness(rgb).enhance(factor)
    elif gray_mean > 205:
        rgb = ImageEnhance.Brightness(rgb).enhance(0.9)

    rgb = _gentle_contrast_stretch(rgb, subject)
    rgb = ImageEnhance.Color(rgb).enhance(1.06)
    rgb = ImageEnhance.Sharpness(rgb).enhance(1.15)
    return rgb


WORK_SIZE = 384          # mask is computed on a small copy, then scaled up
MIN_SUBJECT_SHARE = 0.03  # a cut-out smaller than this, or larger than MAX, is not trusted
MAX_SUBJECT_SHARE = 0.92


def _features(arr: np.ndarray) -> np.ndarray:
    """Per-pixel colour features: chroma weighted over brightness, so a soft shadow on the
    wall (same colour, darker) still counts as background."""
    total = arr.sum(axis=-1, keepdims=True) + 1.0
    chroma = arr[..., :2] / total * 3.0 * 255.0          # r, g share of brightness
    lum = (arr @ np.array([0.299, 0.587, 0.114], dtype=np.float32))[..., None]
    return np.concatenate([chroma * 1.0, lum * 0.45], axis=-1)


def _plain_background_mask(image: Image.Image) -> Image.Image | None:
    """Cut out a product photographed against a plain background (wall, cloth, floor).

    The background colours are learnt from the photo's outer border; pixels close to
    them AND connected to the border are background, so similar colours inside the
    product are kept. Returns an 'L' mask (255 = product) at full size, or None when the
    result is not trustworthy (busy background, product touching every edge).
    """
    rgb = image.convert("RGB")
    small = rgb.copy()
    small.thumbnail((WORK_SIZE, WORK_SIZE), Image.Resampling.BILINEAR)
    small = small.filter(ImageFilter.MedianFilter(3))
    arr = np.asarray(small, dtype=np.float32)
    h, w = arr.shape[:2]
    feats = _features(arr)

    ring = max(2, int(min(h, w) * 0.04))
    border = np.concatenate([feats[:ring].reshape(-1, 3), feats[-ring:].reshape(-1, 3),
                             feats[:, :ring].reshape(-1, 3), feats[:, -ring:].reshape(-1, 3)])
    # A few representative background colours (simple k-means) handle uneven light.
    rng = np.random.default_rng(7)
    centres = border[rng.choice(len(border), size=min(6, len(border)), replace=False)]
    for _ in range(8):
        d = ((border[:, None, :] - centres[None]) ** 2).sum(-1)
        nearest = d.argmin(1)
        for k in range(len(centres)):
            members = border[nearest == k]
            if len(members):
                centres[k] = members.mean(0)
    border_dist = np.sqrt(((border[:, None, :] - centres[None]) ** 2).sum(-1).min(1))
    threshold = max(14.0, float(np.percentile(border_dist, 97)) * 1.6)

    dist = np.sqrt(((feats[..., None, :] - centres[None, None]) ** 2).sum(-1).min(-1))
    candidate = np.where(dist < threshold, 255, 0).astype(np.uint8)

    # Background = candidate pixels connected to the edge (flood fill from a 1px frame).
    framed = Image.new("L", (w + 2, h + 2), 255)
    framed.paste(Image.fromarray(candidate, "L"), (1, 1))
    ImageDraw.floodfill(framed, (0, 0), 128)
    connected = np.asarray(framed, dtype=np.uint8)[1:-1, 1:-1] == 128
    subject = np.where(connected, 0, 255).astype(np.uint8)

    # Open (drop specks of noise), then close (fill small gaps along the edge).
    mask = Image.fromarray(subject, "L").filter(ImageFilter.MinFilter(5)).filter(ImageFilter.MaxFilter(5))
    mask = mask.filter(ImageFilter.MaxFilter(3)).filter(ImageFilter.MinFilter(3))
    share = float(np.asarray(mask, dtype=np.float32).mean() / 255.0)
    if not (MIN_SUBJECT_SHARE <= share <= MAX_SUBJECT_SHARE):
        logger.info("Plain-background cut-out not trusted (subject share %.2f).", share)
        return None
    return mask.resize(rgb.size, Image.Resampling.BILINEAR).filter(ImageFilter.GaussianBlur(1.2))


def _remove_background_with_fallback(image: Image.Image) -> tuple[Image.Image, str]:
    """Cut the product out: rembg when installed (container image), otherwise the
    plain-background cut-out. If neither is reliable, keep the whole photo."""
    try:
        from rembg import remove

        session = _get_rembg_session()
        rgba = remove(image.convert("RGBA"), session=session)
        return rgba, "rembg_u2netp"
    except Exception as exc:  # zip Lambda has no rembg: expected
        logger.info("rembg unavailable (%s); using plain-background cut-out.", type(exc).__name__)
    try:
        mask = _plain_background_mask(image)
    except Exception:  # never fail the listing because of the cut-out
        logger.exception("Plain-background cut-out failed.")
        mask = None
    if mask is not None:
        rgba = image.convert("RGBA")
        rgba.putalpha(mask)
        return rgba, "plain_background_cutout"
    return image.convert("RGBA"), "no_cutout"


def _place_on_white_studio_canvas(foreground_rgba: Image.Image) -> Image.Image:
    """Trim transparent margins and center product on a 1024x1024 #FFFFFF canvas."""
    alpha = foreground_rgba.getchannel("A")
    bbox = alpha.getbbox()
    subject = foreground_rgba.crop(bbox) if bbox else foreground_rgba

    max_dim = int(STUDIO_SIZE * CANVAS_PADDING_RATIO)
    subject.thumbnail((max_dim, max_dim), Image.Resampling.LANCZOS)

    canvas = Image.new("RGB", (STUDIO_SIZE, STUDIO_SIZE), (255, 255, 255))
    if bbox is None or alpha.getextrema()[0] == 255:
        # Nothing was cut out: fill the square with the photo itself (centre crop) rather
        # than shrinking the whole photo, background and all, into a box on white.
        return ImageOps.fit(foreground_rgba.convert("RGB"), (STUDIO_SIZE, STUDIO_SIZE),
                            Image.Resampling.LANCZOS)
    offset_x = (STUDIO_SIZE - subject.width) // 2
    offset_y = (STUDIO_SIZE - subject.height) // 2
    canvas.paste(subject.convert("RGB"), (offset_x, offset_y), subject.getchannel("A"))
    return canvas


def enhance_image_bytes(raw_bytes: bytes) -> tuple[bytes, dict[str, Any]]:
    """Run full enhancement pipeline on raw image bytes and return JPEG bytes + metrics."""
    original = ImageOps.exif_transpose(Image.open(io.BytesIO(raw_bytes)))
    quality = assess_image_quality(original)
    cutout, bg_method = _remove_background_with_fallback(original)
    lit = _auto_enhance_lighting(cutout.convert("RGB"), cutout.getchannel("A"))
    lit_rgba = lit.convert("RGBA")
    lit_rgba.putalpha(cutout.getchannel("A"))
    studio_img = _place_on_white_studio_canvas(lit_rgba)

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
