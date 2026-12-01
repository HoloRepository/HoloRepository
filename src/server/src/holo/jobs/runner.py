"""Run queued jobs one at a time in a worker thread.

The worker loads the engine first (the server answers requests meanwhile), then runs queued jobs one at a time.
If loading fails, the jobs waiting fail with the reason and the next job makes it try again.
"""

import gc
import logging
import queue
import threading
import traceback

import torch

from holo import devices
from holo.jobs import pipeline, store
from holo.jobs.pipeline import Job, Loaded
from holo.models import Status

log = logging.getLogger(__name__)

_STOP = object()
_queue: queue.Queue[Job | object] = queue.Queue()
_thread: threading.Thread | None = None


def start() -> None:
    """Start the worker thread and return at once."""
    global _thread
    if _thread is not None and _thread.is_alive():
        return
    store.fail_unfinished_jobs()
    _thread = threading.Thread(target=_work, name="runner", daemon=True)
    _thread.start()


def stop() -> None:
    """Ask the worker to stop after its current job; doesn't wait (a daemon thread never blocks the server's exit)."""
    _queue.put(_STOP)


def submit(job: Job) -> None:
    _queue.put(job)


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
    loaded = None
    try:
        loaded = pipeline.load()
    except Exception as error:
        log.exception("Loading the segmentation engine failed")
        reason = store.short_error(str(error), type(error).__name__)
        msg = f"The segmentation engine could not start: {reason}"
        for failed in ([job] if job else []) + _drain():
            _fail(failed, msg)
    # After the handler, as in _run: the warm-up's cache, or what a failed load had loaded before it raised.
    _free_device_memory(loaded.device.device if loaded else None)
    return loaded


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
    try:
        store.write_run(job.folder, store.RunRecord(job=job.id, status=Status.in_progress))
        pipeline.run(job, loaded)
    except Exception as error:
        log.exception("Job %s failed", job.id)
        record = store.read_run(job.folder)
        if record is None or record.status != Status.error:
            _fail(job, str(error), traceback.format_exc())
    # After the handler: a failed job's traceback holds its tensors until the handler ends.
    _free_device_memory(loaded.device.device)


def _free_device_memory(device: torch.device | None) -> None:
    """Hand back the memory PyTorch keeps cached after loading or a job (about the job's peak, 12-16 GB on a GPU), so
    other programs can use it while the server waits; only the loaded models stay.

    `device`: None after a failed load (there is no Loaded), then the one a load picks.
    """
    gc.collect()  # tensors left in a reference cycle are only freed by the collector
    try:
        devices.empty_cache_on(device or devices.detect())
    except Exception:  # never stop the runner over it
        log.warning("Could not free the device's cached memory", exc_info=True)


def _fail(job: Job, error: str, trace: str | None = None) -> None:
    record = store.RunRecord(job=job.id, status=Status.error, error=error, traceback=trace)
    try:
        store.write_run(job.folder, record)
    except OSError:
        log.exception("Could not save the failure status for job %s", job.id)
