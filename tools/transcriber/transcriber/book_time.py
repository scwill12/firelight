"""Converts per-track word timings into book time, the clock the phone aligns against."""

from __future__ import annotations

from collections.abc import Iterable

TimedWord = tuple[str, int]


def words_in_book_time(
    track_start_offset_seconds: float, track_words: Iterable[tuple[str, float]]
) -> list[TimedWord]:
    """Shift a track's (word, seconds-into-track) pairs to (word, book milliseconds)."""
    shifted: list[TimedWord] = []
    for raw_word, start_seconds in track_words:
        word = raw_word.strip()
        if not word:
            continue
        book_seconds = track_start_offset_seconds + max(start_seconds, 0.0)
        shifted.append((word, round(book_seconds * 1000)))
    return shifted
