"""Server-side text-to-speech for app languages the phone cannot speak.

Android's built-in voice engine has no voices for Odia, Assamese, Maithili,
Santali, Manipuri or Bodo, so the app asks POST /speak for these instead:

- Devanagari-script text (Maithili, Bodo, Santali as written in the app) is read
  by Amazon Polly's Hindi voice (Kajal, neural), keeping this on AWS.
- Odia is read by Sarvam AI's native Odia voice; Assamese and Manipuri (written in
  the Bengali-Assamese script in the app) by Sarvam's Bengali voice. Polly has no
  voice for either script.

Returns MP3 audio. The Sarvam key is read the same way as for speech to text
(env, then SSM, then .env) and is never logged or returned.
"""
from __future__ import annotations

import base64
import hashlib
import logging
import os
from collections import OrderedDict
from typing import Any

import sarvam_stt

MAX_CHARS = 500
logger = logging.getLogger(__name__)

# app language -> (engine, engine language code)
VOICES: dict[str, tuple[str, str]] = {
    "or": ("sarvam", "od-IN"),
    "as": ("sarvam", "bn-IN"),
    "mni": ("sarvam", "bn-IN"),
    "mai": ("polly", "hi-IN"),
    "brx": ("polly", "hi-IN"),
    "sat": ("polly", "hi-IN"),
}

_cache: "OrderedDict[str, bytes]" = OrderedDict()  # warm Lambda: repeated UI phrases
_CACHE_SIZE = 200


class SpeechError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status


def supported_languages() -> list[str]:
    return sorted(VOICES)


def _polly_mp3(text: str, lang_code: str) -> bytes:
    import boto3
    from botocore.exceptions import BotoCoreError, ClientError

    region = os.environ.get("AWS_REGION", "ap-south-1")
    polly = boto3.client("polly", region_name=region)
    try:
        resp = polly.synthesize_speech(
            Text=text, OutputFormat="mp3", VoiceId="Kajal", LanguageCode=lang_code, Engine="neural")
    except (ClientError, BotoCoreError):
        try:
            resp = polly.synthesize_speech(
                Text=text, OutputFormat="mp3", VoiceId="Aditi", LanguageCode=lang_code, Engine="standard")
        except (ClientError, BotoCoreError) as exc:
            raise SpeechError(502, "Amazon Polly could not create the audio.") from exc
    return resp["AudioStream"].read()


def _sarvam_mp3(text: str, lang_code: str) -> bytes:
    key = sarvam_stt._api_key()  # noqa: SLF001 - shared key lookup
    if not key:
        raise SpeechError(503, "Sarvam AI is not configured on the server.")
    try:
        from sarvamai import SarvamAI

        resp = SarvamAI(api_subscription_key=key).text_to_speech.convert(
            text=text, language_code=lang_code, model="bulbul:v3", speaker="ritu",
            pace=0.9, output_audio_codec="mp3")
        audios = getattr(resp, "audios", None) or []
        if not audios:
            raise SpeechError(502, "Sarvam AI returned no audio.")
        return b"".join(base64.b64decode(a) for a in audios)
    except SpeechError:
        raise
    except Exception as exc:  # SDK/network errors: never echo details (may include headers)
        # Log only the HTTP status and Sarvam's error message, never the request or key.
        status = getattr(exc, "status_code", None)
        body = getattr(exc, "body", None)
        message = body.get("error", body) if isinstance(body, dict) else body
        logger.warning("Sarvam TTS failed: %s status=%s %s", type(exc).__name__, status, str(message)[:300])
        raise SpeechError(502, "Sarvam AI could not create the audio.") from exc


def synthesize(text: str, language: str | None) -> dict[str, Any]:
    text = (text or "").strip()
    lang = (language or "").strip().lower()
    if not text:
        raise SpeechError(400, "text is required.")
    if lang not in VOICES:
        raise SpeechError(400, f"No server voice for language '{lang}'.")
    text = text[:MAX_CHARS]

    engine, code = VOICES[lang]
    cache_key = hashlib.sha256(f"{lang}|{text}".encode("utf-8")).hexdigest()
    audio = _cache.get(cache_key)
    if audio is None:
        audio = _polly_mp3(text, code) if engine == "polly" else _sarvam_mp3(text, code)
        _cache[cache_key] = audio
        if len(_cache) > _CACHE_SIZE:
            _cache.popitem(last=False)
    else:
        _cache.move_to_end(cache_key)
    return {"audioBase64": base64.b64encode(audio).decode("ascii"), "format": "mp3", "engine": engine}
