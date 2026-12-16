import threading
import time
from collections.abc import Generator
from contextlib import contextmanager
from typing import Any

import psutil

from holo.devices import Device

GB = 1024**3
RAM_INTERVAL = 0.1  # seconds between RAM samples while a stage runs


class StageTimer:
    """Per stage of one job: seconds, peak device memory and peak RAM. `with timer("inference"): ...`.

    Repeated stages add their seconds and keep the highest peaks. Stages don't nest (each resets the device peak). A
    stage that overlapped work done in another thread can also be given what it would have taken alone (`alone`).
    """

    def __init__(self, device: Device | None = None) -> None:
        self.device = device
        self.seconds: dict[str, float] = {}
        self.device_gb: dict[str, float | None] = {}
        self.ram_gb: dict[str, float] = {}
        self.alone: dict[str, float] = {}  # per stage that overlapped others: its seconds had it run alone
        self._process = psutil.Process()

    @contextmanager
    def __call__(self, stage: str) -> Generator[None]:
        if self.device:
            self.device.reset_peak()
        sampler = _RamSampler(self._process)
        start = time.perf_counter()
        try:
            yield
        finally:
            if self.device:
                peak, _ = self.device.peak_gb()  # syncs first, so the time below includes the device's work
                if peak is not None:
                    self.device_gb[stage] = max(peak, self.device_gb.get(stage) or 0.0)
            self.seconds[stage] = self.seconds.get(stage, 0.0) + time.perf_counter() - start
            self.ram_gb[stage] = max(sampler.stop(), self.ram_gb.get(stage, 0.0))

    def report(self) -> dict[str, Any]:
        """For the log and run.json: per stage seconds / device GB / RAM GB, and the job's peaks."""
        kind = self.device.peak_gb()[1] if self.device else None
        return {
            "stages": {
                stage: {
                    "seconds": round(s, 2),
                    "device_gb": self.device_gb.get(stage),
                    "ram_gb": self.ram_gb.get(stage),
                }
                | ({"alone_seconds": round(self.alone[stage], 2)} if stage in self.alone else {})
                for stage, s in self.seconds.items()
            },
            "peak_device_gb": max((g for g in self.device_gb.values() if g is not None), default=None),
            "peak_device_kind": kind,
            "peak_ram_gb": max(self.ram_gb.values(), default=None),
        }


class _RamSampler:
    """The process's highest resident memory (GB) from now until stop(), sampled in a background thread."""

    def __init__(self, process: psutil.Process) -> None:
        self._process = process
        self._peak = self._sample()
        self._done = threading.Event()
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    def _sample(self) -> float:
        return self._process.memory_info().rss / GB

    def _run(self) -> None:
        while not self._done.wait(RAM_INTERVAL):
            self._peak = max(self._peak, self._sample())

    def stop(self) -> float:
        self._done.set()
        self._thread.join()
        return round(max(self._peak, self._sample()), 2)
