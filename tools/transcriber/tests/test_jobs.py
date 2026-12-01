"""The queue's behaviour: lifecycle, ordering, persistence, cancellation, modes."""

from __future__ import annotations

import threading
import time
from collections.abc import Callable

from conftest import Harness

THREE_TRACKS = [
    (100.0, [(" Call", 0.5), (" me", 0.9)]),
    (250.5, [(" Ishmael.", 1.0)]),
    (60.0, [(" ", 2.0), (" Some", 59.5)]),
]


def wait_for(condition: Callable[[], bool], timeout: float = 5.0) -> None:
    deadline = time.monotonic() + timeout
    while not condition():
        if time.monotonic() > deadline:
            raise AssertionError("condition not met in time")
        time.sleep(0.01)


def test_a_new_job_is_queued_with_no_progress(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    assert harness.queue.enqueue("book-1") == {
        "state": "queued",
        "mode": "full",
        "progress": 0.0,
        "error": None,
        "durationMs": None,
        "model": "fake-model",
    }


def test_an_unknown_job_has_no_status(harness: Harness) -> None:
    assert harness.queue.status("never") is None


def test_a_full_job_assembles_book_time_across_tracks(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1")
    assert harness.queue.run_next(timeout=1)
    transcript = harness.transcript("book-1")
    assert transcript["words"] == [
        ["Call", 500],
        ["me", 900],
        ["Ishmael.", 101_000],
        ["Some", 410_000],
    ]
    assert (transcript["durationMs"], transcript["mode"], transcript["language"]) == (
        410_500,
        "full",
        "en",
    )
    assert "windows" not in transcript


def test_a_finished_job_is_done_with_full_progress(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1")
    harness.queue.run_next(timeout=1)
    status = harness.queue.status("book-1")
    assert status is not None
    assert (status["state"], status["progress"], status["durationMs"]) == ("done", 1.0, 410_500)


def test_the_transcript_is_compact_json(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1")
    harness.queue.run_next(timeout=1)
    path = harness.queue.transcript_path("book-1")
    assert path is not None and ", " not in path.read_text() and "\n" not in path.read_text()


def test_downloads_are_deleted_after_each_track(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1")
    harness.queue.run_next(timeout=1)
    assert list((harness.data_dir / "tmp").iterdir()) == []
    assert harness.abs.downloads == [("book-1", 0), ("book-1", 1), ("book-1", 2)]


def test_enqueue_is_idempotent_while_queued_running_or_done(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    first = harness.queue.enqueue("book-1")
    assert harness.queue.enqueue("book-1") == first
    harness.queue.run_next(timeout=1)
    harness.queue.enqueue("book-1")
    assert harness.queue.run_next(timeout=0.05) is False
    assert len(harness.transcriber.calls) == 3


def test_a_podcast_fails_cleanly_with_a_message(harness: Harness) -> None:
    harness.abs.not_books.add("pod-1")
    harness.queue.enqueue("pod-1")
    harness.queue.run_next(timeout=1)
    status = harness.queue.status("pod-1")
    assert status is not None and status["state"] == "failed"
    assert "podcast" in status["error"]
    assert harness.queue.transcript_path("pod-1") is None


def test_an_unexpected_error_fails_the_job_and_names_the_error(harness: Harness) -> None:
    harness.queue.enqueue("missing-book")  # FakeABS raises KeyError for an unknown item
    harness.queue.run_next(timeout=1)
    status = harness.queue.status("missing-book")
    assert status is not None and status["error"].startswith("KeyError")


def test_a_failed_job_can_be_queued_again_and_resumes_from_finished_tracks(
    harness: Harness,
) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    real_download = harness.abs.download
    calls = {"count": 0}

    def failing_on_third(track, destination, *, should_stop):  # type: ignore[no-untyped-def]
        calls["count"] += 1
        if calls["count"] == 3:
            raise KeyError("network fell over")
        real_download(track, destination, should_stop=should_stop)

    harness.abs.download = failing_on_third  # type: ignore[method-assign]
    harness.queue.enqueue("book-1")
    harness.queue.run_next(timeout=1)
    assert harness.queue.status("book-1")["state"] == "failed"  # type: ignore[index]
    harness.queue.enqueue("book-1")
    harness.queue.run_next(timeout=1)
    assert harness.queue.status("book-1")["state"] == "done"  # type: ignore[index]
    assert len(harness.transcriber.calls) == 3  # tracks 0 and 1 were not transcribed twice


def test_jobs_run_one_at_a_time_in_the_order_they_were_queued(harness: Harness) -> None:
    for item_id in ("c-book", "a-book", "b-book"):
        harness.abs.add_book(item_id, [(10.0, [(item_id, 0.0)])])
        harness.queue.enqueue(item_id)
    worker = threading.Thread(target=harness.queue.run_forever, daemon=True)
    worker.start()
    wait_for(lambda: harness.queue.status("b-book")["state"] == "done")  # type: ignore[index]
    assert len(harness.transcriber.calls) == 3
    assert [harness.abs.downloads[n][0] for n in range(3)] == ["c-book", "a-book", "b-book"]
    assert harness.transcriber.most_active == 1


def test_only_one_job_is_running_while_others_wait(harness: Harness) -> None:
    harness.transcriber.gate = threading.Event()
    for item_id in ("first", "second"):
        harness.abs.add_book(item_id, [(10.0, [("x", 0.0)])])
        harness.queue.enqueue(item_id)
    threading.Thread(target=harness.queue.run_forever, daemon=True).start()
    assert harness.transcriber.started.wait(2)
    assert harness.queue.status("first")["state"] == "running"  # type: ignore[index]
    assert harness.queue.status("second")["state"] == "queued"  # type: ignore[index]


def test_finished_transcripts_survive_a_restart(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1")
    harness.queue.run_next(timeout=1)
    harness.queue = harness.new_queue()
    assert harness.queue.status("book-1")["state"] == "done"  # type: ignore[index]
    assert harness.transcript("book-1")["words"][0] == ["Call", 500]


def test_a_job_running_at_restart_is_queued_again(harness: Harness) -> None:
    harness.transcriber.gate = threading.Event()
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1")
    threading.Thread(target=harness.queue.run_forever, daemon=True).start()
    assert harness.transcriber.started.wait(2)
    restarted = harness.new_queue()
    assert restarted.status("book-1")["state"] == "queued"  # type: ignore[index]


def test_queue_order_survives_a_restart(harness: Harness) -> None:
    for item_id in ("zeta", "alpha"):
        harness.abs.add_book(item_id, [(10.0, [("x", 0.0)])])
        harness.queue.enqueue(item_id)
    harness.queue = harness.new_queue()
    harness.queue.run_next(timeout=1)
    assert harness.queue.status("zeta")["state"] == "done"  # type: ignore[index]
    assert harness.queue.status("alpha")["state"] == "queued"  # type: ignore[index]


def test_an_unreadable_job_file_is_moved_aside_not_fatal(harness: Harness) -> None:
    (harness.data_dir / "jobs" / "broken.json").write_text("{not json")
    harness.queue = harness.new_queue()
    assert harness.queue.status("broken") is None
    assert (harness.data_dir / "jobs" / "broken.json.unreadable").exists()


def test_delete_removes_a_finished_job_and_its_transcript(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1")
    harness.queue.run_next(timeout=1)
    harness.queue.delete("book-1")
    assert harness.queue.status("book-1") is None
    assert not (harness.data_dir / "transcripts" / "book-1.json").exists()


def test_delete_of_an_unknown_job_is_harmless(harness: Harness) -> None:
    harness.queue.delete("never-queued")
    assert harness.queue.status("never-queued") is None


def test_deleting_a_running_job_cancels_it_and_writes_nothing(harness: Harness) -> None:
    harness.transcriber.gate = threading.Event()
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1")
    worker = threading.Thread(target=harness.queue.run_next, daemon=True)
    worker.start()
    assert harness.transcriber.started.wait(2)
    harness.queue.delete("book-1")
    worker.join(2)
    assert not worker.is_alive()
    assert harness.queue.status("book-1") is None
    assert not (harness.data_dir / "transcripts" / "book-1.json").exists()
    assert list((harness.data_dir / "work").rglob("*.json")) == []


# Sampled mode


def test_a_sampled_job_transcribes_only_the_planned_windows(harness: Harness) -> None:
    harness.abs.add_book("book-1", [(200.0, []), (200.0, [])], chapters_ms=[0, 200_000])
    harness.queue.enqueue("book-1", mode="sampled")
    harness.queue.run_next(timeout=1)
    transcript = harness.transcript("book-1")
    assert transcript["mode"] == "sampled"
    assert transcript["windows"] == [
        [0, 20_000],
        [150_000, 20_000],
        [178_500, 20_000],
        [206_000, 20_000],
        [300_000, 20_000],
        [380_000, 20_000],
    ]
    assert transcript["words"][:2] == [["at0", 1250], ["at150000", 151_250]]
    assert harness.abs.downloads == []  # windows are cut, whole tracks never fetched


def test_a_sampled_job_counts_progress_in_windows(harness: Harness) -> None:
    harness.abs.add_book("book-1", [(400.0, [])])
    seen: list[float] = []
    harness.queue.enqueue("book-1", mode="sampled")
    original = harness.transcriber.transcribe

    def recording(request, *, on_progress, should_stop):  # type: ignore[no-untyped-def]
        seen.append(harness.queue.status("book-1")["progress"])  # type: ignore[index]
        return original(request, on_progress=on_progress, should_stop=should_stop)

    harness.transcriber.transcribe = recording  # type: ignore[method-assign]
    harness.queue.run_next(timeout=1)
    assert seen == [0.0, 0.25, 0.5, 0.75]


def test_a_book_no_longer_than_a_clip_samples_nothing_and_finishes(harness: Harness) -> None:
    harness.abs.add_book("short", [(15.0, [("hi", 0.0)])])
    harness.queue.enqueue("short", mode="sampled")
    harness.queue.run_next(timeout=1)
    transcript = harness.transcript("short")
    assert (transcript["windows"], transcript["words"]) == ([], [])


def test_full_supersedes_a_finished_sampled_job(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1", mode="sampled")
    harness.queue.run_next(timeout=1)
    status = harness.queue.enqueue("book-1", mode="full")
    assert (status["state"], status["mode"]) == ("queued", "full")
    assert harness.queue.transcript_path("book-1") is None
    harness.queue.run_next(timeout=1)
    assert harness.transcript("book-1")["mode"] == "full"


def test_sampled_does_not_replace_a_finished_full_job(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1")
    harness.queue.run_next(timeout=1)
    status = harness.queue.enqueue("book-1", mode="sampled")
    assert (status["state"], status["mode"]) == ("done", "full")


def test_full_upgrades_a_queued_sampled_job_in_place(harness: Harness) -> None:
    harness.abs.add_book("book-1", THREE_TRACKS)
    harness.queue.enqueue("book-1", mode="sampled")
    assert harness.queue.enqueue("book-1", mode="full")["mode"] == "full"
    harness.queue.run_next(timeout=1)
    assert harness.cut_windows == []


def test_full_supersedes_a_running_sampled_job(harness: Harness) -> None:
    harness.transcriber.gate = threading.Event()
    harness.abs.add_book("book-1", [(400.0, [("w", 1.0)])])
    harness.queue.enqueue("book-1", mode="sampled")
    worker = threading.Thread(target=harness.queue.run_next, daemon=True)
    worker.start()
    assert harness.transcriber.started.wait(2)
    harness.queue.enqueue("book-1", mode="full")
    worker.join(2)
    assert harness.queue.status("book-1")["state"] == "queued"  # type: ignore[index]
    harness.transcriber.gate.set()
    harness.queue.run_next(timeout=1)
    assert harness.transcript("book-1")["mode"] == "full"
