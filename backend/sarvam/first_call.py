"""First Sarvam AI call: transcribe one short voice answer (speech to text).

Usage:  .venv\\Scripts\\python backend\\sarvam\\first_call.py <audio file> [language code, e.g. hi-IN | ta-IN | unknown]
The API key is read from SARVAM_API_KEY (environment, or the project's .env file). It is never printed.
"""

import os
import sys
from pathlib import Path

from sarvamai import SarvamAI


def load_env_file() -> None:
    """Read KEY=VALUE lines from artisan-vbm/.env into os.environ (no extra dependency)."""
    env_path = Path(__file__).resolve().parents[2] / ".env"
    if env_path.exists():
        for line in env_path.read_text(encoding="utf-8").splitlines():
            key, sep, value = line.partition("=")
            if sep and key.strip() and not key.startswith("#"):
                os.environ.setdefault(key.strip(), value.strip())


def main() -> None:
    sys.stdout.reconfigure(encoding="utf-8")
    load_env_file()
    if not os.environ.get("SARVAM_API_KEY"):
        sys.exit("SARVAM_API_KEY is not set (add it to artisan-vbm/.env).")
    audio_path = sys.argv[1]
    language = sys.argv[2] if len(sys.argv) > 2 else "unknown"  # "unknown" = auto-detect

    client = SarvamAI(api_subscription_key=os.environ["SARVAM_API_KEY"])
    with open(audio_path, "rb") as audio:
        response = client.speech_to_text.transcribe(
            file=audio,
            model="saaras:v4",
            mode="transcribe",
            language_code=language,
        )
    print("language  :", response.language_code)
    print("transcript:", response.transcript)


if __name__ == "__main__":
    main()
