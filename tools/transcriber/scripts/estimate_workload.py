"""Estimates how long a library takes to transcribe, full versus sampled.

Uses the service's own window plan, so the sampled share is exact for the book shape
given; the real-time factor is the input that carries all the uncertainty.

    python scripts/estimate_workload.py --hours 10 --chapters 30 --books 400 --rtf 0.15 0.35
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from transcriber.window_plan import plan_windows  # noqa: E402


def sampled_share(book_hours: float, chapters: int) -> tuple[int, float]:
    """Windows planned for an evenly chaptered book, and the fraction of its audio they cover."""
    duration_ms = round(book_hours * 3_600_000)
    chapter_starts = [round(duration_ms * number / chapters) for number in range(chapters)]
    windows = plan_windows(duration_ms, chapter_starts)
    return len(windows), sum(length for _, length in windows) / duration_ms


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--hours", type=float, required=True, help="length of a typical book")
    parser.add_argument("--chapters", type=int, required=True, help="chapters in a typical book")
    parser.add_argument("--books", type=int, required=True)
    parser.add_argument("--rtf", type=float, nargs=2, required=True, metavar=("LOW", "HIGH"))
    arguments = parser.parse_args()
    if arguments.hours <= 0 or arguments.chapters <= 0 or arguments.books <= 0:
        parser.error("--hours, --chapters and --books must be positive")

    window_count, share = sampled_share(arguments.hours, arguments.chapters)
    low, high = arguments.rtf
    full_book = [arguments.hours * rtf for rtf in (low, high)]
    sampled_book = [hours * share for hours in full_book]
    print(
        f"{arguments.hours:g} h book, {arguments.chapters} chapters: {window_count} windows"
        f" = {share:.1%} of the audio. Per book: full {full_book[0]:.1f}-{full_book[1]:.1f} h,"
        f" sampled {sampled_book[0] * 60:.0f}-{sampled_book[1] * 60:.0f} min."
        f" {arguments.books} books: full {full_book[0] * arguments.books / 24:.0f}-"
        f"{full_book[1] * arguments.books / 24:.0f} days,"
        f" sampled {sampled_book[0] * arguments.books / 24:.1f}-"
        f"{sampled_book[1] * arguments.books / 24:.1f} days of continuous running."
    )


if __name__ == "__main__":
    main()
