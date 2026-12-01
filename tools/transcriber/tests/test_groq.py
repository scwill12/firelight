"""The Groq backend against a fake Groq on localhost. Nothing here reaches the internet."""

from __future__ import annotations

import json
from collections.abc import Iterator
from pathlib import Path

import pytest
from fake_servers import FakeGroqServer, GroqReply, RecordedRequest

from transcriber.chunking import Chunk
from transcriber.engine import TrackRequest, TranscriptionCancelledError
from transcriber.groq_engine import GroqError, GroqTranscriber

API_KEY = "gsk_test_key_never_logged"


def fake_encode(source: Path, chunk: Chunk, destination: Path) -> None:
    """Stands in for ffmpeg: the 'audio' says which stretch of the track it holds.

    Like ffmpeg, it stops at the end of the source, whose length the fake track file holds.
    """
    track_seconds = json.loads(source.read_text())["duration"]
    length = min(chunk.audio_length, track_seconds - chunk.audio_start)
    destination.write_text(json.dumps({"start": chunk.audio_start, "length": length}))


def one_word_per_second(request: RecordedRequest) -> GroqReply:
    """Groq hears a word every second of the chunk, named after its second on the track."""
    stretch = json.loads(request.file_bytes)
    words = [
        {"word": f" w{int(stretch['start'] + offset)}", "start": offset + 0.5, "end": offset + 0.9}
        for offset in range(int(stretch["length"]))
    ]
    return 200, {}, {"language": "English", "text": "...", "words": words}


class Scripted:
    """Replies from a script first, then falls through to one word per second."""

    def __init__(self, script: list[GroqReply]) -> None:
        self.script = list(script)

    def __call__(self, request: RecordedRequest) -> GroqReply:
        return self.script.pop(0) if self.script else one_word_per_second(request)


@pytest.fixture
def groq() -> Iterator[FakeGroqServer]:
    server = FakeGroqServer(one_word_per_second)
    yield server
    server.close()


def make_backend(server: FakeGroqServer, sleeps: list[float]) -> GroqTranscriber:
    return GroqTranscriber(
        api_key=API_KEY,
        model_name="whisper-large-v3-turbo",
        endpoint=server.endpoint,
        encode=fake_encode,
        sleep=sleeps.append,
    )


def track_request(tmp_path: Path, duration: float, language: str | None = None) -> TrackRequest:
    audio = tmp_path / "track.audio"
    audio.write_text(json.dumps({"duration": duration}))
    return TrackRequest(audio, duration, language, tmp_path / "work")


def transcribe(backend: GroqTranscriber, request: TrackRequest) -> list[tuple[str, float]]:
    return backend.transcribe(request, on_progress=lambda _s: None, should_stop=lambda: False).words


def test_chunks_merge_with_every_second_once_and_in_order(
    groq: FakeGroqServer, tmp_path: Path
) -> None:
    words = transcribe(make_backend(groq, []), track_request(tmp_path, 1500.0))
    assert [word for word, _ in words] == [f" w{second}" for second in range(1500)]
    assert len(groq.requests) == 3


def test_word_times_are_track_seconds_across_chunks(groq: FakeGroqServer, tmp_path: Path) -> None:
    words = dict(transcribe(make_backend(groq, []), track_request(tmp_path, 1500.0)))
    assert (words[" w0"], words[" w599"], words[" w600"], words[" w1499"]) == (
        0.5,
        599.5,
        600.5,
        1499.5,
    )


def test_the_request_asks_for_word_timestamps_in_verbose_json(
    groq: FakeGroqServer, tmp_path: Path
) -> None:
    transcribe(make_backend(groq, []), track_request(tmp_path, 30.0))
    request = groq.requests[0]
    assert request.fields == {
        "model": "whisper-large-v3-turbo",
        "response_format": "verbose_json",
        "timestamp_granularities[]": "word",
        "temperature": "0",
    }
    assert request.headers["Authorization"] == f"Bearer {API_KEY}"


def test_the_language_detected_first_is_sent_with_later_chunks(
    groq: FakeGroqServer, tmp_path: Path
) -> None:
    result = make_backend(groq, []).transcribe(
        track_request(tmp_path, 1300.0), on_progress=lambda _s: None, should_stop=lambda: False
    )
    assert result.language == "en"
    assert "language" not in groq.requests[0].fields
    assert groq.requests[1].fields["language"] == "en"


def test_a_configured_language_is_sent_from_the_first_chunk(
    groq: FakeGroqServer, tmp_path: Path
) -> None:
    transcribe(make_backend(groq, []), track_request(tmp_path, 30.0, language="fr"))
    assert groq.requests[0].fields["language"] == "fr"


def test_a_429_waits_for_retry_after_then_retries(groq: FakeGroqServer, tmp_path: Path) -> None:
    groq.respond = Scripted([(429, {"Retry-After": "3"}, {"error": {"message": "slow down"}})])
    sleeps: list[float] = []
    words = transcribe(make_backend(groq, sleeps), track_request(tmp_path, 30.0))
    assert sum(sleeps) == 3.0
    assert len(groq.requests) == 2 and len(words) == 30


