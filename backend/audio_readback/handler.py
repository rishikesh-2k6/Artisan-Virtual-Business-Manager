"""Stage 4 Lambda: Audio Readback Generator (Amazon Polly + Bhashini-ready TTS interface).

Generates a short Hindi (hi-IN) or Indian English (en-IN) audio confirmation clip
for low-literacy artisans and saves it under audio/readback_<id>.mp3 in S3.
"""

from __future__ import annotations

import logging
import os
import urllib.request
from typing import Any

import boto3
from botocore.exceptions import BotoCoreError, ClientError

logger = logging.getLogger(__name__)
logger.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

DEFAULT_REGION = "ap-south-1"

# Amazon Polly Indian voice mapping (Kajal supports neural hi-IN and en-IN)
POLLY_VOICES = {
    "hi": ("hi-IN", "Kajal", "neural"),
    "hi-IN": ("hi-IN", "Kajal", "neural"),
    "en": ("en-IN", "Kajal", "neural"),
    "en-IN": ("en-IN", "Kajal", "neural"),
}


def build_readback_script(
    title_en: str,
    title_hi: str,
    optimal_price: int | float,
    language: str,
) -> str:
    """Compose a friendly, concise voice confirmation summary."""
    price_int = int(round(float(optimal_price or 0)))
    if language.startswith("en"):
        return (
            f"Namaste! Your product {title_en} is ready. "
            f"Suggested selling price is {price_int} rupees. "
            "Tap the green button to publish it to buyers."
        )
    return (
        f"नमस्ते! आपका उत्पाद {title_hi} तैयार है। "
        f"सुझाई गई कीमत {price_int} रुपये है। "
        "इसे आगे भेजने के लिए हरा बटन दबाएं।"
    )


def synthesize_with_polly(text: str, language: str, region: str) -> bytes:
    """Synthesize MP3 audio via Amazon Polly."""
    lang_code, voice_id, engine = POLLY_VOICES.get(language, ("hi-IN", "Kajal", "neural"))
    polly = boto3.client("polly", region_name=region)

    try:
        resp = polly.synthesize_speech(
            Text=text,
            OutputFormat="mp3",
            VoiceId=voice_id,
            LanguageCode=lang_code,
            Engine=engine,
        )
    except ClientError:
        # Fallback to standard Aditi/Raveena if neural engine is unavailable
        fallback_voice = "Raveena" if lang_code == "en-IN" else "Aditi"
        resp = polly.synthesize_speech(
            Text=text,
            OutputFormat="mp3",
            VoiceId=fallback_voice,
            LanguageCode=lang_code,
            Engine="standard",
        )
    return resp["AudioStream"].read()


def synthesize_with_bhashini_hook(text: str, language: str, region: str) -> bytes:
    """Optional Bhashini TTS integration point via BHASHINI_TTS_URL env var.

    Falls back to Amazon Polly if Bhashini endpoint/key are not configured.
    """
    bhashini_url = os.environ.get("BHASHINI_TTS_URL", "").strip()
    bhashini_key = os.environ.get("BHASHINI_API_KEY", "").strip()
    if not bhashini_url or not bhashini_key:
        return synthesize_with_polly(text, language, region)

    import base64
    import json

    payload = json.dumps(
        {
            "pipelineTasks": [
                {
                    "taskType": "tts",
                    "config": {"language": {"sourceLanguage": language.split("-")[0]}},
                }
            ],
            "inputData": {"input": [{"source": text}]},
        }
    ).encode("utf-8")

    req = urllib.request.Request(
        bhashini_url,
        data=payload,
        headers={
            "Content-Type": "application/json",
            "Authorization": bhashini_key,
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=15) as res:
        body = json.loads(res.read().decode("utf-8"))
        audio_b64 = body["pipelineResponse"][0]["audio"][0]["audioContent"]
        return base64.b64decode(audio_b64)


def lambda_handler(event: dict[str, Any], context: Any) -> dict[str, Any]:
    """AWS Lambda entrypoint for Stage 4 Audio Readback."""
    region = os.environ.get("AWS_REGION", DEFAULT_REGION)
    bucket = str(event.get("bucket") or os.environ.get("MEDIA_BUCKET") or "").strip()
    product_id = str(event.get("productId") or "demo").strip()
    language = str(event.get("language") or "hi").strip()

    title_en = str(event.get("title_en") or "Handcrafted Product").strip()
    title_hi = str(event.get("title_hi") or "हस्तनिर्मित उत्पाद").strip()
    optimal_price = event.get("optimalPrice", 0)

    script_text = build_readback_script(title_en, title_hi, optimal_price, language)
    readback_key = f"audio/readback_{product_id}.mp3"

    if not bucket:
        return {
            "status": "SKIPPED",
            "reason": "No MEDIA_BUCKET configured",
            "scriptText": script_text,
            "readbackAudioKey": "",
        }

    try:
        audio_bytes = synthesize_with_bhashini_hook(script_text, language, region)
        s3 = boto3.client("s3", region_name=region)
        s3.put_object(
            Bucket=bucket,
            Key=readback_key,
            Body=audio_bytes,
            ContentType="audio/mpeg",
        )
        return {
            "status": "OK",
            "bucket": bucket,
            "readbackAudioKey": readback_key,
            "scriptText": script_text,
            "bytes": len(audio_bytes),
        }
    except (ClientError, BotoCoreError, Exception) as exc:
        logger.warning("Audio readback generation failed (non-fatal): %s", exc)
        return {
            "status": "FALLBACK",
            "error": str(exc),
            "readbackAudioKey": "",
            "scriptText": script_text,
        }
