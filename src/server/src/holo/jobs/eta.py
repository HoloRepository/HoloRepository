"""How long a job will take: rates per model window (NV-Segment-CT's unit of work), refined live.

Before a job runs, its size comes from the CT's size at upload (`Engine.work`, an upper bound: the crop to the body
comes later) and its time is size × this machine's rates: the device type's defaults until a job finishes here, then
learned from each finished job. Once inference starts, the engine reports the real window count and how many are done,
so the rest of inference is projected from this job's own pace, and the pipeline reports each add-on as it ends.
"""

import time
from collections.abc import Collection
from dataclasses import dataclass, field, replace
from typing import Any

MIN_SECONDS = 1.0  # while a job runs it is never "done in 0 s"
LEARN = 0.5  # weight of the last job's rates against the earlier ones (smooths one odd job out)
clock = time.monotonic  # replaced in tests


@dataclass(frozen=True)
class Rates:
    inference: float  # seconds per window, mapping back between rows included (it runs inside inference's span)
    finishing: float  # seconds per window for the rest: writing files, preprocessing, post-processing, meshing
    addons: dict[str, float] = field(default_factory=dict)  # seconds per run, by add-on name


# Per device type, from measured runs (each says which). Meshing and the add-ons' pre- and post-processing run on the
# CPU, so a machine's own rates (learned after its first job) can differ a lot from these.
DEFAULTS: dict[str, Rates] = {
    "cuda": Rates(inference=0.15, finishing=1.0, addons={"kidney": 30.0, "liver": 30.0}),  # Quadro RTX 6000, 3090 Ti
    # Arc 140V: the engine 29-31 s on 18-27 windows, add-ons 84 s and 47 s; finishing not measured (the M4's)
    "xpu": Rates(inference=1.3, finishing=2.0, addons={"kidney": 84.0, "liver": 47.0}),
    "mps": Rates(inference=3.8, finishing=2.0, addons={"kidney": 25.0, "liver": 35.0}),  # Apple M4
    # Apple M4's CPU: 170-350 s per window measured; add-ons not measured (several times the GPUs')
    "cpu": Rates(inference=250.0, finishing=2.0, addons={"kidney": 300.0, "liver": 400.0}),
}


def full(windows: int, addons: Collection[str], rates: Rates) -> float:
    """A whole job's seconds, before it starts."""
    return (rates.inference + rates.finishing) * windows + _addons(addons, rates)


def _addons(names: Collection[str], rates: Rates) -> float:
    return sum(rates.addons.get(name, 0.0) for name in names)


def learn(rates: Rates, windows: int, stages: dict[str, Any], ran: Collection[str]) -> Rates:
    """Rates moved towards a finished job's: `windows` is how many inference ran, `stages` the job's timing report's,
    `ran` the add-ons that ran (one skipped for a missing organ takes no time, so it teaches nothing)."""
    seconds: dict[str, float] = {stage: value["seconds"] for stage, value in stages.items()}
    addons = {
        stage.removeprefix("add-on "): seconds.pop(stage) for stage in list(seconds) if stage.startswith("add-on ")
    }
    if "inference" not in seconds or windows <= 0:
        return rates
    inference = seconds.pop("inference") + seconds.pop("mapping back", 0.0)

    def towards(old: float, new: float) -> float:
        return old + LEARN * (new - old)

    return replace(
        rates,
        inference=towards(rates.inference, inference / windows),
        finishing=towards(rates.finishing, sum(seconds.values()) / windows),
        addons=rates.addons
        | {name: towards(rates.addons.get(name, addons[name]), addons[name]) for name in ran if name in addons},
    )


class Progress:
    """The running job. The runner thread writes it (through the engine and the pipeline) while status requests read
    it from theirs: `remaining` reads each field once, so it never sees one half-updated."""

    def __init__(self, work: int, addons: Collection[str]) -> None:
        self.work = work  # from the CT's size: an upper bound for the windows
        self.windows: int | None = None  # the real count, once inference has planned them
        self.addons = tuple(addons)  # still to run (the one running included)
        self.started = clock()
        self._inference: tuple[float, int] | None = None  # when inference started, and windows done
        self._inference_done: float | None = None
        self._addon: tuple[str, float] | None = None  # the add-on running, and when it started
        self._addon_seconds = 0.0  # spent in add-ons that finished

    def inference(self, done: int, total: int) -> None:
        """Called by the engine: (0, total) when inference starts, then the windows done after each batch."""
        now = clock()
        self.windows = total
        self._inference = (self._inference[0] if self._inference else now), done
        if done >= total:
            self._inference_done = now

    def addon_started(self, name: str) -> None:
        self._addon = name, clock()

    def addon_finished(self, name: str) -> None:
        """Called by the pipeline after an add-on, whatever its outcome (one skipped for a missing organ takes no
        time, but the estimate counted it until now)."""
        running = self._addon
        if running is not None:
            self._addon_seconds += clock() - running[1]
        self._addon = None
        self.addons = tuple(other for other in self.addons if other != name)

    def remaining(self, rates: Rates) -> float:
        now = clock()
        windows, inference, inference_done = self.windows or self.work, self._inference, self._inference_done
        addon, addon_seconds, addons = self._addon, self._addon_seconds, self.addons
        if inference is None:  # still preparing
            return max(full(windows, addons, rates) - (now - self.started), MIN_SECONDS)
        prepared = inference[0] - self.started  # preprocessing: part of finishing, already done
        finishing = max(rates.finishing * windows - prepared, 0.0)
        if inference_done is None:
            spent, done = now - inference[0], inference[1]
            # This job's own pace once a batch is done; until then, the rate.
            left = spent * (windows - done) / done if done else rates.inference * windows - spent
            return max(max(left, 0.0) + finishing + _addons(addons, rates), MIN_SECONDS)
        running = now - addon[1] if addon else 0.0
        left = sum(
            max(rates.addons.get(name, 0.0) - (running if addon and name == addon[0] else 0.0), 0.0) for name in addons
        )
        since = (now - inference_done) - addon_seconds - running  # finishing work after inference
        return max(left + max(finishing - since, 0.0), MIN_SECONDS)
