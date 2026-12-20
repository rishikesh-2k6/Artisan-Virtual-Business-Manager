"""Sarvam AI speech to text (saaras:v4) for the voice bot's spoken answers.

Shared by the AWS API Lambda (handler.py) and the laptop server (local_server.py).
The key comes from, in order: the SARVAM_API_KEY environment variable, the SSM Parameter
Store SecureString named by SARVAM_KEY_PARAM (on AWS), or the project's .env file (local).
It is never logged or returned.
"""

from __future__ import annotations

import base64
import binascii
import io
import os
import time
from pathlib import Path
from typing import Any

SARVAM_MODEL = "saaras:v4"
MAX_AUDIO_BYTES = 4 * 1024 * 1024  # a 30 s answer is ~0.1-0.5 MB; keeps under the Lambda payload limit

# App language code -> Sarvam BCP-47 code. Sarvam uses od-IN for Odia.
_SARVAM_CODES = {"or": "od-IN", "en": "en-IN"}
_SUPPORTED = {
    "hi", "bn", "kn", "ml", "mr", "or", "pa", "ta", "te", "en", "gu", "as", "ur", "ne",
    "kok", "ks", "sd", "sa", "sat", "mni", "brx", "mai", "doi",
}


class TranscriptionError(Exception):
    """Raised with a status code and a message that is safe to show the app."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status


def sarvam_language_code(app_language: str | None) -> str:
    code = (app_language or "").strip().lower()
    if code in _SARVAM_CODES:
        return _SARVAM_CODES[code]
    return f"{code}-IN" if code in _SUPPORTED else "unknown"  # unknown = auto-detect


_ssm_cache: dict[str, Any] = {"key": "", "at": 0.0}
_SSM_CACHE_SECONDS = 300


def _key_from_ssm(name: str) -> str:
    """Read the SecureString once per 5 minutes per Lambda container."""
    if time.time() - _ssm_cache["at"] < _SSM_CACHE_SECONDS:
        return _ssm_cache["key"]
    key = ""
    try:
        import boto3

        resp = boto3.client("ssm").get_parameter(Name=name, WithDecryption=True)
        key = resp["Parameter"]["Value"].strip()
    except Exception as exc:  # missing parameter / no permission -> speech service "not configured"
        print(f"Sarvam key not available from SSM ({type(exc).__name__})")
    _ssm_cache.update(key=key, at=time.time())
    return key


def _api_key() -> str:
    key = os.environ.get("SARVAM_API_KEY", "").strip()
    if not key and os.environ.get("SARVAM_KEY_PARAM"):
        key = _key_from_ssm(os.environ["SARVAM_KEY_PARAM"])
    if not key:  # local runs: read artisan-vbm/.env (absent on Lambda)
        env_file = Path(__file__).resolve().parents[2] / ".env"
        if env_file.exists():
            for line in env_file.read_text(encoding="utf-8").splitlines():
                name, sep, value = line.partition("=")
                if sep and name.strip() == "SARVAM_API_KEY":
                    key = value.strip()
    return key


def is_configured() -> bool:
    return bool(_api_key())


def transcribe_base64(audio_base64: str, app_language: str | None, filename: str = "answer.m4a") -> dict[str, Any]:
    """Transcribe a base64 audio clip (<= 30 s). Returns transcript + detected language."""
    key = _api_key()
    if not key:
        raise TranscriptionError(503, "Speech service is not configured on the server.")
    if not audio_base64:
        raise TranscriptionError(400, "audioBase64 is required.")
    try:
        audio = base64.b64decode(audio_base64, validate=True)
    except (binascii.Error, ValueError):
        raise TranscriptionError(400, "audioBase64 is not valid base64.") from None
    if not audio:
        raise TranscriptionError(400, "The recording is empty.")
    if len(audio) > MAX_AUDIO_BYTES:
        raise TranscriptionError(413, "The recording is too long. Keep answers under 30 seconds.")

    from sarvamai import SarvamAI  # imported lazily so other routes never pay for it

    language = sarvam_language_code(app_language)
    stream = io.BytesIO(audio)
    stream.name = os.path.basename(filename) or "answer.m4a"  # lets the SDK send a sensible file name
    try:
        response = SarvamAI(api_subscription_key=key).speech_to_text.transcribe(
            file=stream, model=SARVAM_MODEL, mode="transcribe", language_code=language,
        )
    except Exception as exc:  # SDK raises typed HTTP errors; never echo the key
        status = getattr(exc, "status_code", None) or 502
        raise TranscriptionError(502 if status >= 500 or status in (401, 403) else status,
                                 f"Speech service error ({status}).") from None
    return {
        "transcript": (response.transcript or "").strip(),
        "languageCode": response.language_code or language,
        "model": SARVAM_MODEL,
        "provider": "sarvam",
    }
