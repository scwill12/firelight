"""Turns a language as a hosted API reports it ("English") into the transcript's code ("en")."""

from __future__ import annotations

# OpenAI-style verbose_json reports Whisper's language *name*; the transcript contract and
# the API's own `language` parameter both want ISO 639-1. Whisper's common languages only:
# an unlisted name is not passed on, so each later chunk detects again on its own, and the
# transcript reports "und" unless LANGUAGE was set.
WHISPER_LANGUAGE_CODES = {
    "arabic": "ar",
    "chinese": "zh",
    "czech": "cs",
    "danish": "da",
    "dutch": "nl",
    "english": "en",
    "finnish": "fi",
    "french": "fr",
    "german": "de",
    "greek": "el",
    "hebrew": "he",
    "hindi": "hi",
    "hungarian": "hu",
    "indonesian": "id",
    "italian": "it",
    "japanese": "ja",
    "korean": "ko",
    "norwegian": "no",
    "polish": "pl",
    "portuguese": "pt",
    "romanian": "ro",
    "russian": "ru",
    "spanish": "es",
    "swedish": "sv",
    "turkish": "tr",
    "ukrainian": "uk",
    "vietnamese": "vi",
}


def language_code(reported: str | None) -> str | None:
    """Return the ISO 639-1 code for a reported language, or None if it is not recognisable."""
    if not reported:
        return None
    cleaned = reported.strip().lower()
    if len(cleaned) == 2 and cleaned.isalpha():
        return cleaned
    return WHISPER_LANGUAGE_CODES.get(cleaned)