def test_a_429_without_retry_after_backs_off_exponentially(
    groq: FakeGroqServer, tmp_path: Path
) -> None:
    busy = (429, {}, {"error": {"message": "busy"}})
    groq.respond = Scripted([busy, busy, busy])
    sleeps: list[float] = []
    transcribe(make_backend(groq, sleeps), track_request(tmp_path, 30.0))
    assert sum(sleeps) == 2 + 4 + 8


def test_a_server_error_is_retried_too(groq: FakeGroqServer, tmp_path: Path) -> None:
    groq.respond = Scripted([(503, {}, {})])
    transcribe(make_backend(groq, []), track_request(tmp_path, 30.0))
    assert len(groq.requests) == 2


def test_a_retry_after_longer_than_fifteen_minutes_fails_and_keeps_finished_chunks(
    groq: FakeGroqServer, tmp_path: Path
) -> None:
    quota = (429, {"Retry-After": "3600"}, {"error": {"message": "daily limit"}})
    groq.respond = Scripted([one_word_per_second_reply(0, 602), quota])
    with pytest.raises(GroqError, match="3600"):
        transcribe(make_backend(groq, []), track_request(tmp_path, 1300.0))
    assert (tmp_path / "work" / "chunk-0.json").exists()


def one_word_per_second_reply(start: float, length: float) -> GroqReply:
    stretch = json.dumps({"start": start, "length": length}).encode()
    request = RecordedRequest("", {}, file_bytes=stretch)
    return one_word_per_second(request)


def test_a_resumed_track_does_not_resend_finished_chunks(
    groq: FakeGroqServer, tmp_path: Path
) -> None:
    quota = (429, {"Retry-After": "3600"}, {})
    groq.respond = Scripted([one_word_per_second_reply(0, 602), quota])
    with pytest.raises(GroqError):
        transcribe(make_backend(groq, []), track_request(tmp_path, 1300.0))
    groq.respond = one_word_per_second
    groq.requests.clear()
    words = transcribe(make_backend(groq, []), track_request(tmp_path, 1300.0))
    assert len(groq.requests) == 2  # chunk 0 came from the cache
    assert [word for word, _ in words] == [f" w{second}" for second in range(1300)]


def test_retries_give_up_after_the_budget(groq: FakeGroqServer, tmp_path: Path) -> None:
    groq.respond = lambda _request: (500, {}, {})
    with pytest.raises(GroqError, match="after 8 attempts"):
        transcribe(make_backend(groq, []), track_request(tmp_path, 30.0))


def test_a_rejected_request_fails_with_groqs_message_and_never_the_key(
    groq: FakeGroqServer, tmp_path: Path
) -> None:
    groq.respond = lambda _request: (401, {}, {"error": {"message": f"Invalid API Key {API_KEY}"}})
    with pytest.raises(GroqError, match="HTTP 401: Invalid API Key") as raised:
        transcribe(make_backend(groq, []), track_request(tmp_path, 30.0))
    assert API_KEY not in str(raised.value)


def test_silence_returns_no_words(groq: FakeGroqServer, tmp_path: Path) -> None:
    groq.respond = lambda _request: (200, {}, {"language": "english", "text": ""})
    assert transcribe(make_backend(groq, []), track_request(tmp_path, 30.0)) == []


def test_text_without_word_timestamps_is_an_error(groq: FakeGroqServer, tmp_path: Path) -> None:
    groq.respond = lambda _request: (200, {}, {"language": "english", "text": "hello"})
    with pytest.raises(GroqError, match="without word timestamps"):
        transcribe(make_backend(groq, []), track_request(tmp_path, 30.0))


def test_deleting_the_job_interrupts_a_rate_limit_wait(
    groq: FakeGroqServer, tmp_path: Path
) -> None:
    groq.respond = Scripted([(429, {"Retry-After": "600"}, {})])
    sleeps: list[float] = []
    with pytest.raises(TranscriptionCancelledError):
        make_backend(groq, sleeps).transcribe(
            track_request(tmp_path, 30.0),
            on_progress=lambda _s: None,
            should_stop=lambda: len(sleeps) >= 2,
        )
    assert len(sleeps) == 2


def test_encoded_chunks_are_deleted_after_upload(groq: FakeGroqServer, tmp_path: Path) -> None:
    transcribe(make_backend(groq, []), track_request(tmp_path, 1300.0))
    assert list((tmp_path / "work").glob("*.ogg")) == []


def test_progress_reports_track_seconds_after_each_chunk(
    groq: FakeGroqServer, tmp_path: Path
) -> None:
    seen: list[float] = []
    make_backend(groq, []).transcribe(
        track_request(tmp_path, 1300.0), on_progress=seen.append, should_stop=lambda: False
    )
    assert seen == [600.0, 1200.0, 1300.0]
