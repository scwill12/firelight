"""The Groq backend: hosted Whisper over Groq's OpenAI-compatible API.

Choosing it sends the book's audio to Groq. Each finished chunk is cached in the
track's work directory, so a rate-limit pause, a restart or a retried job resumes
where it stopped instead of paying for the same audio twice.
"""

from __future__ import annotations

import json
import logging
import time
import urllib.error
import urllib.request
import uuid
from collections.abc import Callable
from email.utils import parsedate_to_datetime
from pathlib import Path
from typing import Any

from .chunking import ENCODED_SUFFIX, Chunk, encode_chunk, owned_words, plan_chunks
from .engine import TrackRequest, TrackTranscript, TranscriptionCancelledError
from .files import write_atomically
from .languages import language_code

logger = logging.getLogger(__name__)

GROQ_TRANSCRIPTIONS_URL = "https://api.groq.com/openai/v1/audio/transcriptions"
REQUEST_TIMEOUT_SECONDS = 300
MAX_ATTEMPTS = 8
BACKOFF_BASE_SECONDS = 2.0
BACKOFF_CAP_SECONDS = 60.0
# A Retry-After longer than this is a quota, not a blip. Fail the job and keep the
# finished chunks; a later PUT picks up from there.
LONGEST_HONOURED_WAIT_SECONDS = 900.0
RETRYABLE_STATUSES = {429, 500, 502, 503, 504}

ChunkEncoder = Callable[[Path, Chunk, Path], None]


class GroqError(Exception):
    """Groq refused a request, or kept refusing it past the retry budget."""


class GroqTranscriber:
    def __init__(
        self,
        *,
        api_key: str,
        model_name: str,
        endpoint: str = GROQ_TRANSCRIPTIONS_URL,
        encode: ChunkEncoder = encode_chunk,
        sleep: Callable[[float], None] = time.sleep,
    ) -> None:
        self.model_name = model_name
        self._api_key = api_key
        self._endpoint = endpoint
        self._encode = encode
        self._sleep = sleep

    def transcribe(
        self,
        request: TrackRequest,
        *,
        on_progress: Callable[[float], None],
        should_stop: Callable[[], bool],
    ) -> TrackTranscript:
        request.work_dir.mkdir(parents=True, exist_ok=True)
        language = request.language
        words: list[tuple[str, float]] = []
        for chunk in plan_chunks(request.duration_seconds):
            if should_stop():
                raise TranscriptionCancelledError(
                    f"chunk {chunk.number} of {request.audio_path.name}"
                )
            detected, chunk_words = self._chunk_words(request, chunk, language, should_stop)
            language = language or language_code(detected)
            words.extend(chunk_words)
            on_progress(min(chunk.owned_end, request.duration_seconds))
        return TrackTranscript(language=language or "", words=words)

    def _chunk_words(
        self,
        request: TrackRequest,
        chunk: Chunk,
        language: str | None,
        should_stop: Callable[[], bool],
    ) -> tuple[str | None, list[tuple[str, float]]]:
        cache = request.work_dir / f"chunk-{chunk.number}.json"
        if cache.exists():
            cached = json.loads(cache.read_text())
            return cached["language"], [(word, start) for word, start in cached["words"]]
        audio = request.work_dir / f"chunk-{chunk.number}{ENCODED_SUFFIX}"
        try:
            self._encode(request.audio_path, chunk, audio)
            response = self._post_with_retries(audio, language=language, should_stop=should_stop)
        finally:
            audio.unlink(missing_ok=True)
        detected = response.get("language")
        kept = owned_words(chunk, response_words(response))
        write_atomically(cache, json.dumps({"language": detected, "words": kept}))
        return detected, kept

    def _post_with_retries(
        self, audio: Path, *, language: str | None, should_stop: Callable[[], bool]
    ) -> dict[str, Any]:
        for attempt in range(MAX_ATTEMPTS):
            try:
                return self._post(audio, language=language)
            except urllib.error.HTTPError as error:
                if error.code not in RETRYABLE_STATUSES:
                    raise GroqError(self._describe(error)) from error
                delay = retry_delay(error.headers.get("Retry-After"), attempt=attempt)
                if delay > LONGEST_HONOURED_WAIT_SECONDS:
                    raise GroqError(
                        f"Groq asked to wait {delay:.0f} s (HTTP {error.code}); finished chunks are"
                        " kept, so queue the item again later to resume"
                    ) from error
                logger.warning("Groq answered HTTP %s; retrying in %.1f s", error.code, delay)
            except urllib.error.URLError as error:
                delay = retry_delay(None, attempt=attempt)
                logger.warning("could not reach Groq (%s); retrying in %.1f s", error.reason, delay)
            self._wait(delay, should_stop=should_stop)
        raise GroqError(f"Groq still failing after {MAX_ATTEMPTS} attempts on {audio.name}")

    def _post(self, audio: Path, *, language: str | None) -> dict[str, Any]:
        fields = {
            "model": self.model_name,
            "response_format": "verbose_json",
            "timestamp_granularities[]": "word",
            "temperature": "0",
        }
        if language:
            fields["language"] = language
        body, content_type = multipart_body(fields, file_path=audio, file_type="audio/ogg")
        http_request = urllib.request.Request(
            self._endpoint,
            data=body,
            method="POST",
            headers={
                "Authorization": f"Bearer {self._api_key}",
                "Content-Type": content_type,
                "User-Agent": "firelight-transcriber/1",
            },
        )
        with urllib.request.urlopen(http_request, timeout=REQUEST_TIMEOUT_SECONDS) as response:
            return json.load(response)

    def _wait(self, seconds: float, *, should_stop: Callable[[], bool]) -> None:
        remaining = seconds
        while remaining > 0:
            if should_stop():
                raise TranscriptionCancelledError("cancelled while waiting for Groq")
            step = min(1.0, remaining)
            self._sleep(step)
            remaining -= step

    def _describe(self, error: urllib.error.HTTPError) -> str:
        try:
            message = json.loads(error.read() or b"{}").get("error", {}).get("message", "")
        except (ValueError, AttributeError):
            message = ""
        described = f"Groq answered HTTP {error.code}" + (f": {message}" if message else "")
        # Belt and braces: an error body must never be the way the key reaches a log.
        return described.replace(self._api_key, "[redacted]")


