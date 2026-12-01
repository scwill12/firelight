"""The transcriber interface, and the local faster-whisper backend behind it.

faster-whisper is imported lazily so the tests, and the Groq backend, never load it.
"""

from __future__ import annotations

import logging
import threading
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol

logger = logging.getLogger(__name__)


class TranscriptionCancelledError(Exception):
    """The job was deleted while a track was being transcribed."""


@dataclass(frozen=True)
class TrackRequest:
    audio_path: Path
    duration_seconds: float
    language: str | None
    # Scratch space that survives a restart; a backend may cache partial work here.
    work_dir: Path


@dataclass(frozen=True)
class TrackTranscript:
    language: str
    # (word, seconds from the start of the track)
    words: list[tuple[str, float]]


class Transcriber(Protocol):
    model_name: str

    def transcribe(
        self,
        request: TrackRequest,
        *,
        on_progress: Callable[[float], None],
        should_stop: Callable[[], bool],
    ) -> TrackTranscript: ...


def resolve_device(requested: str) -> str:
    """Turn DEVICE=auto into cpu or cuda by asking CTranslate2 what it can see."""
    if requested != "auto":
        return requested
    import ctranslate2

    return "cuda" if ctranslate2.get_cuda_device_count() > 0 else "cpu"


def default_compute_type(device: str) -> str:
    return "float16" if device == "cuda" else "int8"


class WhisperTranscriber:
    def __init__(
        self,
        *,
        model_name: str,
        device: str,
        compute_type: str,
        beam_size: int,
        cpu_threads: int,
        download_root: Path,
    ) -> None:
        self.model_name = model_name
        self._device = device
        self._compute_type = compute_type
        self._beam_size = beam_size
        self._cpu_threads = cpu_threads
        self._download_root = download_root
        self._model: Any = None
        self._load_lock = threading.Lock()

    def transcribe(
        self,
        request: TrackRequest,
        *,
        on_progress: Callable[[float], None],
        should_stop: Callable[[], bool],
    ) -> TrackTranscript:
        segments, info = self._loaded_model().transcribe(
            str(request.audio_path),
            language=request.language,
            word_timestamps=True,
            vad_filter=True,
            # Feeding the previous text back in is what makes Whisper loop and drift
            # over hours of audio; each segment stands alone instead.
            condition_on_previous_text=False,
            beam_size=self._beam_size,
        )
        words: list[tuple[str, float]] = []
        for segment in segments:
            if should_stop():
                raise TranscriptionCancelledError(
                    f"transcription of {request.audio_path.name} cancelled"
                )
            words.extend((word.word, word.start) for word in segment.words or [])
            on_progress(segment.end)
        return TrackTranscript(language=info.language, words=words)

    def _loaded_model(self) -> Any:
        with self._load_lock:
            if self._model is None:
                from faster_whisper import WhisperModel

                logger.info(
                    "loading model %s on %s (%s)", self.model_name, self._device, self._compute_type
                )
                self._model = WhisperModel(
                    self.model_name,
                    device=self._device,
                    compute_type=self._compute_type,
                    cpu_threads=self._cpu_threads,
                    download_root=str(self._download_root),
                )
            return self._model
