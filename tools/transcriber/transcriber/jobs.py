"""The job queue: one item at a time, persisted so a restart loses nothing finished.

Layout under DATA_DIR:
  jobs/<itemId>.json          the job's status (what GET /jobs returns, plus ordering)
  transcripts/<itemId>.json   the finished transcript, exactly as served
  work/<itemId>/<workKey>/    finished tracks or windows, kept until the job is done so
                              a restart or a retry after failure resumes instead of redoing
  tmp/                        audio being worked on right now; emptied at startup
"""

from __future__ import annotations

import json
import logging
import shutil
import threading
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from .abs_client import ABSRequestError, DownloadCancelledError, ItemNotTranscribableError
from .chunking import ChunkEncodingError
from .engine import TranscriptionCancelledError
from .files import write_atomically
from .groq_engine import GroqError
from .work import ItemTranscriber, WorkHooks, WorkOrder

logger = logging.getLogger(__name__)

ACTIVE_STATES = ("queued", "running", "done")
CANCELLATIONS = (TranscriptionCancelledError, DownloadCancelledError)
# Failures with a message written for a person; anything else is logged with its traceback.
EXPECTED_FAILURES = (ItemNotTranscribableError, ABSRequestError, GroqError, ChunkEncodingError)


@dataclass
class JobRecord:
    item_id: str
    state: str
    mode: str
    sequence: int
    model: str
    work_key: str
    progress: float = 0.0
    error: str | None = None
    duration_ms: int | None = None
    is_cancelled: bool = field(default=False, compare=False)

    def public(self) -> dict[str, Any]:
        return {
            "state": self.state,
            "mode": self.mode,
            "progress": round(self.progress, 4),
            "error": self.error,
            "durationMs": self.duration_ms,
            "model": self.model,
        }

    def stored(self) -> dict[str, Any]:
        return {**self.public(), "sequence": self.sequence, "workKey": self.work_key}


