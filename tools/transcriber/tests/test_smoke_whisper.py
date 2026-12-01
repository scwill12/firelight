"""End to end with a real Whisper model: spoken audio, a fake ABS, the real client and queue.

Opt in with TRANSCRIBER_SMOKE=1. On macOS the audio is spoken by `say` and converted
with `afconvert` into TRANSCRIBER_SMOKE_AUDIO_DIR (default: a temp folder); elsewhere,
point that variable at files made earlier on a Mac. Downloads `tiny.en` on first run.
Sampled mode also needs ffmpeg, so it runs only where ffmpeg is installed.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import time
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest
from fake_servers import FakeABSServer

from transcriber.abs_client import HTTPABSClient, Track
from transcriber.engine import WhisperTranscriber
from transcriber.jobs import JobQueue
from transcriber.sampling import StreamingWindowSource, WindowSource
from transcriber.work import ItemTranscriber

pytestmark = pytest.mark.skipif(
    os.environ.get("TRANSCRIBER_SMOKE") != "1", reason="set TRANSCRIBER_SMOKE=1 to run"
)

TOKEN = "smoke-token"
# Public-domain openings (Austen, 1813; Melville, 1851), long enough that the sampled
# plan puts a window inside the second track.
SPOKEN = {
    "track1": (
        "It is a truth universally acknowledged, that a single man in possession of a good"
        " fortune, must be in want of a wife. However little known the feelings or views of"
        " such a man may be on his first entering a neighbourhood, this truth is so well fixed"
        " in the minds of the surrounding families, that he is considered the rightful property"
        " of some one or other of their daughters. My dear Mr. Bennet, said his lady to him"
        " one day, have you heard that Netherfield Park is let at last? Mr. Bennet replied that"
        " he had not."
    ),
    "track2": (
        "Call me Ishmael. Some years ago, never mind how long precisely, having little or no"
        " money in my purse, and nothing particular to interest me on shore, I thought I would"
        " sail about a little and see the watery part of the world. It is a way I have of"
        " driving off the spleen, and regulating the circulation. Whenever I find myself growing"
        " grim about the mouth, whenever it is a damp, drizzly November in my soul, then I account"
        " it high time to get to sea as soon as I can."
    ),
}


def spoken_audio() -> dict[str, Path]:
    folder = Path(os.environ.get("TRANSCRIBER_SMOKE_AUDIO_DIR", "/tmp/transcriber-smoke-audio"))
    folder.mkdir(parents=True, exist_ok=True)
    paths = {name: folder / f"{name}.m4a" for name in SPOKEN}
    for name, text in SPOKEN.items():
        if paths[name].exists():
            continue
        if shutil.which("say") is None:
            pytest.skip(f"{paths[name]} is missing and `say` is not available to make it")
        aiff = folder / f"{name}.aiff"
        subprocess.run(["say", "-o", str(aiff), text], check=True)
        subprocess.run(
            ["afconvert", "-f", "m4af", "-d", "aac", str(aiff), str(paths[name])], check=True
        )
        aiff.unlink()
    return paths


def audio_seconds(path: Path) -> float:
    from faster_whisper.audio import decode_audio

    return len(decode_audio(str(path))) / 16000


@pytest.fixture(scope="module")
def book() -> Iterator[tuple[FakeABSServer, list[float]]]:
    paths = spoken_audio()
    durations = [audio_seconds(paths["track1"]), audio_seconds(paths["track2"])]
    server = FakeABSServer(token=TOKEN)
    for item_id in ("smoke-full", "smoke-timed", "smoke-sampled"):
        tracks, offset = [], 0.0
        for number, (name, duration) in enumerate(zip(SPOKEN, durations, strict=True), start=1):
            content_url = f"/api/items/{item_id}/file/{number}"
            server.files[content_url] = paths[name].read_bytes()
            tracks.append({"index": number, "startOffset": offset, "duration": duration,
                           "contentUrl": content_url, "ino": str(number)})  # fmt: skip
            offset += duration
        chapters = [{"id": 0, "start": 0, "end": durations[0]},
                    {"id": 1, "start": durations[0], "end": offset}]  # fmt: skip
        server.items[item_id] = {
            "mediaType": "book",
            "media": {"tracks": tracks, "chapters": chapters},
        }
    yield server, durations
    server.close()


@pytest.fixture(scope="module")
def queue(
    book: tuple[FakeABSServer, list[float]], tmp_path_factory: pytest.TempPathFactory
) -> Iterator[JobQueue]:
    server, _ = book
    client = HTTPABSClient(base_url=server.url, token=TOKEN)
    models = Path(os.environ.get("TRANSCRIBER_SMOKE_MODELS", "/tmp/transcriber-smoke-models"))
    transcriber = WhisperTranscriber(
        model_name="tiny.en", device="cpu", compute_type="int8", beam_size=1, cpu_threads=4,
        download_root=models,
    )  # fmt: skip
    data_dir = tmp_path_factory.mktemp("data")

    def window_sources(
        track: Track, scratch: Path, should_stop: Callable[[], bool]
    ) -> WindowSource:
        return StreamingWindowSource(
            abs_client=client, track=track, scratch=scratch, should_stop=should_stop
        )

    item_transcriber = ItemTranscriber(
        abs_client=client, transcriber=transcriber, window_sources=window_sources,
        tmp_dir=data_dir / "tmp", language=None,
    )  # fmt: skip
    built = JobQueue(data_dir=data_dir, item_transcriber=item_transcriber, model="tiny.en")
    yield built
    built.stop()


def run(queue: JobQueue, item_id: str, mode: str) -> dict:
    queue.enqueue(item_id, mode=mode)
    assert queue.run_next(timeout=1)
    status = queue.status(item_id)
    assert status is not None and status["state"] == "done", status
    path = queue.transcript_path(item_id)
    assert path is not None
    return json.loads(path.read_text())


def plain(word: str) -> str:
    return "".join(character for character in word.lower() if character.isalpha())


def first_at(words: list[list], wanted: str) -> int:
    return next(ms for word, ms in words if plain(word) == wanted)


def test_full_mode_puts_each_tracks_words_at_book_time(
    queue: JobQueue, book: tuple[FakeABSServer, list[float]]
) -> None:
    _, durations = book
    transcript = run(queue, "smoke-full", "full")
    words = transcript["words"]
    offset_ms = durations[0] * 1000
    assert transcript["language"] == "en"
    assert first_at(words, "truth") < 3_000
    assert first_at(words, "daughters") < offset_ms
    assert offset_ms - 500 <= first_at(words, "call") <= offset_ms + 2_500
    assert offset_ms < first_at(words, "money") < offset_ms + durations[1] * 1000
    assert [ms for _, ms in words] == sorted(ms for _, ms in words)


def test_real_time_factor_on_this_machine(
    queue: JobQueue, book: tuple[FakeABSServer, list[float]]
) -> None:
    """Runs after the model is loaded, so this times transcription, not the download."""
    _, durations = book
    started = time.perf_counter()
    run(queue, "smoke-timed", "full")
    elapsed = time.perf_counter() - started
    audio = sum(durations)
    print(
        f"\nRTF tiny.en int8 cpu_threads=4: {elapsed:.2f} s for {audio:.1f} s of audio"
        f" = {elapsed / audio:.3f} ({audio / elapsed:.1f}x real time)"
    )
    assert elapsed < audio


@pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="sampled mode needs ffmpeg")
def test_sampled_mode_transcribes_windows_at_book_time(
    queue: JobQueue, book: tuple[FakeABSServer, list[float]]
) -> None:
    server, durations = book
    transcript = run(queue, "smoke-sampled", "sampled")
    offset_ms = durations[0] * 1000
    starts = [start for start, _ in transcript["windows"]]
    assert starts[0] == 0 and any(start > offset_ms for start in starts)
    in_second_track = [ms for _, ms in transcript["words"] if ms > offset_ms]
    assert in_second_track, "no words were heard in the window inside track 2"
    assert min(in_second_track) >= min(start for start in starts if start > offset_ms)
    print(f"\nsampled windows: {transcript['windows']}, words: {len(transcript['words'])}")
