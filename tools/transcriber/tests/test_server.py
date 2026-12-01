"""The HTTP contract, exercised over a real socket on localhost."""

from __future__ import annotations

import gzip
import json
import threading
import urllib.error
import urllib.request
from collections.abc import Iterator
from typing import Any

import pytest
from conftest import Harness

from transcriber.server import ServiceInfo, make_server

TOKEN = "correct-horse-battery"


@pytest.fixture
def base_url(harness: Harness) -> Iterator[str]:
    info = ServiceInfo(TOKEN, "fake-model", "cpu", "local", 1)
    server = make_server(host="127.0.0.1", port=0, queue=harness.queue, info=info)
    thread = threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True)
    thread.start()
    yield f"http://127.0.0.1:{server.server_address[1]}"
    server.shutdown()
    server.server_close()


def call(
    base_url: str,
    method: str,
    path: str,
    *,
    token: str | None = TOKEN,
    headers: dict[str, str] | None = None,
) -> tuple[int, dict[str, str], bytes]:
    request = urllib.request.Request(f"{base_url}{path}", method=method, headers=headers or {})
    if token is not None:
        request.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            return response.status, dict(response.headers.items()), response.read()
    except urllib.error.HTTPError as error:
        return error.code, dict(error.headers.items()), error.read()


def body(raw: bytes) -> Any:
    return json.loads(raw)


def test_health_needs_no_token_and_reports_the_service(base_url: str) -> None:
    status, _, raw = call(base_url, "GET", "/health", token=None)
    assert status == 200
    assert body(raw) == {
        "ok": True,
        "model": "fake-model",
        "device": "cpu",
        "backend": "local",
        "version": 1,
    }


@pytest.mark.parametrize(
    ("method", "path"),
    [
        ("GET", "/jobs/abc"),
        ("PUT", "/jobs/abc"),
        ("DELETE", "/jobs/abc"),
        ("GET", "/transcripts/abc"),
    ],
)
def test_every_other_endpoint_needs_the_token(base_url: str, method: str, path: str) -> None:
    assert call(base_url, method, path, token=None)[0] == 401
    assert call(base_url, method, path, token="wrong")[0] == 401


def test_a_token_in_the_wrong_scheme_is_refused(base_url: str) -> None:
    status, _, _ = call(base_url, "GET", "/jobs/abc", token=None, headers={"Authorization": TOKEN})
    assert status == 401


@pytest.mark.parametrize(
    "item_id", ["has.dot", "a" * 65, "sp%20ace", "semi;colon", "%2E%2E", "new%0Aline"]
)
def test_malformed_item_ids_are_rejected(base_url: str, item_id: str) -> None:
    assert call(base_url, "PUT", f"/jobs/{item_id}")[0] == 400


def test_an_empty_item_id_is_rejected(base_url: str) -> None:
    assert call(base_url, "GET", "/jobs/")[0] == 400


@pytest.mark.parametrize("item_id", ["a", "A" * 64, "li_0b5a-9c2e"])
def test_well_formed_item_ids_are_accepted(base_url: str, item_id: str) -> None:
    assert call(base_url, "PUT", f"/jobs/{item_id}")[0] == 202


def test_put_queues_and_returns_the_status(base_url: str) -> None:
    status, _, raw = call(base_url, "PUT", "/jobs/book-1")
    assert status == 202
    assert body(raw)["state"] == "queued"
    assert body(raw)["mode"] == "full"


def test_put_accepts_sampled_mode(base_url: str) -> None:
    assert body(call(base_url, "PUT", "/jobs/book-1?mode=sampled")[2])["mode"] == "sampled"


def test_put_rejects_an_unknown_mode(base_url: str) -> None:
    status, _, raw = call(base_url, "PUT", "/jobs/book-1?mode=quick")
    assert status == 400 and "quick" in body(raw)["error"]


def test_unknown_job_is_404_with_state_unknown(base_url: str) -> None:
    status, _, raw = call(base_url, "GET", "/jobs/nobody")
    assert (status, body(raw)) == (404, {"state": "unknown"})


def test_transcript_is_404_until_done_then_served(base_url: str, harness: Harness) -> None:
    harness.abs.add_book("book-1", [(10.0, [("hello", 1.0)])])
    call(base_url, "PUT", "/jobs/book-1")
    assert call(base_url, "GET", "/transcripts/book-1")[0] == 404
    harness.queue.run_next(timeout=1)
    status, headers, raw = call(base_url, "GET", "/transcripts/book-1")
    assert status == 200 and headers["Content-Type"] == "application/json"
    assert body(raw)["words"] == [["hello", 1000]]


def test_transcript_is_gzipped_when_the_client_asks(base_url: str, harness: Harness) -> None:
    harness.abs.add_book("book-1", [(10.0, [("hello", 1.0)])])
    call(base_url, "PUT", "/jobs/book-1")
    harness.queue.run_next(timeout=1)
    _, headers, raw = call(
        base_url, "GET", "/transcripts/book-1", headers={"Accept-Encoding": "gzip"}
    )
    assert headers["Content-Encoding"] == "gzip"
    assert json.loads(gzip.decompress(raw))["itemId"] == "book-1"


def test_delete_returns_204_and_forgets_the_job(base_url: str) -> None:
    call(base_url, "PUT", "/jobs/book-1")
    status, _, raw = call(base_url, "DELETE", "/jobs/book-1")
    assert (status, raw) == (204, b"")
    assert call(base_url, "GET", "/jobs/book-1")[0] == 404


def test_unknown_paths_are_404(base_url: str) -> None:
    assert call(base_url, "GET", "/jobs/a/b")[0] == 404
    assert call(base_url, "PUT", "/transcripts/a")[0] == 404
