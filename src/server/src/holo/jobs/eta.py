"""How long a job will take: rates per unit of work (NV-Segment-CT: model windows), refined live.

A job's work is known from the CT's size at upload (`Engine.work`). Before a job runs, its time is work × this
machine's rates: the device type's defaults until a job finishes here, then what the last jobs measured. While its
inference runs, the engine reports how much is done, so the rest is projected from this job's own pace.
"""

import time
from collections.abc import Collection
from dataclasses import dataclass, field, replace
from typing import Any

MIN_SECONDS = 1.0  # while a job runs it is never "done in 0 s"
LEARN = 0.5  # weight of the last job's rates against the earlier ones (smooths one odd job out)


@dataclass(frozen=True)
class Rates:
    inference: float  # seconds per unit of work
    finishing: float  # seconds per unit of work: writing files, preprocessing, mapping back, meshing
    addons: dict[str, float] = field(default_factory=dict)  # seconds per run, by add-on name


# Per device type, from measured runs (each says which). Meshing and the add-ons' pre- and post-processing run on the CPU, so a
# machine's own rates (learned after its first job) can differ a lot from these.
DEFAULTS: dict[str, Rates] = {
    "cuda": Rates(inference=0.15, finishing=1.0, addons={"kidney": 30.0, "liver": 30.0}),  # Quadro RTX 6000, 3090 Ti
    # Arc 140V: the engine 29-31 s on 18-27 windows, add-ons 84 s and 47 s; finishing not measured (the M4's)
    "xpu": Rates(inference=1.3, finishing=2.0, addons={"kidney": 84.0, "liver": 47.0}),
    "mps": Rates(inference=3.8, finishing=2.0, addons={"kidney": 25.0, "liver": 35.0}),  # Apple M4
    # Apple M4's CPU: 170-350 s per window measured; add-ons not measured (several times the GPUs')
    "cpu": Rates(inference=250.0, finishing=2.0, addons={"kidney": 300.0, "liver": 400.0}),
}


def full(work: int, addons: Collection[str], rates: Rates) -> float:
    """A whole job's seconds, before it starts."""
    return rates.inference * work + _tail(work, addons, rates)


def _tail(work: int, addons: Collection[str], rates: Rates) -> float:
    return rates.finishing * work + sum(rates.addons.get(name, 0.0) for name in addons)


def learn(rates: Rates, work: int, stages: dict[str, Any], ran: Collection[str]) -> Rates:
    """Rates moved towards a finished job's: `stages` is its timing report's, `ran` the add-ons that ran (one skipped
    for a missing organ takes no time, so it teaches nothing)."""
    seconds: dict[str, float] = {stage: value["seconds"] for stage, value in stages.items()}
    addons = {
        stage.removeprefix("add-on "): seconds.pop(stage) for stage in list(seconds) if stage.startswith("add-on ")
    }
    inference = seconds.pop("inference", None)
    if inference is None or work <= 0:
        return rates

    def towards(old: float, new: float) -> float:
        return old + LEARN * (new - old)

    return replace(
        rates,
        inference=towards(rates.inference, inference / work),
        finishing=towards(rates.finishing, sum(seconds.values()) / work),
        addons=rates.addons
        | {name: towards(rates.addons.get(name, addons[name]), addons[name]) for name in ran if name in addons},
    )


class Progress:
    """The running job: the runner thread writes it (through the engine and the pipeline), status requests read it."""

    def __init__(self, work: int, addons: Collection[str]) -> None:
        self.work = work
        self.addons = list(addons)  # still to run (the one running included)
        self.started = time.monotonic()
        self._inference_started: float | None = None
        self._inference_done: float | None = None
        self._fraction = 0.0
        self._addon: tuple[str, float] | None = None  # the add-on running, and when it started
        self._addon_seconds = 0.0  # spent in add-ons that finished

    def inference(self, fraction: float) -> None:
        """Called by the engine: 0 when inference starts, then the fraction of it done."""
        now = time.monotonic()
        if self._inference_started is None:
            self._inference_started = now
        self._fraction = fraction
        if fraction >= 1:
            self._inference_done = now

    def addon_started(self, name: str) -> None:
        self._addon = name, time.monotonic()

    def addon_finished(self, name: str) -> None:
        """Called by the pipeline after an add-on, whatever its outcome (one skipped for a missing organ takes no
        time, but the estimate counted it until now)."""
        if self._addon is not None:
            self._addon_seconds += time.monotonic() - self._addon[1]
        self._addon = None
        if name in self.addons:
            self.addons.remove(name)

    def remaining(self, rates: Rates) -> float:
        now = time.monotonic()
        if self._inference_started is None:  # still preparing
            left = full(self.work, self.addons, rates) - (now - self.started)
        elif self._inference_done is None:
            spent, done = now - self._inference_started, self._fraction
            # This job's own pace once a batch is done; until then, the rate.
            inference = spent * (1 - done) / done if done > 0 else rates.inference * self.work - spent
            left = max(inference, 0.0) + _tail(self.work, self.addons, rates)
        else:
            running = now - self._addon[1] if self._addon else 0.0
            addons = sum(
                max(rates.addons.get(name, 0.0) - (running if self._addon and name == self._addon[0] else 0.0), 0.0)
                for name in self.addons
            )
            finishing = (now - self._inference_done) - self._addon_seconds - running
            left = addons + max(rates.finishing * self.work - finishing, 0.0)
        return max(left, MIN_SECONDS)
