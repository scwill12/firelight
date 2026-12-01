"""The real ffmpeg commands. Skipped where ffmpeg is not installed; the Docker image has it."""

from __future__ import annotations

import shutil
import subprocess
import wave
from collections.abc import Iterator
from pathlib import Path

import pytest
from fake_servers import FakeABSServer

from transcriber.abs_client import HTTPABSClient, Track
from transcriber.chunking import WAV_OUTPUT, Chunk, ChunkEncodingError, cut_audio, encode_chunk
from transcriber.sampling import PlacedWindow, StreamingWindowSource

pytestmark = pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="ffmpeg is not installed")

TOKEN = "stream-token"
TRACK_SECONDS = 90


@pytest.fixture(scope="module")
def track_audio(tmp_path_factory: pytest.TempPathFactory) -> Path:
    """A 90 s AAC file in an MP4 container, the shape of a typical .m4b."""
    path = tmp_path_factory.mktemp("audio") / "track.m4a"
    subprocess.run(
        [
            "ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
            "-i", f"sine=frequency=440:duration={TRACK_SECONDS}", "-c:a", "aac", "-b:a", "64k",
            str(path),
        ],
        check=True,
    )  # fmt: skip
    return path


@pytest.fixture
def abs_server(track_audio: Path) -> Iterator[FakeABSServer]:
    server = FakeABSServer(token=TOKEN)
    server.files["/api/items/li1/file/1"] = track_audio.read_bytes()
    yield server
    server.close()


def wav_seconds(path: Path) -> float:
    with wave.open(str(path)) as audio:
        assert (audio.getframerate(), audio.getnchannels()) == (16000, 1)
        return audio.getnframes() / audio.getframerate()


def test_a_window_cut_from_a_local_file_is_mono_16k_and_the_right_length(
    track_audio: Path, tmp_path: Path
) -> None:
    destination = tmp_path / "window.wav"
    cut_audio(
        [str(track_audio)],
        start_seconds=30.0,
        length_seconds=20.0,
        destination=destination,
        output_args=WAV_OUTPUT,
        description="test window",
    )
    assert wav_seconds(destination) == pytest.approx(20.0, abs=0.05)


def test_a_window_streams_from_abs_with_the_token_in_a_header_and_range_requests(
    abs_server: FakeABSServer, tmp_path: Path
) -> None:
    client = HTTPABSClient(base_url=abs_server.url, token=TOKEN)
    track = Track(1, 0.0, TRACK_SECONDS, "/api/items/li1/file/1")
    source = StreamingWindowSource(
        abs_client=client, track=track, scratch=tmp_path / "full.audio", should_stop=lambda: False
    )
    destination = tmp_path / "window.wav"
    source.cut(PlacedWindow(0, 0, 60_000, 20_000, 60.0), destination)
    assert wav_seconds(destination) == pytest.approx(20.0, abs=0.05)
    assert not (tmp_path / "full.audio").exists()  # streamed, never downloaded
    assert all(
        request.headers.get("Authorization") == f"Bearer {TOKEN}" for request in abs_server.requests
    )
    assert any("Range" in request.headers for request in abs_server.requests)


def test_a_groq_chunk_is_small_ogg_opus(track_audio: Path, tmp_path: Path) -> None:
    destination = tmp_path / "chunk.ogg"
    encode_chunk(track_audio, Chunk(0, 0, 60, 0, 62), destination)
    assert destination.read_bytes()[:4] == b"OggS"
    # 62 s at 32 kbit/s is about 250 kB; ten minutes stays near 2.4 MB, far under 25 MB.
    assert destination.stat().st_size < 400_000


def test_a_failed_cut_names_what_it_was_cutting(tmp_path: Path) -> None:
    with pytest.raises(ChunkEncodingError, match="window 7"):
        cut_audio(
            [str(tmp_path / "missing.m4a")],
            start_seconds=0,
            length_seconds=1,
            destination=tmp_path / "out.wav",
            output_args=WAV_OUTPUT,
            description="window 7",
        )
