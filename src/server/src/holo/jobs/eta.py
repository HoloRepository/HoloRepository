"""How long a job will take: rates per unit of the engine's work (NV-Segment-CT: model windows), refined live.

A job's work comes from the CT's size at upload (`Engine.work`), and its time is work × this machine's rates: the
device type's defaults until a job finishes here, then learned from each finished job. Once inference starts, the
engine reports how much of it is done, so the rest of inference is projected from this job's own pace; the pipeline
reports each add-on as it ends.
"""

import time
from collections.abc import Collection
from dataclasses import dataclass, field, replace
from typing import Any

MIN_SECONDS = 1.0  # while a job runs it is never "done in 0 s"
LEARN = 0.5  # weight of the last job's rates against the earlier ones (smooths one odd job out)
clock = time.monotonic  # replaced in tests

# The pipeline's and the engine's stages (StageTimer names), by which rate covers them; the rest is finishing.
PREPARING = ("writing ct", "preprocessing")  # before inference
INFERENCE = ("inference", "mapping back")  # mapping back runs between inference's rows


@dataclass(frozen=True)
class Rates:
    """Seconds per unit of work, except the add-ons' (seconds per run)."""

    inference: float
    preparing: float  # before inference
    finishing: float  # after it: post-processing, writing labels, meshing
    addons: dict[str, float] = field(default_factory=dict)


# Per device type, from measured runs (each says which). Meshing and the add-ons' pre- and post-processing run on the
# CPU, so a machine's own rates (learned after its first job) can differ a lot from these.
DEFAULTS: dict[str, Rates] = {
    # Quadro RTX 6000, 3090 Ti
    "cuda": Rates(inference=0.15, preparing=0.03, finishing=1.0, addons={"kidney": 30.0, "liver": 30.0}),
    # Arc 140V: the engine 29-31 s on 18-27 windows, add-ons 84 s and 47 s; preparing and finishing not measured (the
    # M4's)
    "xpu": Rates(inference=1.3, preparing=0.03, finishing=1.8, addons={"kidney": 84.0, "liver": 47.0}),
    "mps": Rates(inference=4.0, preparing=0.03, finishing=1.8, addons={"kidney": 25.0, "liver": 35.0}),  # Apple M4
    # Apple M4's CPU: 170-350 s per window measured; add-ons not measured (several times the GPUs')
    "cpu": Rates(inference=250.0, preparing=0.1, finishing=1.8, addons={"kidney": 300.0, "liver": 400.0}),
}


def full(work: int, addons: Collection[str], rates: Rates) -> float:
    """A whole job's seconds, before it starts."""
    return (rates.preparing + rates.inference + rates.finishing) * work + _addons(addons, rates)


def _addons(names: Collection[str], rates: Rates) -> float:
    return sum(rates.addons.get(name, 0.0) for name in names)


def learn(rates: Rates, work: int, stages: dict[str, Any], ran: Collection[str]) -> Rates:
    """Rates moved towards a finished job's: `stages` is its timing report's, `ran` the add-ons that ran (one skipped
    for a missing organ takes no time, so it teaches nothing)."""
    seconds: dict[str, float] = {stage: value["seconds"] for stage, value in stages.items()}
    addons = {
        stage.removeprefix("add-on "): seconds.pop(stage) for stage in list(seconds) if stage.startswith("add-on ")
    }
    if "inference" not in seconds or work <= 0:
        return rates
    inference = sum(seconds.pop(stage, 0.0) for stage in INFERENCE)
    preparing = sum(seconds.pop(stage, 0.0) for stage in PREPARING)

    def towards(old: float, new: float) -> float:
        return old + LEARN * (new - old)

    return replace(
        rates,
        inference=towards(rates.inference, inference / work),
        preparing=towards(rates.preparing, preparing / work),
        finishing=towards(rates.finishing, sum(seconds.values()) / work),
        addons=rates.addons
        | {name: towards(rates.addons.get(name, addons[name]), addons[name]) for name in ran if name in addons},
    )


class Progress:
    """The running job. The runner thread writes it (through the engine and the pipeline) while status requests read
    it from theirs: `remaining` reads each field once, so it never sees one half-updated."""

    def __init__(self, work: int, addons: Collection[str]) -> None:
        self.work = work
        self.addons = tuple(addons)  # still to run (the one running included)
        self.started = clock()
        self._inference: tuple[float, float] | None = None  # when inference started, and the fraction done
        self._inference_done: float | None = None
        self._addon: tuple[str, float] | None = None  # the add-on running, and when it started
        self._addon_seconds = 0.0  # spent in add-ons that finished

    def inference(self, done: int, total: int) -> None:
        """Called by the engine: (0, total) when inference starts, then work done, and (total, total) at its end."""
        now = clock()
        self._inference = (self._inference[0] if self._inference else now), done / total if total else 1.0
        if done >= total:
            self._inference_done = now

    def addon_started(self, name: str) -> None:
        self._addon = name, clock()

    def addon_finished(self, name: str) -> None:
        """Called by the pipeline after an add-on, whatever its outcome (one skipped for a missing organ takes no
        time, but the estimate counted it until now)."""
        running = self._addon
        self.addons = tuple(other for other in self.addons if other != name)
        if running is not None:
            self._addon_seconds += clock() - running[1]
        self._addon = None

    def remaining(self, rates: Rates) -> float:
        now = clock()
        inference, inference_done = self._inference, self._inference_done
        addon, addon_seconds, addons = self._addon, self._addon_seconds, self.addons
        finishing = rates.finishing * self.work
        if inference is None:  # still preparing
            left = full(self.work, addons, rates) - (now - self.started)
        elif inference_done is None:
            spent, fraction = now - inference[0], inference[1]
            # This job's own pace once some is done; until then, the rate.
            rest = spent * (1 - fraction) / fraction if fraction else rates.inference * self.work - spent
            left = max(rest, 0.0) + finishing + _addons(addons, rates)
        else:
            running = now - addon[1] if addon else 0.0
            left = sum(
                max(rates.addons.get(name, 0.0) - (running if addon and name == addon[0] else 0.0), 0.0)
                for name in addons
            )
            since = (now - inference_done) - addon_seconds - running  # finishing work so far
            left += max(finishing - since, 0.0)
        return max(left, MIN_SECONDS)