def response_words(response: dict[str, Any]) -> list[tuple[str, float]]:
    """Read (word, seconds into the chunk) pairs from a verbose_json response."""
    raw_words = response.get("words")
    if raw_words is None:
        if (response.get("text") or "").strip():
            raise GroqError("Groq returned text without word timestamps")
        return []
    return [(str(word["word"]), float(word["start"])) for word in raw_words]


def retry_delay(retry_after: str | None, *, attempt: int) -> float:
    """Seconds to wait: the server's Retry-After when it gives one, else capped exponential."""
    if retry_after:
        try:
            return max(0.0, float(retry_after))
        except ValueError:
            pass
        try:
            return max(0.0, parsedate_to_datetime(retry_after).timestamp() - time.time())
        except (TypeError, ValueError):
            logger.warning("ignoring unreadable Retry-After header %r", retry_after)
    return min(BACKOFF_BASE_SECONDS * 2**attempt, BACKOFF_CAP_SECONDS)


def multipart_body(fields: dict[str, str], *, file_path: Path, file_type: str) -> tuple[bytes, str]:
    """Encode form fields plus one file as multipart/form-data."""
    boundary = f"----transcriber-{uuid.uuid4().hex}"
    parts: list[bytes] = []
    for name, value in fields.items():
        parts.append(
            f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"'
            f"\r\n\r\n{value}\r\n".encode()
        )
    parts.append(
        (
            f'--{boundary}\r\nContent-Disposition: form-data; name="file";'
            f' filename="{file_path.name}"\r\nContent-Type: {file_type}\r\n\r\n'
        ).encode()
    )
    parts.append(file_path.read_bytes())
    parts.append(f"\r\n--{boundary}--\r\n".encode())
    return b"".join(parts), f"multipart/form-data; boundary={boundary}"
