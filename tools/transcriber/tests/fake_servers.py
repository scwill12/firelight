"""Small HTTP servers on localhost standing in for Audiobookshelf and Groq."""

from __future__ import annotations

import json
import re
import threading
from collections.abc import Callable
from dataclasses import dataclass, field
from email.parser import BytesParser
from email.policy import HTTP
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

RANGE_PATTERN = re.compile(r"bytes=(\d*)-(\d*)")


@dataclass
class RecordedRequest:
    path: str
    headers: dict[str, str]
    fields: dict[str, str] = field(default_factory=dict)
    file_bytes: bytes = b""


class _RunningServer:
    def __init__(self, handler: type[BaseHTTPRequestHandler]) -> None:
        self._server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self._server.daemon_threads = True
        self._thread = threading.Thread(
            target=self._server.serve_forever, args=(0.01,), daemon=True
        )
        self._thread.start()

    @property
    def url(self) -> str:
        host, port = self._server.server_address[:2]
        return f"http://{host}:{port}"

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()


class FakeABSServer(_RunningServer):
    """Serves `GET /api/items/:id?expanded=1` and `GET /api/items/:id/file/:ino`, with Range."""

    def __init__(self, *, token: str, base_path: str = "") -> None:
        self.token = token
        self.base_path = base_path
        self.items: dict[str, dict[str, Any]] = {}
        self.files: dict[str, bytes] = {}
        self.requests: list[RecordedRequest] = []
        super().__init__(self._handler())

    def _handler(self) -> type[BaseHTTPRequestHandler]:
        fake = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self) -> None:
                fake.requests.append(RecordedRequest(self.path, dict(self.headers.items())))
                if self.headers.get("Authorization") != f"Bearer {fake.token}":
                    self.send_error(401)
                    return
                path = self.path.split("?")[0].removeprefix(fake.base_path)
                if path in fake.files:
                    self._send_file(fake.files[path])
                    return
                item_id = path.removeprefix("/api/items/")
                if item_id in fake.items and "expanded=1" in self.path:
                    self._send(200, json.dumps(fake.items[item_id]).encode(), {})
                    return
                self.send_error(404)

            def _send_file(self, body: bytes) -> None:
                match = RANGE_PATTERN.fullmatch(self.headers.get("Range", ""))
                if match is None:
                    self._send(200, body, {"Accept-Ranges": "bytes"})
                    return
                first = int(match.group(1) or 0)
                last = int(match.group(2)) if match.group(2) else len(body) - 1
                content_range = f"bytes {first}-{last}/{len(body)}"
                self._send(206, body[first : last + 1], {"Content-Range": content_range})

            def _send(self, status: int, body: bytes, headers: dict[str, str]) -> None:
                self.send_response(status)
                for name, value in headers.items():
                    self.send_header(name, value)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, format: str, *args: Any) -> None:
                return None

        return Handler


GroqReply = tuple[int, dict[str, str], dict[str, Any]]


class FakeGroqServer(_RunningServer):
    """Answers transcription POSTs with whatever `respond` decides from the request."""

    def __init__(self, respond: Callable[[RecordedRequest], GroqReply]) -> None:
        self.respond = respond
        self.requests: list[RecordedRequest] = []
        super().__init__(self._handler())

    @property
    def endpoint(self) -> str:
        return f"{self.url}/openai/v1/audio/transcriptions"

    def _handler(self) -> type[BaseHTTPRequestHandler]:
        fake = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self) -> None:
                body = self.rfile.read(int(self.headers["Content-Length"]))
                recorded = _parse_multipart(self.path, dict(self.headers.items()), body)
                fake.requests.append(recorded)
                status, headers, payload = fake.respond(recorded)
                encoded = json.dumps(payload).encode()
                self.send_response(status)
                for name, value in headers.items():
                    self.send_header(name, value)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(encoded)))
                self.end_headers()
                self.wfile.write(encoded)

            def log_message(self, format: str, *args: Any) -> None:
                return None

        return Handler


def _parse_multipart(path: str, headers: dict[str, str], body: bytes) -> RecordedRequest:
    preamble = f"Content-Type: {headers['Content-Type']}\r\n\r\n".encode()
    message = BytesParser(policy=HTTP).parsebytes(preamble + body)
    recorded = RecordedRequest(path, headers)
    for part in message.iter_parts():
        name = part.get_param("name", header="content-disposition")
        payload = part.get_payload(decode=True) or b""
        if name == "file":
            recorded.file_bytes = payload
        else:
            recorded.fields[str(name)] = payload.decode()
    return recorded
