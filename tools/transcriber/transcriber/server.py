"""The HTTP contract the phone is written against. Stdlib only."""

from __future__ import annotations

import gzip
import hmac
import json
import logging
import re
from dataclasses import dataclass
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any
from urllib.parse import parse_qs, urlsplit

from .jobs import JobQueue
from .work import MODES

logger = logging.getLogger(__name__)

ITEM_ID_PATTERN = re.compile(r"[A-Za-z0-9_-]{1,64}")
ROUTE_PATTERN = re.compile(r"/(jobs|transcripts)/([^/]*)")


@dataclass(frozen=True)
class ServiceInfo:
    api_token: str
    model: str
    device: str
    backend: str
    version: int


class TranscriberHandler(BaseHTTPRequestHandler):
    # Set on the per-server subclass that make_server builds.
    queue: JobQueue
    info: ServiceInfo
    protocol_version = "HTTP/1.1"

    def do_GET(self) -> None:
        path = urlsplit(self.path).path
        if path == "/health":
            self._send_json(HTTPStatus.OK, self._health())
            return
        route = self._authorised_route(path)
        if route is None:
            return
        collection, item_id = route
        if collection == "jobs":
            status = self.queue.status(item_id)
            if status is None:
                self._send_json(HTTPStatus.NOT_FOUND, {"state": "unknown"})
            else:
                self._send_json(HTTPStatus.OK, status)
            return
        self._send_transcript(item_id)

    def do_PUT(self) -> None:
        split = urlsplit(self.path)
        route = self._authorised_route(split.path, allowed=("jobs",))
        if route is None:
            return
        mode = parse_qs(split.query).get("mode", ["full"])[-1]
        if mode not in MODES:
            self._send_error(
                HTTPStatus.BAD_REQUEST, f"mode must be one of {', '.join(MODES)}, got {mode!r}"
            )
            return
        self._send_json(HTTPStatus.ACCEPTED, self.queue.enqueue(route[1], mode=mode))

    def do_DELETE(self) -> None:
        route = self._authorised_route(urlsplit(self.path).path, allowed=("jobs",))
        if route is None:
            return
        self.queue.delete(route[1])
        self.send_response(HTTPStatus.NO_CONTENT)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _health(self) -> dict[str, Any]:
        return {
            "ok": True,
            "model": self.info.model,
            "device": self.info.device,
            "backend": self.info.backend,
            "version": self.info.version,
        }

    def _authorised_route(
        self, path: str, *, allowed: tuple[str, ...] = ("jobs", "transcripts")
    ) -> tuple[str, str] | None:
        """Check the token, then the path and item id; on failure send the error, return None."""
        if not self._is_authorised():
            self._send_error(HTTPStatus.UNAUTHORIZED, "missing or wrong bearer token")
            return None
        match = ROUTE_PATTERN.fullmatch(path)
        if match is None or match.group(1) not in allowed:
            self._send_error(HTTPStatus.NOT_FOUND, "no such endpoint")
            return None
        item_id = match.group(2)
        if ITEM_ID_PATTERN.fullmatch(item_id) is None:
            self._send_error(
                HTTPStatus.BAD_REQUEST, "itemId must be 1-64 letters, digits, '_' or '-'"
            )
            return None
        return match.group(1), item_id

    def _is_authorised(self) -> bool:
        header = self.headers.get("Authorization", "")
        scheme, _, token = header.partition(" ")
        if scheme.lower() != "bearer":
            return False
        return hmac.compare_digest(token.strip().encode(), self.info.api_token.encode())

    def _send_transcript(self, item_id: str) -> None:
        path = self.queue.transcript_path(item_id)
        if path is None:
            self._send_error(HTTPStatus.NOT_FOUND, "no finished transcript for this item")
            return
        body = path.read_bytes()
        headers = {"Content-Type": "application/json"}
        # A long book is a few megabytes of JSON; URLSession asks for gzip and inflates it.
        if "gzip" in self.headers.get("Accept-Encoding", ""):
            body = gzip.compress(body)
            headers["Content-Encoding"] = "gzip"
        self._send_bytes(HTTPStatus.OK, body, headers)

    def _send_error(self, status: HTTPStatus, message: str) -> None:
        self._send_json(status, {"error": message})

    def _send_json(self, status: HTTPStatus, payload: dict[str, Any]) -> None:
        body = json.dumps(payload, separators=(",", ":")).encode()
        self._send_bytes(status, body, {"Content-Type": "application/json"})

    def _send_bytes(self, status: HTTPStatus, body: bytes, headers: dict[str, str]) -> None:
        self.send_response(status)
        for name, value in headers.items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: Any) -> None:
        # The default writes the request line, which holds only paths and item ids.
        logger.info("%s %s", self.address_string(), format % args)


def make_server(*, host: str, port: int, queue: JobQueue, info: ServiceInfo) -> ThreadingHTTPServer:
    handler = type("BoundTranscriberHandler", (TranscriberHandler,), {"queue": queue, "info": info})
    server = ThreadingHTTPServer((host, port), handler)
    server.daemon_threads = True
    return server
