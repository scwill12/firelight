"""Transcribes one item, in full or in sampled windows, resuming from finished pieces.

Each finished track (full) or window (sampled) is written to the job's work directory
before moving on, so a restart, a cancelled pause or a retry after failure redoes
only the piece that was in progress.
"""

from __future__ import annotations

import json
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from . import CONTRACT_VERSION
from .abs_client import ABSClient, Book
from .book_time import TimedWord, words_in_book_time
from .engine import TrackRequest, TrackTranscript, Transcriber
from .files import write_atomically
from .sampling import PlacedWindow, WindowSource, WindowSourceFactory, place_windows
from .window_plan import plan_windows

MODES = ("full", "sampled")
UNDETERMINED_LANGUAGE = "und"


@dataclass(frozen=True)
class WorkOrder:
    item_id: str
    mode: str
    model: str
    work_dir: Path


@dataclass(frozen=True)
class WorkHooks:
    should_stop: Callable[[], bool]
    on_duration: Callable[[int], None]
    on_progress: Callable[[float], None]


class ItemTranscriber:
    def __init__(
        self,
        *,
        abs_client: ABSClient,
        transcriber: Transcriber,
        window_sources: WindowSourceFactory,
        tmp_dir: Path,
        language: str | None,
    ) -> None:
        self._abs = abs_client
        self._transcriber = transcriber
        self._window_sources = window_sources
        self._tmp_dir = tmp_dir
        self._language = language

    def run(self, order: WorkOrder, hooks: WorkHooks) -> dict[str, Any]:
        """Return the finished transcript for the order's item."""
        book = self._abs.fetch_book(order.item_id)
        duration_ms = round(book.duration_seconds * 1000)
        hooks.on_duration(duration_ms)
        transcript: dict[str, Any] = {
            "version": CONTRACT_VERSION,
            "itemId": order.item_id,
            "model": order.model,
            "mode": order.mode,
            "durationMs": duration_ms,
        }
        if order.mode == "sampled":
            language, words, windows = self._sampled(order, hooks, book, duration_ms)
            transcript["windows"] = windows
        else:
            language, words = self._full(order, hooks, book)
        transcript["language"] = language or UNDETERMINED_LANGUAGE
        transcript["words"] = words
        return transcript

    def _full(
        self, order: WorkOrder, hooks: WorkHooks, book: Book
    ) -> tuple[str | None, list[TimedWord]]:
        language = self._language
        words: list[TimedWord] = []
        for position, track in enumerate(book.tracks):
            result = self._track(order, hooks, book, position, language)
            language = language or result.language or None
            words.extend(words_in_book_time(track.start_offset_seconds, result.words))
        return language, words

    def _track(
        self, order: WorkOrder, hooks: WorkHooks, book: Book, position: int, language: str | None
    ) -> TrackTranscript:
        cache = order.work_dir / f"track-{position}.json"
        cached = _cached(cache)
        if cached is not None:
            return cached
        track = book.tracks[position]
        total = book.duration_seconds

        def on_progress(seconds_into_track: float) -> None:
            done = track.start_offset_seconds + seconds_into_track
            hooks.on_progress(min(max(done / total, 0.0), 1.0) if total else 0.0)

        audio = self._tmp_dir / f"{order.item_id}-{position}.audio"
        try:
            self._abs.download(track, audio, should_stop=hooks.should_stop)
            request = TrackRequest(audio, track.duration_seconds, language, cache.with_suffix(""))
            result = self._transcriber.transcribe(
                request, on_progress=on_progress, should_stop=hooks.should_stop
            )
        finally:
            audio.unlink(missing_ok=True)
        _store(cache, result)
        return result

    def _sampled(
        self, order: WorkOrder, hooks: WorkHooks, book: Book, duration_ms: int
    ) -> tuple[str | None, list[TimedWord], list[list[int]]]:
        placed = place_windows(book.tracks, plan_windows(duration_ms, book.chapter_starts_ms))
        language = self._language
        words: list[TimedWord] = []
        sources: dict[int, WindowSource] = {}
        try:
            for window in placed:
                result = self._window(order, hooks, book, window, language, sources)
                language = language or result.language or None
                words.extend(words_in_book_time(window.start_ms / 1000, result.words))
                hooks.on_progress((window.number + 1) / len(placed))
        finally:
            for source in sources.values():
                source.close()
        if not placed:
            hooks.on_progress(1.0)
        return language, words, [[window.start_ms, window.length_ms] for window in placed]

    def _window(
        self,
        order: WorkOrder,
        hooks: WorkHooks,
        book: Book,
        window: PlacedWindow,
        language: str | None,
        sources: dict[int, WindowSource],
    ) -> TrackTranscript:
        cache = order.work_dir / f"window-{window.number}.json"
        cached = _cached(cache)
        if cached is not None:
            return cached
        position = window.track_position
        if position not in sources:
            # One track's source at a time: closing the last frees any downloaded copy.
            for source in sources.values():
                source.close()
            sources.clear()
            scratch = self._tmp_dir / f"{order.item_id}-{position}.audio"
            sources[position] = self._window_sources(
                book.tracks[position], scratch, hooks.should_stop
            )
        audio = self._tmp_dir / f"{order.item_id}-window-{window.number}.wav"
        try:
            sources[position].cut(window, audio)
            request = TrackRequest(audio, window.length_ms / 1000, language, cache.with_suffix(""))
            # Progress in sampled mode counts windows, so a window's own progress is ignored.
            result = self._transcriber.transcribe(
                request, on_progress=lambda _seconds: None, should_stop=hooks.should_stop
            )
        finally:
            audio.unlink(missing_ok=True)
        _store(cache, result)
        return result


def _cached(path: Path) -> TrackTranscript | None:
    if not path.exists():
        return None
    stored = json.loads(path.read_text(encoding="utf-8"))
    return TrackTranscript(stored["language"], [(word, start) for word, start in stored["words"]])


def _store(path: Path, result: TrackTranscript) -> None:
    write_atomically(path, json.dumps({"language": result.language, "words": result.words}))
