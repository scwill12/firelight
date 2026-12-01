"""Book time, the window plan, window placement, chunk planning, languages and config."""

from __future__ import annotations

import math

import pytest
from conftest import make_track

from transcriber.book_time import words_in_book_time
from transcriber.chunking import Chunk, owned_words, plan_chunks
from transcriber.config import ConfigError, load_config
from transcriber.groq_engine import retry_delay
from transcriber.languages import language_code
from transcriber.sampling import place_windows
from transcriber.window_plan import plan_windows

BASE_ENV = {
    "ABS_URL": "http://abs.local:13378/abs/",
    "ABS_TOKEN": "abs-secret-1",
    "API_TOKEN": "api-secret-2",
}


# Book time


def test_book_time_adds_track_offset_and_rounds_to_whole_milliseconds() -> None:
    assert words_in_book_time(125.5, [(" Hello", 0.0), ("world.", 1.2346)]) == [
        ("Hello", 125500),
        ("world.", 126735),
    ]


def test_book_time_skips_words_that_are_only_whitespace() -> None:
    assert words_in_book_time(0, [(" ", 1.0), ("", 2.0), (" a ", 3.0)]) == [("a", 3000)]


def test_book_time_of_no_words_is_empty() -> None:
    assert words_in_book_time(10, []) == []


def test_book_time_clamps_a_negative_whisper_start_to_the_track_start() -> None:
    assert words_in_book_time(60, [("early", -0.02)]) == [("early", 60000)]


# The window plan. Every expected list below is the output of the phone's Swift
# AlignmentVerifier.plan, run with `swift` on the same inputs and pasted in unchanged.


def test_plan_has_no_windows_when_the_book_is_no_longer_than_a_clip() -> None:
    assert plan_windows(20_000, []) == []
    assert plan_windows(19_999, [0]) == []


def test_plan_for_a_book_just_longer_than_a_clip_is_one_window_at_zero() -> None:
    assert plan_windows(20_001, []) == [(0, 20_000)]


def test_plan_without_chapters_is_evenly_spaced_plus_the_end() -> None:
    assert [start for start, _ in plan_windows(400_000, [])] == [0, 150_000, 300_000, 380_000]


def test_plan_adds_chapter_leads_and_tails_and_drops_crowded_starts() -> None:
    starts = [start for start, _ in plan_windows(400_000, [0, 200_000])]
    assert starts == [0, 150_000, 178_500, 206_000, 300_000, 380_000]


def test_plan_matches_the_phone_on_a_long_book_with_many_chapters() -> None:
    chapters = [0, 95_250, 1_203_999, 2_400_000, 3_599_000]
    starts = [start for start, _ in plan_windows(3_605_000, chapters)]
    assert starts == SWIFT_VECTOR_LONG_BOOK


SWIFT_VECTOR_LONG_BOOK = [
    0,
    73_750,
    101_250,
    150_000,
    300_000,
    450_000,
    600_000,
    750_000,
    900_000,
    1_050_000,
    1_182_499,
    1_209_999,
    1_350_000,
    1_500_000,
    1_650_000,
    1_800_000,
    1_950_000,
    2_100_000,
    2_250_000,
    2_378_500,
    2_400_000,
    2_550_000,
    2_700_000,
    2_850_000,
    3_000_000,
    3_150_000,
    3_300_000,
    3_450_000,
    3_577_500,
]


def test_every_planned_window_is_one_clip_long() -> None:
    assert {length for _, length in plan_windows(1_000_000, [500_000])} == {20_000}


# Placing windows on tracks


def test_a_window_goes_in_the_track_holding_its_start() -> None:
    tracks = [make_track(0, 0, 100), make_track(1, 100, 100)]
    placed = place_windows(tracks, [(10_000, 20_000), (120_000, 20_000)])
    assert [(w.track_position, w.start_in_track_seconds) for w in placed] == [(0, 10.0), (1, 20.0)]


def test_a_window_crossing_a_track_end_is_trimmed_to_it() -> None:
    tracks = [make_track(0, 0, 100), make_track(1, 100, 100)]
    placed = place_windows(tracks, [(90_000, 20_000)])
    assert (placed[0].start_ms, placed[0].length_ms) == (90_000, 10_000)


def test_a_window_trimmed_below_three_seconds_is_skipped() -> None:
    tracks = [make_track(0, 0, 100), make_track(1, 100, 100)]
    assert place_windows(tracks, [(97_001, 20_000)]) == []
    assert len(place_windows(tracks, [(97_000, 20_000)])) == 1


def test_a_window_starting_exactly_on_a_track_boundary_belongs_to_the_next_track() -> None:
    tracks = [make_track(0, 0, 100), make_track(1, 100, 100)]
    assert place_windows(tracks, [(100_000, 20_000)])[0].track_position == 1


