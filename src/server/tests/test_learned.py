"""The rates the runner learns, kept in the data folder across restarts, per device."""

import json
import math

import pytest
import torch

from holo import devices
from holo.devices import Device
from holo.jobs import eta, learned, pipeline, runner
from holo.jobs.eta import Rates
from holo.models import SegmentationModel

RATES = Rates(inference=2.0, preparing=0.5, finishing=1.0, addons={"kidney": 30.0})
DEFAULTS = Rates(inference=9.0, preparing=9.0, finishing=9.0, addons={"kidney": 99.0, "liver": 40.0})


@pytest.fixture(autouse=True)
def data(monkeypatch, tmp_path):
    monkeypatch.setenv("HOLO_DATA_DIR", str(tmp_path))
    return tmp_path


def device(name="NVIDIA GeForce RTX 5060", kind="cuda"):
    return Device(torch.device(kind), name, None, None, True)


def test_kept_per_device():
    learned.save(device(), RATES)
    other = Rates(inference=5.0, preparing=1.0, finishing=2.0)
    learned.save(device("Apple M4", "cpu"), other)
    assert learned.load(device(), None) == RATES
    assert learned.load(device("Apple M4", "cpu"), None) == other
    assert learned.load(device("NVIDIA RTX A6000"), None) is None  # another GPU learns its own


def test_an_add_on_not_learned_yet_comes_from_the_defaults():
    learned.save(device(), RATES)
    assert learned.load(device(), DEFAULTS) == Rates(2.0, 0.5, 1.0, addons={"kidney": 30.0, "liver": 40.0})


def test_none_before_anything_is_learned():
    assert learned.load(device(), DEFAULTS) is None


@pytest.mark.parametrize(
    "content",
    [
        "{not json",
        "[]",
        json.dumps({"cuda: NVIDIA GeForce RTX 5060": "rates"}),
        json.dumps({"cuda: NVIDIA GeForce RTX 5060": {"rates": {"inference": 1.0}}}),
        json.dumps({"cuda: NVIDIA GeForce RTX 5060": {"rates": {"speed": 1.0}}}),
    ],
    ids=["broken", "not an object", "not an entry", "missing fields", "unknown field"],
)
def test_an_unreadable_file_or_entry_means_the_defaults(data, content):
    (data / learned.FILE).write_text(content, encoding="utf-8")
    assert learned.load(device(), DEFAULTS) is None


@pytest.mark.parametrize("bad", [-1.0, math.nan, math.inf, "2.0", True])
def test_values_that_are_not_finite_numbers_at_least_zero_are_rejected(data, bad):
    entry = {"rates": {"inference": bad, "preparing": 0.5, "finishing": 1.0}}
    (data / learned.FILE).write_text(json.dumps({learned.key(device()): entry}), encoding="utf-8")
    assert learned.load(device(), None) is None


def test_saving_keeps_no_temporary_files(data):
    learned.save(device(), RATES)
    learned.save(device(), RATES)
    assert [path.name for path in data.iterdir()] == [learned.FILE]


def fresh_runner(monkeypatch, loaded):
    monkeypatch.setattr(runner, "_rates", None)
    monkeypatch.setattr(runner, "_loaded", None)
    monkeypatch.setattr(pipeline, "load", lambda: loaded)


def test_a_restarted_runner_starts_from_what_earlier_runs_learned(monkeypatch):
    loaded = pipeline.Loaded(devices.setup("cpu"), {}, {})
    fresh_runner(monkeypatch, loaded)
    runner._load()
    assert runner._rates == eta.DEFAULTS["cpu"]  # nothing kept yet
    learned.save(loaded.device, RATES)
    fresh_runner(monkeypatch, loaded)
    runner._load()
    assert runner._rates == Rates(2.0, 0.5, 1.0, eta.DEFAULTS["cpu"].addons | {"kidney": 30.0})


def test_what_a_finished_job_teaches_is_saved(monkeypatch, tmp_path):
    loaded = pipeline.Loaded(devices.setup("cpu"), {SegmentationModel.nv_segment_ct: None}, {})
    fresh_runner(monkeypatch, loaded)
    runner._load()
    folder = tmp_path / "job"
    folder.mkdir()
    stages = {
        "inference": {"seconds": 10.0, "ram_gb": 2.0, "device_gb": None},
        "meshing": {"seconds": 5.0, "ram_gb": 3.0, "device_gb": None},
    }
    record = {"job": "j", "status": "done", "timing": {"stages": stages}, "addons": {"requested": []}}
    (folder / "run.json").write_text(json.dumps(record), encoding="utf-8")
    runner._learn(pipeline.Job("j", None, SegmentationModel.nv_segment_ct, (), folder), 10)
    assert runner._rates != eta.DEFAULTS["cpu"]
    assert learned.load(loaded.device, None) == runner._rates


def test_a_failed_save_only_warns(monkeypatch, tmp_path, caplog):
    loaded = pipeline.Loaded(devices.setup("cpu"), {SegmentationModel.nv_segment_ct: None}, {})
    fresh_runner(monkeypatch, loaded)
    runner._load()
    folder = tmp_path / "job"
    folder.mkdir()
    stages = {"inference": {"seconds": 10.0, "ram_gb": 2.0, "device_gb": None}}
    record = {"job": "j", "status": "done", "timing": {"stages": stages}, "addons": {"requested": []}}
    (folder / "run.json").write_text(json.dumps(record), encoding="utf-8")

    def fail(*args):
        raise OSError("disk full")

    monkeypatch.setattr(learned, "save", fail)
    runner._learn(pipeline.Job("j", None, SegmentationModel.nv_segment_ct, (), folder), 10)
    assert runner._rates != eta.DEFAULTS["cpu"]  # learned for this run all the same
    assert "Could not save the rates" in caplog.text
