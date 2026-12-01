"""Places sampled windows on a book's tracks and cuts them out of the audio."""

from __future__ import annotations

import logging
import math
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

from .abs_client import ABSClient, Track
from .chunking import WAV_OUTPUT, ChunkEncodingError, cut_audio
from .window_plan import Window

logger = logging.getLogger(__name__)

# A window trimmed at a track's end to less than this is too short to match anything.
MINIMUM_WINDOW_MS = 3_000


@dataclass(frozen=True)
class PlacedWindow:
    number: int
    track_position: int
    start_ms: int
    length_ms: int
    start_in_track_seconds: float


def place_windows(tracks: list[Track], windows: list[Window]) -> list[PlacedWindow]:
    """Put each window in the track holding its start, trimmed to end with that track."""
    placed: list[PlacedWindow] = []
    for start_ms, length_ms in windows:
        position = _track_holding(tracks, start_ms / 1000)
        if position is None:
            continue
        track = tracks[position]
        start_in_track = start_ms / 1000 - track.start_offset_seconds
        room_ms = math.floor((track.duration_seconds - start_in_track) * 1000)
        trimmed_ms = min(length_ms, room_ms)
        if trimmed_ms < MINIMUM_WINDOW_MS:
            continue
        placed.append(PlacedWindow(len(placed), position, start_ms, trimmed_ms, start_in_track))
    return placed


def _track_holding(tracks: list[Track], book_seconds: float) -> int | None:
    for position, track in enumerate(tracks):
        end = track.start_offset_seconds + track.duration_seconds
        if track.start_offset_seconds <= book_seconds < end:
            return position
    return None


class WindowSource(Protocol):
    def cut(self, window: PlacedWindow, destination: Path) -> None: ...

    def close(self) -> None: ...


WindowSourceFactory = Callable[[Track, Path, Callable[[], bool]], WindowSource]
AudioCutter = Callable[..., None]


class StreamingWindowSource:
    """Cuts windows by letting ffmpeg read the track from ABS with Range requests.

    Only if that fails is the whole track downloaded once, cut locally, and deleted
    on close, so a 400 MB file is fetched in full only when streaming does not work.
    """

    def __init__(
        self,
        *,
        abs_client: ABSClient,
        track: Track,
        scratch: Path,
        should_stop: Callable[[], bool],
        cut: AudioCutter = cut_audio,
    ) -> None:
        self._abs = abs_client
        self._track = track
        self._scratch = scratch
        self._should_stop = should_stop
        self._cut = cut
        self._local: Path | None = None

    def cut(self, window: PlacedWindow, destination: Path) -> None:
        if self._local is None:
            try:
                self._cut_from(self._abs.stream_input_args(self._track), window, destination)
                return
            except ChunkEncodingError as error:
                logger.warning(
                    "streaming track %s failed (%s); downloading it instead",
                    self._track.index,
                    error,
                )
                self._abs.download(self._track, self._scratch, should_stop=self._should_stop)
                self._local = self._scratch
        self._cut_from([str(self._local)], window, destination)

    def close(self) -> None:
        self._scratch.unlink(missing_ok=True)

    def _cut_from(self, input_args: list[str], window: PlacedWindow, destination: Path) -> None:
        self._cut(
            input_args,
            start_seconds=window.start_in_track_seconds,
            length_seconds=window.length_ms / 1000,
            destination=destination,
            output_args=WAV_OUTPUT,
            description=f"window {window.number} (track {self._track.index})",
        )