def test_a_window_past_the_last_track_is_skipped_and_numbers_stay_contiguous() -> None:
    tracks = [make_track(0, 0, 100)]
    placed = place_windows(tracks, [(0, 20_000), (150_000, 20_000), (50_000, 20_000)])
    assert [(w.number, w.start_ms) for w in placed] == [(0, 0), (1, 50_000)]


# Chunk planning and overlap ownership (Groq)


def test_a_short_track_is_one_chunk_that_owns_everything() -> None:
    chunks = plan_chunks(42.0)
    assert len(chunks) == 1
    assert (chunks[0].audio_start, chunks[0].owned_end) == (0.0, math.inf)


def test_chunks_overlap_their_neighbours_by_two_seconds() -> None:
    chunks = plan_chunks(1500.0)
    assert [(c.audio_start, c.audio_start + c.audio_length) for c in chunks] == [
        (0.0, 602.0),
        (598.0, 1202.0),
        (1198.0, 1502.0),
    ]


def test_a_tail_under_thirty_seconds_joins_the_previous_chunk() -> None:
    assert len(plan_chunks(1229.0)) == 2
    assert len(plan_chunks(1231.0)) == 3


def test_owned_words_moves_to_track_time_and_drops_words_owned_by_a_neighbour() -> None:
    chunk = Chunk(number=1, owned_start=600, owned_end=1200, audio_start=598, audio_length=604)
    words = [("before", 1.5), ("first", 2.0), ("last", 601.9), ("after", 602.0)]
    assert owned_words(chunk, words) == [("first", 600.0), ("last", 1199.9)]


def test_non_positive_chunk_length_is_rejected_by_name() -> None:
    with pytest.raises(ValueError, match="chunk_seconds"):
        plan_chunks(100, chunk_seconds=0)


# Retry delays


def test_retry_after_in_seconds_is_honoured() -> None:
    assert retry_delay("7", attempt=5) == 7.0


def test_without_retry_after_the_backoff_doubles_and_caps() -> None:
    assert [retry_delay(None, attempt=n) for n in range(7)] == [2, 4, 8, 16, 32, 60, 60]


def test_an_unreadable_retry_after_falls_back_to_backoff() -> None:
    assert retry_delay("soon", attempt=1) == 4


# Languages


@pytest.mark.parametrize(
    ("reported", "expected"),
    [("English", "en"), ("en", "en"), (" german ", "de"), ("Klingon", None), (None, None)],
)
def test_language_names_become_iso_codes(reported: str | None, expected: str | None) -> None:
    assert language_code(reported) == expected


# Config


def test_config_defaults() -> None:
    config = load_config(BASE_ENV)
    assert (config.model, config.device, config.port, config.beam_size, config.cpu_threads) == (
        "small",
        "auto",
        8787,
        1,
        4,
    )
    assert config.backend == "local"
    assert config.abs_url == "http://abs.local:13378/abs"


@pytest.mark.parametrize("missing", ["ABS_URL", "ABS_TOKEN", "API_TOKEN"])
def test_config_refuses_to_start_without_a_required_setting(missing: str) -> None:
    env = {name: value for name, value in BASE_ENV.items() if name != missing}
    with pytest.raises(ConfigError, match=missing):
        load_config(env)


def test_config_treats_a_blank_api_token_as_missing() -> None:
    with pytest.raises(ConfigError, match="API_TOKEN"):
        load_config({**BASE_ENV, "API_TOKEN": "   "})


def test_groq_backend_requires_its_key() -> None:
    with pytest.raises(ConfigError, match="GROQ_API_KEY"):
        load_config({**BASE_ENV, "BACKEND": "groq"})


def test_groq_backend_defaults_to_turbo_and_reports_it_as_the_model() -> None:
    config = load_config({**BASE_ENV, "BACKEND": "groq", "GROQ_API_KEY": "gsk_secret"})
    assert config.active_model == "whisper-large-v3-turbo"


def test_config_repr_never_shows_a_secret() -> None:
    config = load_config({**BASE_ENV, "BACKEND": "groq", "GROQ_API_KEY": "gsk_secret"})
    for secret in ("gsk_secret", "abs-secret-1", "api-secret-2"):
        assert secret not in repr(config)


@pytest.mark.parametrize(
    ("name", "value"),
    [("PORT", "eighty"), ("PORT", "0"), ("CPU_THREADS", "-2"), ("DEVICE", "tpu"), ("BACKEND", "x")],
)
def test_config_rejects_bad_values_by_name(name: str, value: str) -> None:
    with pytest.raises(ConfigError, match=name):
        load_config({**BASE_ENV, name: value})
