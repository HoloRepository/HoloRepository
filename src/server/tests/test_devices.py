import dataclasses
import time

import pytest
import torch

from holo import devices
from holo.timing import StageTimer


@pytest.mark.parametrize(
    ("available", "expected"),
    [({"cuda", "xpu", "mps"}, "cuda"), ({"xpu", "mps"}, "xpu"), ({"mps"}, "mps"), (set(), "cpu")],
)
def test_detect_follows_the_order(monkeypatch, available, expected):
    monkeypatch.setattr(torch.cuda, "is_available", lambda: "cuda" in available)
    monkeypatch.setattr(torch.xpu, "is_available", lambda: "xpu" in available)
    monkeypatch.setattr(torch.backends.mps, "is_available", lambda: "mps" in available)
    assert devices.detect().type == expected


def test_cpu_device():
    device = devices.setup("cpu")
    assert (device.type, device.precision, device.grid_sample) == ("cpu", None, True)
    assert device.free_gb() is None and device.peak_gb() == (None, "not measured on the CPU")
    assert device.describe()["precision"] == "float32"
    assert devices.PRECISION["cuda"] == devices.PRECISION["mps"] == torch.float16
    assert devices.PRECISION["xpu"] == torch.float16


@pytest.mark.parametrize("kind", ["cuda", "xpu"])
def test_free_memory_counts_pytorchs_cache(monkeypatch, kind):
    """After a job PyTorch keeps freed memory cached: the driver reports it used, but PyTorch reuses it."""
    gpu = dataclasses.replace(devices.setup("cpu"), device=torch.device(kind))
    backend = getattr(torch, kind)
    monkeypatch.setattr(backend, "mem_get_info", lambda _: (2 * devices.GB, 24 * devices.GB))
    monkeypatch.setattr(backend, "memory_reserved", lambda _: 13 * devices.GB)  # model 1 GB + 12 GB cached
    monkeypatch.setattr(backend, "memory_allocated", lambda _: 1 * devices.GB)
    assert gpu.free_gb() == 14.0


def test_grid_sample_check_fails_safely():
    """A device where grid_sample can't run (here: meta tensors can't come back to the CPU) is reported unusable."""
    assert devices._grid_sample_works(torch.device("meta")) is False


def test_stage_timer():
    timer = StageTimer()
    for _ in range(2):
        with timer("inference"):
            time.sleep(0.01)
    with pytest.raises(ValueError), timer("mapping back"):
        raise ValueError
    report = timer.report()
    assert report["stages"]["inference"]["seconds"] >= 0.02  # repeats add up
    assert "mapping back" in report["stages"]  # recorded even when the stage raises
    assert report["peak_ram_gb"] > 0 and report["peak_device_gb"] is None
