"""Cuts audio with ffmpeg: overlapping chunks for a hosted API, and sampled windows.

Each chunk *owns* a stretch of the track and hears a little either side of it. A word
is kept only by the chunk that owns its start, so a word cut in half at one chunk's
edge is still heard whole by the chunk that keeps it, and nothing is counted twice.
"""

from __future__ import annotations

import math
import subprocess
from dataclasses import dataclass
from pathlib import Path

# Ten minutes of 16 kHz mono Opus at 32 kbit/s is about 2.4 MB, far under Groq's 25 MB cap.
CHUNK_SECONDS = 600.0
OVERLAP_SECONDS = 2.0
# A tail shorter than this joins the chunk before it: a few seconds of audio on its own
# is where Whisper invents words, and each request is billed for at least 10 s anyway.
MINIMUM_TAIL_SECONDS = 30.0
ENCODED_SUFFIX = ".ogg"


class ChunkEncodingError(Exception):
    """ffmpeg could not cut or re-encode part of a track."""


@dataclass(frozen=True)
class Chunk:
    number: int
    owned_start: float
    owned_end: float
    audio_start: float
    audio_length: float


def plan_chunks(
    duration_seconds: float,
    *,
    chunk_seconds: float = CHUNK_SECONDS,
    overlap_seconds: float = OVERLAP_SECONDS,
    minimum_tail_seconds: float = MINIMUM_TAIL_SECONDS,
) -> list[Chunk]:
    """Split a track of the given length into chunks that together own all of it."""
    if chunk_seconds <= 0:
        raise ValueError(f"chunk_seconds must be positive, got {chunk_seconds}")
    count = max(1, math.ceil((duration_seconds - minimum_tail_seconds) / chunk_seconds))
    chunks: list[Chunk] = []
    for number in range(count):
        owned_start = number * chunk_seconds
        is_last = number == count - 1
        # The last chunk owns everything after it: ABS's duration can be a little short.
        owned_end = math.inf if is_last else owned_start + chunk_seconds
        audio_start = max(0.0, owned_start - overlap_seconds)
        audio_end = (duration_seconds if is_last else owned_end) + overlap_seconds
        chunks.append(
            Chunk(
                number=number,
                owned_start=owned_start,
                owned_end=owned_end,
                audio_start=audio_start,
                audio_length=audio_end - audio_start,
            )
        )
    return chunks


def owned_words(chunk: Chunk, chunk_words: list[tuple[str, float]]) -> list[tuple[str, float]]:
    """Move a chunk's words onto the track clock and keep only those it owns."""
    kept: list[tuple[str, float]] = []
    for word, start_in_chunk in chunk_words:
        track_seconds = chunk.audio_start + start_in_chunk
        if chunk.owned_start <= track_seconds < chunk.owned_end:
            kept.append((word, track_seconds))
    return kept


OPUS_OUTPUT = ["-c:a", "libopus", "-b:a", "32k", "-f", "ogg"]
WAV_OUTPUT = ["-c:a", "pcm_s16le", "-f", "wav"]


def encode_chunk(source: Path, chunk: Chunk, destination: Path) -> None:
    """Write one chunk of `source` to `destination` as 16 kHz mono 32 kbit/s Opus."""
    cut_audio(
        [str(source)],
        start_seconds=chunk.audio_start,
        length_seconds=chunk.audio_length,
        destination=destination,
        output_args=OPUS_OUTPUT,
        description=f"chunk {chunk.number} of {source.name}",
    )


def cut_audio(
    input_args: list[str],
    *,
    start_seconds: float,
    length_seconds: float,
    destination: Path,
    output_args: list[str],
    description: str,
) -> None:
    """Run ffmpeg to cut a stretch of the input to 16 kHz mono in the given format.

    `input_args` ends with the input itself, so callers can put options such as
    `-headers` in front of a URL. `description` names the cut in errors; it must
    never contain a token.
    """
    if not input_args:
        raise ValueError(f"no input given for {description}")
    *input_options, input_source = input_args
    command = [
        "ffmpeg",
        "-nostdin",
        "-hide_banner",
        "-loglevel",
        "error",
        "-y",
        # Before -i, so ffmpeg seeks the input (with Range requests over HTTP)
        # instead of decoding everything up to the window.
        "-ss",
        f"{start_seconds:.3f}",
        "-t",
        f"{length_seconds:.3f}",
        # Input options apply to the next -i, so they must come before it.
        *input_options,
        "-i",
        input_source,
        "-vn",
        "-ac",
        "1",
        "-ar",
        "16000",
        *output_args,
        str(destination),
    ]
    try:
        result = subprocess.run(command, capture_output=True, text=True, check=False)
    except FileNotFoundError as error:
        raise ChunkEncodingError("ffmpeg is not installed; this mode needs it") from error
    if result.returncode != 0 or not destination.exists():
        detail = result.stderr.strip()[-400:] or f"exit code {result.returncode}"
        raise ChunkEncodingError(f"ffmpeg failed on {description}: {detail}")
