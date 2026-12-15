"""Run queued jobs one at a time in a worker thread.

The worker loads the engine first (the server answers requests meanwhile), then runs queued jobs one at a time.
If loading fails, the jobs waiting fail with the reason and the next job makes it try again. It also keeps what
`estimate` needs: the jobs waiting, the one running and its progress, and this machine's rates.

Each job runs in a thread of its own, given a time limit from its own estimate (`limit`). A job past it is recorded as
failed and the next one starts; its thread can't be stopped, so it is left to stop itself at its next stage, writing
nothing more (it may hold device memory until then).
"""

import gc
import logging
import math
import queue
import threading
import traceback

import torch

from holo import devices
from holo.jobs import eta, learned, pipeline, store
from holo.jobs.pipeline import Job, Loaded
from holo.models import Status
from holo.settings import job_limit_without_estimate

log = logging.getLogger(__name__)

LIMIT_FACTOR = 3  # a job's time limit: this many times its estimate...
LIMIT_FLOOR = 600.0  # ...and at least this many seconds (a short estimate can be off by minutes: loading, a cold disk)

_STOP = object()
_queue: queue.Queue[Job | object] = queue.Queue()
_thread: threading.Thread | None = None

_lock = threading.Lock()  # for the state below: status requests read it from their own threads
_waiting: list[Job] = []  # queued, in order, until each starts running or fails
_running: tuple[Job, eta.Progress | None] | None = None  # no Progress when its size couldn't be worked out
_sizes: dict[str, int | None] = {}  # per job id: Engine.work, worked out once
_loaded: Loaded | None = None  # the last successful load
_rates: eta.Rates | None = None  # this device's: learned from each job done (kept across restarts), at first the
# device type's defaults. One set for every model: Engine.work counts model windows for all of them.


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


def delete_record(job_id: str) -> Status | None:
    """Prevent deletion until the worker has finished handling the job."""
    with _lock:
        if _running is not None and _running[0].id == job_id:
            return Status.in_progress
        return store.delete_record(job_id)


def estimate(job_id: str) -> tuple[int, int | None] | None:
    """For a job waiting or running: how many jobs run before it, and the seconds until it is done (None until the
    engine has loaded, or when it can't be worked out). None for any other job."""
    with _lock:
        running, waiting, loaded, rates = _running, list(_waiting), _loaded, _rates
    if running is not None and running[0].id == job_id:
        before: list[Job] = []
        ahead = 0
    else:
        position = next((i for i, job in enumerate(waiting) if job.id == job_id), None)
        if position is None:
            return None
        before = waiting[: position + 1]
        ahead = position + (running is not None)
    try:
        seconds = _seconds(running, before, loaded, rates)
    except Exception:  # an estimate never fails a status request
        log.warning("Could not estimate job %s", job_id, exc_info=True)
        seconds = None
    return ahead, None if seconds is None else math.ceil(seconds)


def _seconds(
    running: tuple[Job, eta.Progress | None] | None, waiting: list[Job], loaded: Loaded | None, rates: eta.Rates | None
) -> float | None:
    """The running job's time left plus the waiting jobs' whole times; None when any of them is unknown."""
    if loaded is None or rates is None or (running is not None and running[1] is None):
        return None
    seconds = running[1].remaining(rates) if running and running[1] else 0.0
    for job in waiting:
        if (size := _size(job, loaded)) is None:
            return None
        seconds += eta.full(size, _addons(job, loaded), rates)
    return seconds


def _size(job: Job, loaded: Loaded) -> int | None:
    """Engine.work for the job, worked out once; None (and a warning) if it raises. Kept only while the job waits or
    runs: a status request working from an older snapshot doesn't bring back a finished job's."""
    with _lock:
        if job.id in _sizes:
            return _sizes[job.id]
    try:
        size = loaded.engines[job.model].work(job.ct)
    except Exception:
        log.warning("Could not work out the size of job %s for its estimate", job.id, exc_info=True)
        size = None
    with _lock:
        if any(other.id == job.id for other in _waiting) or (_running is not None and _running[0].id == job.id):
            _sizes[job.id] = size
    return size


