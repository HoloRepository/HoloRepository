"""Job time estimates: a whole job's, learning from a finished one, and a running job's as it goes."""

import pytest

from holo.jobs import eta
from holo.jobs.eta import Progress, Rates

RATES = Rates(inference=2.0, finishing=1.0, addons={"kidney": 30.0, "liver": 40.0})


class Clock:
    def __init__(self):
        self.now = 100.0

    def __call__(self):
        return self.now


@pytest.fixture
def clock(monkeypatch):
    clock = Clock()
    monkeypatch.setattr(eta.time, "monotonic", clock)
    return clock


def stages(**seconds):
    return {name.replace("_", " "): {"seconds": value} for name, value in seconds.items()}


def test_full_job():
    assert eta.full(10, ["liver"], RATES) == 2.0 * 10 + 1.0 * 10 + 40.0


def test_learn_moves_halfway_to_the_finished_job():
    timing = {**stages(inference=40.0, preprocessing=2.0, meshing=18.0), "add-on liver": {"seconds": 60.0}}
    learned = eta.learn(RATES, 10, timing, ran={"liver"})
    assert learned == Rates(inference=3.0, finishing=1.5, addons={"kidney": 30.0, "liver": 50.0})


def test_learn_ignores_an_add_on_that_did_not_run():
    """Skipped for a missing organ: its near-zero time is neither its rate nor finishing."""
    timing = {**stages(inference=20.0, meshing=10.0), "add-on kidney": {"seconds": 0.03}}
    learned = eta.learn(RATES, 10, timing, ran=set())
    assert learned.addons == RATES.addons and learned.finishing == 1.0


def test_learn_without_inference_keeps_the_rates():
    assert eta.learn(RATES, 10, stages(meshing=10.0), ran=set()) is RATES


def test_before_inference_the_whole_job_less_the_time_spent(clock):
    progress = Progress(10, ["kidney"])
    clock.now += 5
    assert progress.remaining(RATES) == 20 + 10 + 30 - 5


def test_during_inference_the_rest_comes_from_this_jobs_pace(clock):
    progress = Progress(10, [])
    progress.inference(0.0)
    clock.now += 4
    assert progress.remaining(RATES) == 20 - 4 + 10  # no batch done yet: the rate
    progress.inference(0.25)  # a quarter in 4 s: 12 s to go, whatever the rate says
    assert progress.remaining(RATES) == 12 + 10


def test_after_inference_finishing_less_its_time_plus_the_add_ons_left(clock):
    progress = Progress(10, ["kidney", "liver"])
    progress.inference(0.0)
    clock.now += 50
    progress.inference(1.0)
    clock.now += 4  # mapping back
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
    progress.inference(0.0)
    progress.inference(1.0)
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
