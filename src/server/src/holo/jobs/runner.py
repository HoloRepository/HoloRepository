"""Run queued jobs one at a time in a worker thread.

The worker loads the engine first (the server answers requests meanwhile), then runs queued jobs one at a time.
If loading fails, the jobs waiting fail with the reason and the next job makes it try again. It also keeps what
`estimate` needs: the jobs waiting, the one running and its progress, and this machine's rates.
"""

import gc
import logging
import math
import queue
import threading
import traceback

import torch

from holo import devices
from holo.jobs import eta, pipeline, store
from holo.jobs.pipeline import Job, Loaded
from holo.models import Status

log = logging.getLogger(__name__)

_STOP = object()
_queue: queue.Queue[Job | object] = queue.Queue()
_thread: threading.Thread | None = None

_lock = threading.Lock()  # for the state below: status requests read it from their own threads
_waiting: list[Job] = []  # queued, in order
_running: tuple[Job, eta.Progress] | None = None
_loaded: Loaded | None = None  # the last successful load
_rates: eta.Rates | None = None  # this machine's: the device type's defaults, then learned from each job done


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
    with _lock:
        _waiting.append(job)
    _queue.put(job)


def estimate(job_id: str) -> tuple[int, int | None] | None:
    """For a job waiting or running: how many jobs run before it, and the seconds until it is done (None until the
    engine has loaded). None for any other job."""
    with _lock:
        running, waiting, loaded, rates = _running, list(_waiting), _loaded, _rates
    if running is not None and running[0].id == job_id:
        return 0, math.ceil(running[1].remaining(rates)) if rates else None
    position = next((i for i, job in enumerate(waiting) if job.id == job_id), None)
    if position is None:
        return None
    ahead = position + (running is not None)
    if loaded is None or rates is None:
        return ahead, None
    seconds = running[1].remaining(rates) if running else 0.0
    for job in waiting[: position + 1]:
        seconds += eta.full(_size(job, loaded), _addons(job, loaded), rates)
    return ahead, math.ceil(seconds)


def _size(job: Job, loaded: Loaded) -> int:
    return loaded.engines[job.model].work(job.ct)


def _addons(job: Job, loaded: Loaded) -> list[str]:
    """The requested add-ons that are ready (the others are not run)."""
    return [name for name in job.addons if name in loaded.addons]


def _work() -> None:
    loaded = _load()
    while (job := _queue.get()) is not _STOP:
        assert isinstance(job, Job)
        _taken([job])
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
    if loaded is not None:
        global _loaded, _rates
        with _lock:
            _loaded = loaded
            _rates = _rates or eta.DEFAULTS[loaded.device.type]
    return loaded


def _taken(jobs: list[Job]) -> None:
    """Jobs off the queue are no longer waiting."""
    with _lock:
        _waiting[:] = [job for job in _waiting if job not in jobs]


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
    _taken(jobs)
    return jobs


def _run(job: Job, loaded: Loaded) -> None:
    global _running
    progress = eta.Progress(_size(job, loaded), _addons(job, loaded))
    with _lock:
        _running = job, progress
    try:
        store.write_run(job.folder, store.RunRecord(job=job.id, status=Status.in_progress))
        pipeline.run(job, loaded, progress)
    except Exception as error:
        log.exception("Job %s failed", job.id)
        record = store.read_run(job.folder)
        if record is None or record.status != Status.error:
            _fail(job, str(error), traceback.format_exc())
    else:
        _learn(job, progress.work)
    finally:
        with _lock:
            _running = None
    # After the handler: a failed job's traceback holds its tensors until the handler ends.
    _free_device_memory(loaded.device.device)


def _learn(job: Job, work: int) -> None:
    """Move this machine's rates towards the finished job's (from its run.json); a failure only warns."""
    global _rates
    try:
        record = store.read_run(job.folder)
        if record is None or record.timing is None or record.addons is None or _rates is None:
            return
        outcome = record.addons
        ran = set(outcome.requested) - set(outcome.skipped) - set(outcome.unavailable) - set(outcome.failed)
        learned = eta.learn(_rates, work, record.timing["stages"], ran)
    except Exception:  # an estimate is never worth stopping the runner
        log.warning("Could not update the time estimates from job %s", job.id, exc_info=True)
        return
    with _lock:
        _rates = learned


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