def _addons(job: Job, loaded: Loaded) -> list[str]:
    """The requested add-ons that are ready (the others are not run)."""
    return [name for name in job.addons if name in loaded.addons]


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
        failed = ([job] if job else []) + _drain()
        _done_with(failed)
        for each in failed:
            _fail(each, msg)
    # After the handler, as in _run: the warm-up's cache, or what a failed load had loaded before it raised.
    _free_device_memory(loaded.device.device if loaded else None)
    if loaded is not None:
        global _loaded, _rates
        defaults = eta.DEFAULTS.get(loaded.device.type)  # none for a new device type: no estimates until one is done
        kept = _kept(loaded, defaults)
        with _lock:
            _loaded = loaded
            _rates = _rates or kept or defaults  # after a failed load, what this run has learned stays
    return loaded


def _kept(loaded: Loaded, defaults: eta.Rates | None) -> eta.Rates | None:
    """The rates earlier runs learned on this device."""
    try:
        return learned.load(loaded.device, defaults)
    except Exception:  # never stop the runner over it
        log.warning("Could not read the rates earlier runs learned", exc_info=True)
        return None


def _done_with(jobs: list[Job]) -> None:
    """Jobs that failed before running: no longer waiting."""
    ids = {job.id for job in jobs}
    with _lock:
        _waiting[:] = [job for job in _waiting if job.id not in ids]
        for job_id in ids:
            _sizes.pop(job_id, None)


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


def limit(size: int | None, addons: list[str], rates: eta.Rates | None) -> float:
    """A job's time limit in seconds: LIMIT_FACTOR times its estimate, at least LIMIT_FLOOR; without an estimate,
    $HOLO_JOB_LIMIT_WITHOUT_ESTIMATE_MIN."""
    if size is None or rates is None:
        return job_limit_without_estimate()
    return max(LIMIT_FLOOR, LIMIT_FACTOR * eta.full(size, addons, rates))


def _run(job: Job, loaded: Loaded) -> None:
    global _running
    size = _size(job, loaded)
    progress = eta.Progress(size, _addons(job, loaded)) if size is not None else None
    with _lock:  # waiting until now: a status request always finds it in one or the other
        _waiting[:] = [other for other in _waiting if other.id != job.id]
        _running = job, progress
        rates = _rates
    seconds = limit(size, _addons(job, loaded), rates)
    done = threading.Event()

    def attempt() -> None:
        try:
            store.write_run(job.folder, store.RunRecord(job=job.id, status=Status.in_progress))
            pipeline.run(job, loaded, progress)
            done.set()
        except Exception as error:
            if job.abandoned.is_set():
                log.info("Job %s stopped after its time limit", job.id)
                return
            log.exception("Job %s failed", job.id)
            record = store.read_run(job.folder)
            if record is None or record.status != Status.error:
                _fail(job, str(error), traceback.format_exc())

    worker = threading.Thread(target=attempt, name=f"job-{job.id[:8]}", daemon=True)
    worker.start()
    worker.join(seconds)
    if worker.is_alive():
        with job.record_lock:
            job.abandoned.set()
            minutes = max(1, round(seconds / 60))
            log.error("Job %s passed its time limit of %d min; starting the next job", job.id, minutes)
            _fail(
                job,
                f"The job took longer than its time limit of {minutes} minute{'s' * (minutes > 1)} and was stopped.",
            )
    _finished(job)
    if done.is_set() and progress is not None:  # after: the status says done, so the jobs behind no longer wait for it
        _learn(job, progress.work)
    # After the handler: a failed job's traceback holds its tensors until the handler ends.
    _free_device_memory(loaded.device.device)


def _finished(job: Job) -> None:
    global _running
    with _lock:
        _running = None
        _sizes.pop(job.id, None)


def _learn(job: Job, work: int) -> None:
    """Move this device's rates towards the finished job's (from its run.json) and keep them for the next run; a
    failure only warns."""
    global _rates
    try:
        record = store.read_run(job.folder)
        if record is None or record.timing is None or record.addons is None or _rates is None or _loaded is None:
            return
        outcome = record.addons
        ran = set(outcome.requested) - set(outcome.skipped) - set(outcome.unavailable) - set(outcome.failed)
        rates = eta.learn(_rates, work, record.timing["stages"], ran)
    except Exception:  # an estimate is never worth stopping the runner
        log.warning("Could not update the time estimates from job %s", job.id, exc_info=True)
        return
    with _lock:
        _rates = rates
    try:
        learned.save(_loaded.device, rates)
    except Exception:  # kept for the next run only: this run goes on
        log.warning("Could not save the rates job %s taught", job.id, exc_info=True)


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
