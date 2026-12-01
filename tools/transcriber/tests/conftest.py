"""Fakes shared by the tests. Nothing here needs a model or the network."""

from __future__ import annotations

import json
import sys
import threading
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from transcriber.abs_client import Book, ItemNotTranscribableError, Track  # noqa: E402
from transcriber.engine import (  # noqa: E402
    TrackRequest,
    TrackTranscript,
    TranscriptionCancelledError,
)
from transcriber.jobs import JobQueue  # noqa: E402
from transcriber.sampling import PlacedWindow  # noqa: E402
from transcriber.work import ItemTranscriber  # noqa: E402

TrackWords = list[tuple[str, float]]


def make_track(position: int, start: float, duration: float, item_id: str = "x") -> Track:
    return Track(position + 1, start, duration, f"/api/items/{item_id}/file/{position + 1}")


class FakeABS:
    """An in-memory server. Each downloaded 'audio file' is JSON naming the words in it."""

    def __init__(self) -> None:
        self.books: dict[str, tuple[Book, list[TrackWords]]] = {}
        self.not_books: set[str] = set()
        self.downloads: list[tuple[str, int]] = []

    def add_book(
        self,
        item_id: str,
        tracks: list[tuple[float, TrackWords]],
        chapters_ms: list[int] | None = None,
    ) -> None:
        built, start = [], 0.0
        for position, (duration, _words) in enumerate(tracks):
            built.append(make_track(position, start, duration, item_id))
            start += duration
        book = Book(built, chapters_ms or [])
        self.books[item_id] = (book, [words for _duration, words in tracks])

    def fetch_book(self, item_id: str) -> Book:
        if item_id in self.not_books:
            raise ItemNotTranscribableError(f"item {item_id} is a podcast item")
        return self.books[item_id][0]

    def download(self, track: Track, destination: Path, *, should_stop: Callable[[], bool]) -> None:
        for item_id, (book, words) in self.books.items():
            if track in book.tracks:
                position = book.tracks.index(track)
                self.downloads.append((item_id, position))
                destination.write_text(json.dumps({"words": words[position]}))
                return
        raise AssertionError(f"unknown track {track}")

    def stream_input_args(self, track: Track) -> list[str]:
        return ["-headers", "Authorization: Bearer fake\r\n", track.content_path]


class FakeTranscriber:
    """Returns the words written into the fake audio file; records what it was asked."""

    model_name = "fake-model"

    def __init__(self) -> None:
        self.calls: list[TrackRequest] = []
        self.gate: threading.Event | None = None
        self.started = threading.Event()
        self.active = 0
        self.most_active = 0
        self._lock = threading.Lock()

    def transcribe(
        self,
        request: TrackRequest,
        *,
        on_progress: Callable[[float], None],
        should_stop: Callable[[], bool],
    ) -> TrackTranscript:
        with self._lock:
            self.calls.append(request)
            self.active += 1
            self.most_active = max(self.most_active, self.active)
        try:
            self.started.set()
            if self.gate is not None:
                while not self.gate.wait(0.01):
                    if should_stop():
                        raise TranscriptionCancelledError("stopped by test")
            words = json.loads(request.audio_path.read_text())["words"]
            on_progress(request.duration_seconds)
            return TrackTranscript("en", [(word, start) for word, start in words])
        finally:
            with self._lock:
                self.active -= 1


class FakeWindowSource:
    """Writes one word per window, named after the window's book-time start."""

    def __init__(self, log: list[int]) -> None:
        self._log = log

    def cut(self, window: PlacedWindow, destination: Path) -> None:
        self._log.append(window.start_ms)
        destination.write_text(json.dumps({"words": [[f"at{window.start_ms}", 1.25]]}))

    def close(self) -> None:
        return None


class Harness:
    def __init__(self, data_dir: Path) -> None:
        self.data_dir = data_dir
        self.abs = FakeABS()
        self.transcriber = FakeTranscriber()
        self.cut_windows: list[int] = []
        self.queue = self.new_queue()

    def new_queue(self) -> JobQueue:
        item_transcriber = ItemTranscriber(
            abs_client=self.abs,
            transcriber=self.transcriber,
            window_sources=lambda _track, _scratch, _stop: FakeWindowSource(self.cut_windows),
            tmp_dir=self.data_dir / "tmp",
            language=None,
        )
        return JobQueue(
            data_dir=self.data_dir, item_transcriber=item_transcriber, model="fake-model"
        )

    def transcript(self, item_id: str) -> dict:
        path = self.queue.transcript_path(item_id)
        assert path is not None, f"no transcript for {item_id}"
        return json.loads(path.read_text())


@pytest.fixture
def harness(tmp_path: Path) -> Iterator[Harness]:
    built = Harness(tmp_path / "data")
    yield built
    built.queue.stop()
    if built.transcriber.gate is not None:
        built.transcriber.gate.set()