class JobQueue:
    def __init__(self, *, data_dir: Path, item_transcriber: ItemTranscriber, model: str) -> None:
        self._data_dir = data_dir
        self._item_transcriber = item_transcriber
        self._model = model
        self._condition = threading.Condition()
        self._is_stopping = False
        self._jobs: dict[str, JobRecord] = {}
        for folder in ("jobs", "transcripts", "work"):
            (data_dir / folder).mkdir(parents=True, exist_ok=True)
        shutil.rmtree(data_dir / "tmp", ignore_errors=True)
        (data_dir / "tmp").mkdir(parents=True)
        self._load_jobs()
        self._next_sequence = max((job.sequence for job in self._jobs.values()), default=0) + 1

    # Requests from the HTTP side

    def enqueue(self, item_id: str, *, mode: str = "full") -> dict[str, Any]:
        with self._condition:
            existing = self._jobs.get(item_id)
            if existing is not None and existing.state in ACTIVE_STATES:
                # Repeating a request changes nothing, except that a full transcript
                # supersedes a sampled one.
                if not (mode == "full" and existing.mode == "sampled"):
                    return existing.public()
                if existing.state == "queued":
                    existing.mode = mode
                    self._persist(existing)
                    return existing.public()
                existing.is_cancelled = True
                self._transcript_file(item_id).unlink(missing_ok=True)
                existing = None
            # A failed job keeps its work key, so the retry resumes from finished pieces.
            work_key = existing.work_key if existing is not None else uuid.uuid4().hex
            record = JobRecord(item_id, "queued", mode, self._next_sequence, self._model, work_key)
            self._next_sequence += 1
            self._jobs[item_id] = record
            self._persist(record)
            self._condition.notify_all()
            return record.public()

    def status(self, item_id: str) -> dict[str, Any] | None:
        with self._condition:
            record = self._jobs.get(item_id)
            return record.public() if record is not None else None

    def transcript_path(self, item_id: str) -> Path | None:
        with self._condition:
            record = self._jobs.get(item_id)
            if record is None or record.state != "done":
                return None
            path = self._transcript_file(item_id)
            return path if path.exists() else None

    def delete(self, item_id: str) -> None:
        with self._condition:
            record = self._jobs.pop(item_id, None)
            if record is not None:
                # A running job notices this flag, unwinds, and removes its own work.
                record.is_cancelled = True
            self._job_file(item_id).unlink(missing_ok=True)
            self._transcript_file(item_id).unlink(missing_ok=True)
            if record is None or record.state != "running":
                shutil.rmtree(self._data_dir / "work" / item_id, ignore_errors=True)

    # The worker

    def run_forever(self) -> None:
        while self.run_next():
            pass

    def stop(self) -> None:
        with self._condition:
            self._is_stopping = True
            self._condition.notify_all()

    def run_next(self, *, timeout: float | None = None) -> bool:
        """Run the oldest queued job. False once stopping, or if nothing arrived in time."""
        record = self._claim_next(timeout=timeout)
        if record is None:
            return False
        order = WorkOrder(record.item_id, record.mode, record.model, self._work_dir(record))
        try:
            transcript = self._item_transcriber.run(order, self._hooks(record))
        except CANCELLATIONS:
            self._finish_cancelled(record)
        except EXPECTED_FAILURES as error:
            logger.warning("job %s failed: %s", record.item_id, error)
            self._finish_failed(record, str(error))
        except Exception as error:
            logger.exception("job %s failed unexpectedly", record.item_id)
            self._finish_failed(record, f"{type(error).__name__}: {error}")
        else:
            self._finish_done(record, transcript)
        return True

    def _claim_next(self, *, timeout: float | None) -> JobRecord | None:
        with self._condition:
            has_work = self._condition.wait_for(
                lambda: self._is_stopping or self._oldest_queued() is not None, timeout=timeout
            )
            record = self._oldest_queued()
            if self._is_stopping or not has_work or record is None:
                return None
            record.state = "running"
            record.progress = 0.0
            record.error = None
            self._persist(record)
            return record

    def _oldest_queued(self) -> JobRecord | None:
        queued = [job for job in self._jobs.values() if job.state == "queued"]
        return min(queued, key=lambda job: job.sequence, default=None)

    def _hooks(self, record: JobRecord) -> WorkHooks:
        def on_duration(duration_ms: int) -> None:
            with self._condition:
                record.duration_ms = duration_ms
                if self._is_current(record):
                    self._persist(record)

        def on_progress(fraction: float) -> None:
            with self._condition:
                record.progress = fraction

        return WorkHooks(
            should_stop=lambda: record.is_cancelled or self._is_stopping,
            on_duration=on_duration,
            on_progress=on_progress,
        )

    # Recording the outcome. Each checks the record is still the current one, because a
    # DELETE (and perhaps a fresh PUT) may have happened while the work was running.

    def _finish_done(self, record: JobRecord, transcript: dict[str, Any]) -> None:
        with self._condition:
            if not self._is_current(record):
                shutil.rmtree(self._work_dir(record), ignore_errors=True)
                return
            write_atomically(
                self._transcript_file(record.item_id),
                json.dumps(transcript, separators=(",", ":"), ensure_ascii=False),
            )
            record.state = "done"
            record.progress = 1.0
            self._persist(record)
            shutil.rmtree(self._work_dir(record), ignore_errors=True)

    def _finish_failed(self, record: JobRecord, message: str) -> None:
        with self._condition:
            if not self._is_current(record):
                shutil.rmtree(self._work_dir(record), ignore_errors=True)
                return
            record.state = "failed"
            record.error = message
            self._persist(record)

    def _finish_cancelled(self, record: JobRecord) -> None:
        with self._condition:
            if record.is_cancelled:
                shutil.rmtree(self._work_dir(record), ignore_errors=True)
            # Otherwise the service is stopping: the job stays "running" on disk and is
            # queued again at the next start.

    def _is_current(self, record: JobRecord) -> bool:
        return not record.is_cancelled and self._jobs.get(record.item_id) is record

    # Storage

    def _job_file(self, item_id: str) -> Path:
        return self._data_dir / "jobs" / f"{item_id}.json"

    def _transcript_file(self, item_id: str) -> Path:
        return self._data_dir / "transcripts" / f"{item_id}.json"

    def _work_dir(self, record: JobRecord) -> Path:
        return self._data_dir / "work" / record.item_id / record.work_key

    def _persist(self, record: JobRecord) -> None:
        write_atomically(self._job_file(record.item_id), json.dumps(record.stored()))

    def _load_jobs(self) -> None:
        for path in sorted((self._data_dir / "jobs").glob("*.json")):
            try:
                record = _record_from_file(path)
            except (ValueError, KeyError, TypeError) as error:
                aside = path.with_name(f"{path.name}.unreadable")
                logger.error("job file %s is unreadable (%s); moved aside", path.name, error)
                path.replace(aside)
                continue
            if record.state == "running":
                record.state = "queued"
                self._persist(record)
            self._jobs[record.item_id] = record


def _record_from_file(path: Path) -> JobRecord:
    stored = json.loads(path.read_text(encoding="utf-8"))
    return JobRecord(
        item_id=path.stem,
        state=str(stored["state"]),
        mode=str(stored.get("mode") or "full"),
        sequence=int(stored["sequence"]),
        model=str(stored["model"]),
        work_key=str(stored["workKey"]),
        progress=float(stored.get("progress") or 0.0),
        error=stored.get("error"),
        duration_ms=stored.get("durationMs"),
    )
