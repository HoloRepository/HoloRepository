"""Job time estimates: a whole job's, learning from a finished one, and a running job's as it goes."""

import pytest

from holo.jobs import eta
from holo.jobs.eta import Progress, Rates

RATES = Rates(inference=2.0, preparing=0.5, finishing=1.0, addons={"kidney": 30.0, "liver": 40.0})


class Clock:
    def __init__(self):
        self.now = 100.0

    def __call__(self):
        return self.now


@pytest.fixture
def clock(monkeypatch):
    clock = Clock()
    monkeypatch.setattr(eta, "clock", clock)
    return clock


def stages(**seconds):
    return {name.replace("_", " "): {"seconds": value} for name, value in seconds.items()}


def test_full_job():
    assert eta.full(10, ["liver"], RATES) == (0.5 + 2.0 + 1.0) * 10 + 40.0


def test_learn_moves_halfway_to_the_finished_job():
    timing = {
        **stages(writing_ct=1.0, preprocessing=4.0, inference=36.0, mapping_back=4.0, meshing=18.0, writing_labels=2.0),
        "add-on liver": {"seconds": 60.0},
    }
    learned = eta.learn(RATES, 10, timing, ran={"liver"})
    # Per unit of work: preparing (1 + 4) / 10, inference with its mapping back (36 + 4) / 10, finishing (18 + 2) / 10.
    assert learned == Rates(inference=3.0, preparing=0.5, finishing=1.5, addons={"kidney": 30.0, "liver": 50.0})


def test_learn_ignores_an_add_on_that_did_not_run():
    """Skipped for a missing organ: its near-zero time is neither its rate nor finishing."""
    timing = {**stages(inference=20.0, meshing=10.0), "add-on kidney": {"seconds": 0.03}}
    learned = eta.learn(RATES, 10, timing, ran=set())
    assert learned.addons == RATES.addons and learned.finishing == 1.0


def test_learn_takes_an_add_on_that_ran_ahead_at_what_it_takes_alone():
    """Its model ran beside others: its stage was mostly the wait for a run nearly done, not what it costs alone."""
    timing = {**stages(inference=20.0), "add-on kidney": {"seconds": 2.0, "alone_seconds": 30.0}}
    learned = eta.learn(RATES, 10, timing, ran={"kidney"})
    assert learned.addons["kidney"] == RATES.addons["kidney"] + 0.5 * (30.0 - RATES.addons["kidney"])
    assert learned.finishing == RATES.finishing + 0.5 * (0.0 - RATES.finishing)  # the stage isn't finishing either


def test_learn_without_inference_keeps_the_rates():
    assert eta.learn(RATES, 10, stages(meshing=10.0), ran=set()) is RATES


def test_before_inference_the_whole_job_less_the_time_spent(clock):
    progress = Progress(10, ["kidney"])
    clock.now += 3
    assert progress.remaining(RATES) == 5 + 20 + 10 + 30 - 3


def test_during_inference_the_rest_comes_from_this_jobs_pace(clock):
    """However long preparing took, it's done; finishing is still all to come."""
    progress = Progress(10, [])
    clock.now += 30  # a slow start: more than preparing's and finishing's estimates together
    progress.inference(0, 6)
    clock.now += 4
    assert progress.remaining(RATES) == (20 - 4) + 10  # nothing done yet: the rate
    progress.inference(2, 6)  # a third in 4 s: 8 s for the rest, whatever the rate (or Engine.work) says
    assert progress.remaining(RATES) == 8 + 10
    clock.now += 3  # before the next report: the time left goes down, not up
    assert progress.remaining(RATES) == 5 + 10


def test_after_inference_finishing_less_its_time_plus_the_add_ons_left(clock):
    progress = Progress(10, ["kidney", "liver"])
    progress.inference(0, 6)
    clock.now += 50
    progress.inference(6, 6)  # the engine's end: its last mapping back included
    clock.now += 4  # post-processing
    assert progress.remaining(RATES) == (10 - 4) + 30 + 40
    progress.addon_started("kidney")
    clock.now += 20
    assert progress.remaining(RATES) == (10 - 4) + (30 - 20) + 40
    progress.addon_finished("kidney")
    progress.addon_started("liver")
    clock.now += 10
    assert progress.remaining(RATES) == (10 - 4) + (40 - 10)


def test_a_skipped_add_on_stops_counting(clock):
    """Skipped for a missing organ: done at once, and none of its time is left."""
    progress = Progress(10, ["liver"])
    progress.inference(0, 6)
    progress.inference(6, 6)
    progress.addon_started("liver")
    progress.addon_finished("liver")
    assert progress.remaining(RATES) == 10


def test_a_late_job_is_never_done_in_zero_seconds(clock):
    progress = Progress(10, [])
    clock.now += 1000
    assert progress.remaining(RATES) == eta.MIN_SECONDS


def test_every_device_type_has_rates_for_every_add_on():
    from holo.devices import PRECISION
    from holo.segmentation.addons import ADDONS

    assert set(eta.DEFAULTS) == set(PRECISION)
    assert all(set(rates.addons) == set(ADDONS) for rates in eta.DEFAULTS.values())
