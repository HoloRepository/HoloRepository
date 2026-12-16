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
# The add-ons on cream's Quadro RTX 6000, in-process (89 TotalSegmentator scans, means rounded up): kidney 2.3 s, liver
# 9.4 s, lung 8.3 s, neck 7.9 s (24.6 s on HaN-Seg's head-and-neck scans, so 12 s), coronary 3.7 s, abdominal 5.9 s, venous
# sinuses 4.3 s. The other devices haven't been measured in-process: their vessel add-ons are scaled from the liver
# add-on's ratio to the GPU's as measured before (TotalSegmentator's own call), which overestimates until the
# machine's first job.
# The structure add-ons: as the vessel add-on whose model they share, run alone (with it, they take only the merge);
# the heart chambers 4.9 s (7.2 s on HaN-Seg), head glands 3.9 s on the 35 TotalSegmentator scans with a skull (12.8 s
# on HaN-Seg's, so 8 s).
_ADDONS_CUDA = {
    "kidney": 3.0, "liver": 10.0, "lung_vessels": 9.0, "neck_vessels": 12.0, "coronary_arteries": 4.0,
    "abdominal_arteries": 6.0, "venous_sinuses": 5.0, "airway_wall": 9.0, "larynx": 12.0, "brain_regions": 5.0,
    "heart_chambers": 5.0, "head_glands": 8.0,
}  # fmt: skip
_VESSELS_BEFORE = {  # the same GPU, TotalSegmentator's own call (the structure add-ons: as their model's vessels)
    "lung_vessels": 35.0, "neck_vessels": 25.0, "coronary_arteries": 25.0, "abdominal_arteries": 20.0,
    "venous_sinuses": 20.0, "airway_wall": 35.0, "larynx": 25.0, "brain_regions": 20.0, "heart_chambers": 25.0,
    "head_glands": 25.0,
}  # fmt: skip


def _vessels(factor: float) -> dict[str, float]:
    return {name: round(seconds * factor) for name, seconds in _VESSELS_BEFORE.items()}


DEFAULTS: dict[str, Rates] = {
    # Quadro RTX 6000, 3090 Ti
    "cuda": Rates(inference=0.15, preparing=0.03, finishing=1.0, addons=_ADDONS_CUDA),
    # Arc 140V: the engine 29-31 s on 18-27 windows, add-ons 84 s and 47 s; preparing and finishing not measured (the
    # M4's)
    "xpu": Rates(
        inference=1.3, preparing=0.03, finishing=1.8, addons={"kidney": 84.0, "liver": 47.0} | _vessels(47 / 30)
    ),
    "mps": Rates(  # Apple M4
        inference=4.0, preparing=0.03, finishing=1.8, addons={"kidney": 25.0, "liver": 35.0} | _vessels(35 / 30)
    ),
    # Apple M4's CPU: 170-350 s per window measured; add-ons not measured (several times the GPUs')
    "cpu": Rates(
        inference=250.0, preparing=0.1, finishing=1.8, addons={"kidney": 300.0, "liver": 400.0} | _vessels(400 / 30)
    ),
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
    # an add-on whose model ran ahead, beside others: what it takes alone, so one run by itself is estimated right
    addons: dict[str, float] = {}
    for stage in [stage for stage in seconds if stage.startswith("add-on ")]:
        taken = seconds.pop(stage)
        addons[stage.removeprefix("add-on ")] = stages[stage].get("alone_seconds", taken)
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


@dataclass(frozen=True)
class _State:
    inference_started: float | None = None
    fraction: float = 0.0  # of inference done
    reported: float = 0.0  # when `fraction` was reported
    inference_done: float | None = None
    addons: tuple[str, ...] = ()  # still to run (the one running included)
    addon: tuple[str, float] | None = None  # the add-on running, and when it started
    addon_seconds: float = 0.0  # spent in add-ons that finished


class Progress:
    """The running job. The runner thread updates it (through the engine and the pipeline) while status requests read
    it from theirs: each update swaps in a whole new state, so a reader never sees one half-made."""

    def __init__(self, work: int, addons: Collection[str]) -> None:
        self.work = work
        self.started = clock()
        self._state = _State(addons=tuple(addons))

    def inference(self, done: int, total: int) -> None:
        """Called by the engine: (0, total) when inference starts, then work done, and (total, total) at its end."""
        now, state = clock(), self._state
        self._state = replace(
            state,
            inference_started=now if state.inference_started is None else state.inference_started,
            fraction=done / total if total else 1.0,
            reported=now,
            inference_done=now if done >= total else None,
        )

    def addon_started(self, name: str) -> None:
        self._state = replace(self._state, addon=(name, clock()))

    def addon_finished(self, name: str) -> None:
        """Called by the pipeline after an add-on, whatever its outcome (one skipped for a missing organ takes no
        time, but the estimate counted it until now)."""
        state = self._state
        self._state = replace(
            state,
            addons=tuple(other for other in state.addons if other != name),
            addon=None,
            addon_seconds=state.addon_seconds + (clock() - state.addon[1] if state.addon else 0.0),
        )

    def remaining(self, rates: Rates) -> float:
        now, state = clock(), self._state
        finishing = rates.finishing * self.work
        if state.inference_started is None:  # still preparing
            left = full(self.work, state.addons, rates) - (now - self.started)
        elif state.inference_done is None:
            spent, fraction = now - state.inference_started, state.fraction
            # This job's own pace once some is done: the whole inference its last report implies, less the time spent
            # (time since that report counts down, rather than stretching the projection). Until then, the rate.
            paced = (state.reported - state.inference_started) / fraction if fraction else rates.inference * self.work
            rest = paced - spent
            left = max(rest, 0.0) + finishing + _addons(state.addons, rates)
        else:
            addon = state.addon
            running = now - addon[1] if addon else 0.0
            left = sum(
                max(rates.addons.get(name, 0.0) - (running if addon and name == addon[0] else 0.0), 0.0)
                for name in state.addons
            )
            since = (now - state.inference_done) - state.addon_seconds - running  # finishing work so far
            left += max(finishing - since, 0.0)
        return max(left, MIN_SECONDS)
