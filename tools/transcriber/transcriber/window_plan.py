"""Which short windows of a book sampled mode transcribes.

This must produce exactly what the phone's `AlignmentVerifier.plan` produces
(Packages/FirelightKit/Sources/ReadAlongKit/AlignmentVerifier.swift); the phone
matches each window against the ebook, so a window it did not plan for is wasted
and one it planned for and did not get is a gap. `test_window_plan.py` pins both
to the same vectors.
"""

from __future__ import annotations

SPACING_MS = 150_000
CLIP_MS = 20_000
CHAPTER_LEAD_MS = 6_000
# How far before a chapter starts its "last words" window ends.
CHAPTER_TAIL_GAP_MS = 1_500

Window = tuple[int, int]


def plan_windows(
    duration_ms: int,
    chapter_starts_ms: list[int],
    *,
    spacing_ms: int = SPACING_MS,
    clip_ms: int = CLIP_MS,
    chapter_lead_ms: int = CHAPTER_LEAD_MS,
) -> list[Window]:
    """Return (startMs, lengthMs) windows in book order."""
    if duration_ms <= clip_ms:
        return []
    last = duration_ms - clip_ms
    starts = set(range(0, last + 1, spacing_ms))
    starts.add(last)
    for chapter in chapter_starts_ms:
        if chapter + chapter_lead_ms <= last:
            starts.add(chapter + chapter_lead_ms)
        if chapter > clip_ms + CHAPTER_TAIL_GAP_MS:
            starts.add(chapter - clip_ms - CHAPTER_TAIL_GAP_MS)
    kept: list[int] = []
    for start in sorted(starts):
        if not kept or start >= kept[-1] + clip_ms:
            kept.append(start)
    return [(start, clip_ms) for start in kept]
