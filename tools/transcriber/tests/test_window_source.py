"""Cutting windows: stream from ABS first, download the track once only if that fails."""

from __future__ import annotations

import subprocess
from pathlib import Path
from typing import Any

import pytest
from conftest import FakeABS

from transcriber.chunking import WAV_OUTPUT, ChunkEncodingError, cut_audio
from transcriber.sampling import PlacedWindow, StreamingWindowSource


class RecordingCutter:
    def __init__(self, *, stream_works: bool) -> None:
        self.stream_works = stream_works
        self.inputs: list[list[str]] = []

    def __call__(self, input_args: list[str], **options: Any) -> None:
        self.inputs.append(input_args)
        if input_args[0] == "-headers" and not self.stream_works:
            raise ChunkEncodingError("server refused range requests")
        options["destination"].write_bytes(b"wav")


def make_source(tmp_path: Path, cutter: RecordingCutter) -> tuple[StreamingWindowSource, FakeABS]:
    abs_client = FakeABS()
    abs_client.add_book("li1", [(300.0, [("w", 0.0)])])
    track = abs_client.books["li1"][0].tracks[0]
    source = StreamingWindowSource(
        abs_client=abs_client,
        track=track,
        scratch=tmp_path / "track.audio",
        should_stop=lambda: False,
        cut=cutter,
    )
    return source, abs_client


def window(number: int) -> PlacedWindow:
    return PlacedWindow(number, 0, number * 150_000, 20_000, number * 150.0)


def test_windows_stream_without_downloading_the_track(tmp_path: Path) -> None:
    cutter = RecordingCutter(stream_works=True)
    source, abs_client = make_source(tmp_path, cutter)
    source.cut(window(0), tmp_path / "w0.wav")
    source.cut(window(1), tmp_path / "w1.wav")
    assert abs_client.downloads == []
    assert all(args[0] == "-headers" for args in cutter.inputs)


def test_a_failed_stream_downloads_the_track_once_for_all_its_windows(tmp_path: Path) -> None:
    cutter = RecordingCutter(stream_works=False)
    source, abs_client = make_source(tmp_path, cutter)
    source.cut(window(0), tmp_path / "w0.wav")
    source.cut(window(1), tmp_path / "w1.wav")
    assert abs_client.downloads == [("li1", 0)]
    assert cutter.inputs[1:] == [[str(tmp_path / "track.audio")]] * 2


def test_closing_deletes_the_downloaded_track(tmp_path: Path) -> None:
    source, _ = make_source(tmp_path, RecordingCutter(stream_works=False))
    source.cut(window(0), tmp_path / "w0.wav")
    assert (tmp_path / "track.audio").exists()
    source.close()
    assert not (tmp_path / "track.audio").exists()


def test_input_options_reach_ffmpeg_before_the_input_they_apply_to(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """ffmpeg applies an option to the next -i; after it, -headers is read as a filename."""
    commands: list[list[str]] = []

    def capture(command: list[str], **_options: Any) -> subprocess.CompletedProcess[str]:
        commands.append(command)
        Path(command[-1]).write_bytes(b"wav")
        return subprocess.CompletedProcess(command, 0, "", "")

    monkeypatch.setattr(subprocess, "run", capture)
    cut_audio(
        ["-headers", "Authorization: Bearer t\r\n", "http://abs/api/items/a/file/1"],
        start_seconds=5,
        length_seconds=20,
        destination=tmp_path / "w.wav",
        output_args=WAV_OUTPUT,
        description="window 0",
    )
    command = commands[0]
    input_at = command.index("-i")
    assert command.index("-headers") < input_at
    assert command[input_at + 1] == "http://abs/api/items/a/file/1"
    assert command.index("-ss") < input_at
