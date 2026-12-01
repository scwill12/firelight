"""Reading items from Audiobookshelf, against payloads shaped like the server's own."""

from __future__ import annotations

from collections.abc import Iterator
from pathlib import Path

import pytest
from fake_servers import FakeABSServer

from transcriber.abs_client import (
    ABSRequestError,
    DownloadCancelledError,
    HTTPABSClient,
    ItemNotTranscribableError,
    parse_book,
)

TOKEN = "abs-token-value"


def book_payload(item_id: str) -> dict:
    """The fields of `toOldJSONExpanded()` this service reads, as ABS master sends them."""
    return {
        "id": item_id,
        "mediaType": "book",
        "media": {
            "chapters": [
                {"id": 0, "start": 0, "end": 1800.25, "title": "One"},
                {"id": 1, "start": 1800.2509, "end": 3600, "title": "Two"},
            ],
            "tracks": [
                {
                    "index": 2,
                    "startOffset": 1800.25,
                    "duration": 1799.75,
                    "title": "02.mp3",
                    "contentUrl": f"/api/items/{item_id}/file/222",
                    "ino": "222",
                },
                {
                    "index": 1,
                    "startOffset": 0,
                    "duration": 1800.25,
                    "title": "01.mp3",
                    "contentUrl": f"/api/items/{item_id}/file/111",
                    "ino": "111",
                },
            ],
        },
    }


@pytest.fixture
def abs_server() -> Iterator[FakeABSServer]:
    server = FakeABSServer(token=TOKEN, base_path="/audiobookshelf")
    yield server
    server.close()


def client_for(server: FakeABSServer) -> HTTPABSClient:
    return HTTPABSClient(base_url=f"{server.url}/audiobookshelf/", token=TOKEN)


def test_tracks_come_back_in_book_order() -> None:
    book = parse_book("li1", book_payload("li1"))
    assert [track.start_offset_seconds for track in book.tracks] == [0, 1800.25]
    assert book.duration_seconds == 3600.0


def test_chapter_starts_are_whole_milliseconds_rounded_down() -> None:
    assert parse_book("li1", book_payload("li1")).chapter_starts_ms == [0, 1_800_250]


def test_a_book_without_chapters_has_no_chapter_starts() -> None:
    payload = book_payload("li1")
    del payload["media"]["chapters"]
    assert parse_book("li1", payload).chapter_starts_ms == []


def test_a_track_without_content_url_falls_back_to_its_ino() -> None:
    payload = book_payload("li1")
    del payload["media"]["tracks"][0]["contentUrl"]
    assert parse_book("li1", payload).tracks[1].content_path == "/api/items/li1/file/222"


def test_a_track_with_neither_content_url_nor_ino_is_an_error() -> None:
    payload = book_payload("li1")
    del payload["media"]["tracks"][0]["contentUrl"]
    del payload["media"]["tracks"][0]["ino"]
    with pytest.raises(ABSRequestError, match="li1"):
        parse_book("li1", payload)


def test_a_track_without_a_start_offset_is_an_error_naming_the_item() -> None:
    payload = book_payload("li1")
    del payload["media"]["tracks"][0]["startOffset"]
    with pytest.raises(ABSRequestError, match="li1"):
        parse_book("li1", payload)


def test_a_podcast_is_not_transcribable() -> None:
    with pytest.raises(ItemNotTranscribableError, match="podcast"):
        parse_book("pod1", {"mediaType": "podcast", "media": {"episodes": []}})


def test_a_book_with_no_audio_is_not_transcribable() -> None:
    with pytest.raises(ItemNotTranscribableError, match="no audio"):
        parse_book("ebook1", {"mediaType": "book", "media": {"tracks": []}})


def test_fetch_keeps_the_sub_path_and_sends_the_token_in_a_header(
    abs_server: FakeABSServer,
) -> None:
    abs_server.items["li1"] = book_payload("li1")
    book = client_for(abs_server).fetch_book("li1")
    assert len(book.tracks) == 2
    request = abs_server.requests[-1]
    assert request.path == "/audiobookshelf/api/items/li1?expanded=1"
    assert TOKEN not in request.path


def test_download_writes_the_file(abs_server: FakeABSServer, tmp_path: Path) -> None:
    abs_server.items["li1"] = book_payload("li1")
    abs_server.files["/api/items/li1/file/111"] = b"audio-bytes" * 1000
    client = client_for(abs_server)
    track = client.fetch_book("li1").tracks[0]
    destination = tmp_path / "track.audio"
    client.download(track, destination, should_stop=lambda: False)
    assert destination.read_bytes() == b"audio-bytes" * 1000


def test_a_cancelled_download_leaves_no_file(abs_server: FakeABSServer, tmp_path: Path) -> None:
    abs_server.items["li1"] = book_payload("li1")
    abs_server.files["/api/items/li1/file/111"] = b"x" * 10
    client = client_for(abs_server)
    track = client.fetch_book("li1").tracks[0]
    destination = tmp_path / "track.audio"
    with pytest.raises(DownloadCancelledError):
        client.download(track, destination, should_stop=lambda: True)
    assert not destination.exists()


def test_a_missing_item_names_the_status_without_the_token(abs_server: FakeABSServer) -> None:
    with pytest.raises(ABSRequestError, match="HTTP 404 for item nope") as raised:
        client_for(abs_server).fetch_book("nope")
    assert TOKEN not in str(raised.value)


def test_a_wrong_token_is_reported_as_401(abs_server: FakeABSServer) -> None:
    client = HTTPABSClient(base_url=f"{abs_server.url}/audiobookshelf", token="wrong")
    with pytest.raises(ABSRequestError, match="HTTP 401"):
        client.fetch_book("li1")


def test_an_unreachable_server_is_reported_by_name() -> None:
    client = HTTPABSClient(base_url="http://127.0.0.1:9", token=TOKEN)
    with pytest.raises(ABSRequestError, match="could not reach Audiobookshelf"):
        client.fetch_book("li1")


def test_stream_arguments_put_the_token_in_a_header_not_the_url(
    abs_server: FakeABSServer,
) -> None:
    abs_server.items["li1"] = book_payload("li1")
    client = client_for(abs_server)
    args = client.stream_input_args(client.fetch_book("li1").tracks[0])
    assert args[:2] == ["-headers", f"Authorization: Bearer {TOKEN}\r\n"]
    assert args[2].endswith("/audiobookshelf/api/items/li1/file/111")
    assert TOKEN not in args[2]
