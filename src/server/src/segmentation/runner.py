"""Temporary job runner: one worker thread, a queue, job statuses in memory (lost on restart).

The worker loads the engine first (the server answers requests meanwhile), then runs queued jobs one at a time.
If loading fails, the jobs waiting fail with the reason and the next job makes it try again.
"""

import logging
import queue
import threading

from models import JobStatus, Status
from segmentation import pipeline
from segmentation.pipeline import Job, Loaded

log = logging.getLogger(__name__)

MSG_CHARS = 200  # error message shown to the client; the full text goes to the log

_STOP = object()
_queue: queue.Queue[Job | object] = queue.Queue()
_statuses: dict[str, JobStatus] = {}
_lock = threading.Lock()  # the worker writes statuses while request handlers read them
_thread: threading.Thread | None = None


def start() -> None:
    """Start the worker thread and return at once."""
    global _thread
    if _thread is not None and _thread.is_alive():
        return
    _thread = threading.Thread(target=_work, name="runner", daemon=True)
    _thread.start()


def stop() -> None:
    """Ask the worker to stop after its current job; doesn't wait (a daemon thread never blocks the server's exit)."""
    _queue.put(_STOP)


def submit(job: Job) -> None:
    _set(job.id, Status.in_queue)
    _queue.put(job)


def status(job_id: str) -> JobStatus | None:
    with _lock:
        return _statuses.get(job_id)


def _set(job_id: str, status: Status, msg: str | None = None) -> None:
    with _lock:
        _statuses[job_id] = JobStatus(status=status, msg=msg)


def _work() -> None:
    loaded = _load()
    while (job := _queue.get()) is not _STOP:
        assert isinstance(job, Job)
        if loaded is None:  # the last load failed: try again for this job
            loaded = _load(job)
            if loaded is None:
                continue
        _run(job, loaded)


def _load(job: Job | None = None) -> Loaded | None:
    """pipeline.load(), or None after failing `job` and every job waiting with the reason."""
    try:
        return pipeline.load()
    except Exception as error:
        log.exception("Loading the segmentation engine failed")
        msg = f"The segmentation engine could not start: {_short(error)}"
        for failed in ([job] if job else []) + _drain():
            _set(failed.id, Status.error, msg)
        return None


def _drain() -> list[Job]:
    """Take every job waiting off the queue (a stop request stays on it)."""
    jobs, stop = [], False
    while True:
        try:
            item = _queue.get_nowait()
        except queue.Empty:
            break
        if item is _STOP:
            stop = True
        else:
            assert isinstance(item, Job)
            jobs.append(item)
    if stop:
        _queue.put(_STOP)
    return jobs


def _run(job: Job, loaded: Loaded) -> None:
    _set(job.id, Status.in_progress)
    try:
        pipeline.run(job, loaded)
    except Exception as error:
        log.exception("Job %s failed", job.id)
        _set(job.id, Status.error, _short(error))
    else:
        _set(job.id, Status.done)


def _short(error: Exception) -> str:
    """The error's first line (SimpleITK's: its `sitk::ERROR:` line), at most MSG_CHARS long, for the client."""
    lines = [line.strip() for line in str(error).splitlines() if line.strip()]
    sitk_error = [line.split("sitk::ERROR:", 1)[1].strip() for line in lines if "sitk::ERROR:" in line]
    text = (sitk_error or lines or [type(error).__name__])[0]
    return text if len(text) <= MSG_CHARS else text[: MSG_CHARS - 1] + "…"
