"""Reads a book's track list from Audiobookshelf and downloads its audio files.

Shapes checked against advplyr/audiobookshelf master: `GET /api/items/:id?expanded=1`
returns `LibraryItem.toOldJSONExpanded()`, whose `media.tracks` comes from
`Book.getTracklist` — each track is the audio file plus a cumulative `startOffset`
and `contentUrl = /api/items/{id}/file/{ino}`. Podcasts have no `tracks`.
"""

from __future__ import annotations

import json
import logging
import math
import urllib.error
import urllib.request
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol
from urllib.parse import quote

logger = logging.getLogger(__name__)

DOWNLOAD_CHUNK_BYTES = 1024 * 1024
REQUEST_TIMEOUT_SECONDS = 60


class ItemNotTranscribableError(Exception):
    """The item exists but is not a book with audio, so there is nothing to transcribe."""


class ABSRequestError(Exception):
    """Audiobookshelf could not be reached or refused the request."""


class DownloadCancelledError(Exception):
    """The job was deleted while its audio was downloading."""


@dataclass(frozen=True)
class Track:
    index: int
    start_offset_seconds: float
    duration_seconds: float
    content_path: str


@dataclass(frozen=True)
class Book:
    tracks: list[Track]
    chapter_starts_ms: list[int]

    @property
    def duration_seconds(self) -> float:
        return max(track.start_offset_seconds + track.duration_seconds for track in self.tracks)


class ABSClient(Protocol):
    def fetch_book(self, item_id: str) -> Book: ...

    def download(
        self, track: Track, destination: Path, *, should_stop: Callable[[], bool]
    ) -> None: ...

    def stream_input_args(self, track: Track) -> list[str]:
        """ffmpeg input arguments that read the track straight from the server."""
        ...


def parse_book(item_id: str, payload: dict[str, Any]) -> Book:
    """Turn an expanded library item into its tracks and chapter starts."""
    chapters = (payload.get("media") or {}).get("chapters") or []
    return Book(
        tracks=parse_tracks(item_id, payload),
        # Seconds to whole milliseconds rounded down, as the phone does.
        chapter_starts_ms=[
            math.floor(float(chapter["start"]) * 1000)
            for chapter in chapters
            if isinstance(chapter, dict) and chapter.get("start") is not None
        ],
    )


def parse_tracks(item_id: str, payload: dict[str, Any]) -> list[Track]:
    """Turn an expanded library item into its tracks in book order."""
    media_type = payload.get("mediaType")
    if media_type != "book":
        raise ItemNotTranscribableError(
            f"item {item_id} is a {media_type or 'unknown'} item; only books can be transcribed"
        )
    raw_tracks = (payload.get("media") or {}).get("tracks") or []
    if not raw_tracks:
        raise ItemNotTranscribableError(f"item {item_id} is a book with no audio tracks")
    tracks = [_parse_track(item_id, raw) for raw in raw_tracks]
    return sorted(tracks, key=lambda track: track.start_offset_seconds)


def _parse_track(item_id: str, raw: dict[str, Any]) -> Track:
    try:
        start_offset = float(raw["startOffset"])
        duration = float(raw["duration"])
    except (KeyError, TypeError, ValueError) as error:
        raise ABSRequestError(
            f"item {item_id} has a track without a usable startOffset/duration: {error}"
        ) from error
    return Track(
        index=int(raw.get("index") or 0),
        start_offset_seconds=start_offset,
        duration_seconds=duration,
        content_path=_content_path(item_id, raw),
    )


def _content_path(item_id: str, raw: dict[str, Any]) -> str:
    content_url = raw.get("contentUrl")
    if isinstance(content_url, str) and content_url.startswith("/"):
        return content_url
    ino = raw.get("ino")
    if ino:
        return f"/api/items/{quote(item_id)}/file/{quote(str(ino))}"
    raise ABSRequestError(
        f"item {item_id} has a track with neither a relative contentUrl nor an ino"
    )


class HTTPABSClient:
    """Talks to a real server. The token travels in a header, so URLs stay safe to log."""

    def __init__(self, *, base_url: str, token: str) -> None:
        # Keep the base path: ABS can be hosted under a sub-path.
        self._base_url = base_url.rstrip("/")
        self._token = token

    def fetch_book(self, item_id: str) -> Book:
        path = f"/api/items/{quote(item_id)}?expanded=1"
        with self._open(path, description=f"item {item_id}") as response:
            payload = json.load(response)
        return parse_book(item_id, payload)

    def stream_input_args(self, track: Track) -> list[str]:
        # The token goes in a header, never the URL, so ffmpeg's own error output
        # (which can quote the URL) cannot leak it.
        return [
            "-headers",
            f"Authorization: Bearer {self._token}\r\n",
            f"{self._base_url}{track.content_path}",
        ]

    def download(self, track: Track, destination: Path, *, should_stop: Callable[[], bool]) -> None:
        destination.parent.mkdir(parents=True, exist_ok=True)
        try:
            with (
                self._open(track.content_path, description=f"track {track.index}") as response,
                destination.open("wb") as file,
            ):
                while chunk := response.read(DOWNLOAD_CHUNK_BYTES):
                    if should_stop():
                        raise DownloadCancelledError(f"download of track {track.index} cancelled")
                    file.write(chunk)
        except BaseException:
            destination.unlink(missing_ok=True)
            raise

    def _open(self, path: str, *, description: str) -> Any:
        request = urllib.request.Request(
            f"{self._base_url}{path}",
            headers={"Authorization": f"Bearer {self._token}", "Accept": "*/*"},
        )
        try:
            return urllib.request.urlopen(request, timeout=REQUEST_TIMEOUT_SECONDS)
        except urllib.error.HTTPError as error:
            raise ABSRequestError(
                f"Audiobookshelf answered HTTP {error.code} for {description}"
                f" ({path.split('?')[0]})"
            ) from error
        except urllib.error.URLError as error:
            raise ABSRequestError(
                f"could not reach Audiobookshelf for {description}: {error.reason}"
            ) from error
