"""The compute device: detected once at startup (CUDA → XPU → MPS → CPU), shared by the engine and the add-ons.

No override setting (decided 2026-11-28): the server always detects; tools pass their own `--device` to `setup`.
"""

import ctypes
import logging
import os
import platform
import subprocess
import sys
from dataclasses import dataclass

import torch
import torch.nn.functional as F

log = logging.getLogger(__name__)

GB = 1024**3
ORDER = ("cuda", "xpu", "mps")  # the CPU when none of these is available
# Autocast dtype per device type; None = plain fp32, no autocast. XPU and MPS stay fp32 until step 4 decides.
PRECISION: dict[str, torch.dtype | None] = {"cuda": torch.float16, "xpu": None, "mps": None, "cpu": None}


@dataclass(frozen=True)
class Device:
    """One device and how to use it. Build with `setup`; per job: reset_peak → work → peak_gb."""

    device: torch.device
    name: str
    total_gb: float | None
    precision: torch.dtype | None
    grid_sample: bool  # 3D grid_sample usable here; if not, resampling runs on the CPU (step 3.3)

    @property
    def type(self) -> str:
        """"cuda", "xpu", "mps" or "cpu": also the device_type torch.autocast expects."""
        return self.device.type

    def free_gb(self) -> float | None:
        """Free memory now (read it after the model is loaded). None on the CPU."""
        if self.type in ("cuda", "xpu"):
            free, _ = getattr(torch, self.type).mem_get_info(self.device)
            return round(free / GB, 2)
        if self.type == "mps":
            return round((torch.mps.recommended_max_memory() - torch.mps.driver_allocated_memory()) / GB, 2)
        return None

    def sync(self) -> None:
        """Wait for queued device work; call before reading times or peaks."""
        if self.type != "cpu":
            getattr(torch, self.type).synchronize()

    def reset_peak(self) -> None:
        if self.type in ("cuda", "xpu"):
            getattr(torch, self.type).reset_peak_memory_stats(self.device)
        elif self.type == "mps":
            torch.mps.empty_cache()

    def peak_gb(self) -> tuple[float | None, str]:
        """Peak device memory since reset_peak, with a label saying what kind of figure it is."""
        self.sync()
        if self.type in ("cuda", "xpu"):
            return round(getattr(torch, self.type).max_memory_reserved(self.device) / GB, 2), "peak reserved"
        if self.type == "mps":  # no peak counter on MPS (decided 2026-11-28)
            return round(torch.mps.driver_allocated_memory() / GB, 2), "in use after the job, not a true peak"
        return None, "not measured on the CPU"

    def describe(self) -> dict:
        """For the job's run.json."""
        return {
            "device": str(self.device),
            "name": self.name,
            "total_gb": self.total_gb,
            "precision": str(self.precision).removeprefix("torch.") if self.precision else "float32",
            "grid_sample": self.grid_sample,
        }


def detect() -> torch.device:
    """The first available device in the plan's order."""
    for kind in ORDER:
        backend = torch.backends.mps if kind == "mps" else getattr(torch, kind, None)  # torch.xpu may be missing
        if backend is not None and backend.is_available():
            return torch.device(kind)
    return torch.device("cpu")


def setup(device: torch.device | str | None = None) -> Device:
    """Describe the given device, or the detected one, and log it once."""
    device = torch.device(device) if device is not None else detect()
    name, total = _name_and_total(device)
    result = Device(device, name, total, PRECISION[device.type], _grid_sample_works(device))
    log.info(
        "Device %s (%s), %s GB total, %s GB free, precision %s, grid_sample %s",
        device, name, total, result.free_gb(), result.describe()["precision"], "yes" if result.grid_sample else "no",
    )  # fmt: skip
    if device.type == "cpu":
        log.warning("Running on the CPU: segmentation will be slow")
    return result


def _name_and_total(device: torch.device) -> tuple[str, float | None]:
    if device.type in ("cuda", "xpu"):
        props = getattr(torch, device.type).get_device_properties(device)
        return props.name, round(props.total_memory / GB, 2)
    if device.type == "mps":  # memory shared with system RAM; this is what Metal lets one process use
        return _cpu_name(), round(torch.mps.recommended_max_memory() / GB, 2)
    return _cpu_name(), _system_ram_gb()


def _cpu_name() -> str:
    if sys.platform == "darwin":  # e.g. "Apple M4"; platform.processor() only says "arm"
        out = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True, check=False)
        if out.stdout.strip():
            return out.stdout.strip()
    return platform.processor() or platform.machine()


def _system_ram_gb() -> float | None:
    if sys.platform == "win32":

        class Status(ctypes.Structure):
            _fields_ = [("length", ctypes.c_ulong), ("load", ctypes.c_ulong), ("total", ctypes.c_ulonglong)] + [
                (name, ctypes.c_ulonglong) for name in ("avail", "page", "avail_page", "virt", "avail_virt", "ext")
            ]

        status = Status(length=ctypes.sizeof(Status))
        ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status))
        return round(status.total / GB, 1)
    try:
        return round(os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES") / GB, 1)
    except (ValueError, OSError, AttributeError):
        return None


def _grid_sample_works(device: torch.device) -> bool:
    """A tiny float32 3D grid_sample on the device matches the CPU (points outside the volume included)."""
    if device.type == "cpu":
        return True
    gen = torch.Generator().manual_seed(0)
    image = torch.rand(1, 2, 10, 9, 8, generator=gen)
    grid = torch.rand(1, 6, 5, 4, 3, generator=gen) * 2.2 - 1.1  # some points outside, to exercise border padding

    def sample(img: torch.Tensor, grd: torch.Tensor) -> torch.Tensor:
        return F.grid_sample(img, grd, mode="bilinear", padding_mode="border", align_corners=False)

    try:
        diff = (sample(image.to(device), grid.to(device)).cpu() - sample(image, grid)).abs().max().item()
    except RuntimeError as error:  # an unsupported op (NotImplementedError is a RuntimeError) or a driver error
        log.warning("3D grid_sample fails on %s (%s); resampling will run on the CPU", device, error)
        return False
    if diff > 1e-4:
        log.warning("3D grid_sample on %s differs from the CPU by %.2g; resampling will run on the CPU", device, diff)
        return False
    return True
