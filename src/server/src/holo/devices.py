"""The compute device, detected once at startup (CUDA → XPU → MPS → CPU) and shared by the engine and add-ons."""

import ctypes
import logging
import os
import platform
import subprocess
import sys
from dataclasses import dataclass
from typing import Any

import psutil
import torch
import torch.nn.functional as F

log = logging.getLogger(__name__)

GB = 1024**3
ORDER = ("cuda", "xpu", "mps")  # else the CPU
# Autocast dtype per device type; None = plain fp32. Reduced precision only where it agrees with the reference as well
# as fp32 (measured on an Apple M4 and an Arc 140V).
PRECISION: dict[str, torch.dtype | None] = {
    "cuda": torch.float16,
    "xpu": torch.float16,
    "mps": torch.float16,
    "cpu": None,
}


@dataclass(frozen=True)
class Device:
    """A device and how to use it. Per job: reset_peak → work → peak_gb."""

    device: torch.device
    name: str
    total_gb: float | None
    precision: torch.dtype | None
    grid_sample: bool  # False: resample on the CPU instead

    @property
    def type(self) -> str:
        """ "cuda", "xpu", "mps" or "cpu", as torch.autocast expects."""
        return self.device.type

    def free_gb(self) -> float | None:
        """Free memory now; None on the CPU."""
        if self.type in ("cuda", "xpu"):
            free, _ = getattr(torch, self.type).mem_get_info(self.device)
            return round(free / GB, 2)
        if self.type == "mps":  # unified memory: what Metal allows, but no more than the system has free
            metal = torch.mps.recommended_max_memory() - torch.mps.driver_allocated_memory()
            return round(min(metal, psutil.virtual_memory().available) / GB, 2)
        return None

    def used_gb(self) -> float | None:
        """Memory in use now (reserved on CUDA / XPU, the driver's on MPS); None on the CPU."""
        if self.type in ("cuda", "xpu"):
            return round(getattr(torch, self.type).memory_reserved(self.device) / GB, 2)
        if self.type == "mps":
            return round(torch.mps.driver_allocated_memory() / GB, 2)
        return None

    def sync(self) -> None:
        """Wait for queued device work, so times and peaks are complete."""
        if self.type != "cpu":
            getattr(torch, self.type).synchronize()

    def empty_cache(self) -> None:
        """Hand memory PyTorch keeps cached back to the device (on a Mac, to the system). Called mid-job (before a
        scan's plan, before an add-on), so a failure only warns: the job carries on with the cache as it is."""
        try:
            empty_cache_on(self.device)
        except Exception:
            log.warning("Could not free the device's cached memory", exc_info=True)

    def reset_peak(self) -> None:
        if self.type in ("cuda", "xpu"):
            getattr(torch, self.type).reset_peak_memory_stats(self.device)
        elif self.type == "mps":
            torch.mps.empty_cache()

    def peak_gb(self) -> tuple[float | None, str]:
        """Peak memory since reset_peak, and what kind of figure it is."""
        self.sync()
        if self.type in ("cuda", "xpu"):
            return round(getattr(torch, self.type).max_memory_reserved(self.device) / GB, 2), "peak reserved"
        if self.type == "mps":  # MPS has no peak counter
            return round(torch.mps.driver_allocated_memory() / GB, 2), "in use after the job, not a true peak"
        return None, "not measured on the CPU"

    def describe(self) -> dict[str, Any]:
        """For the job's run.json."""
        return {
            "device": str(self.device),
            "name": self.name,
            "total_gb": self.total_gb,
            "precision": str(self.precision).removeprefix("torch.") if self.precision else "float32",
            "grid_sample": self.grid_sample,
        }


def empty_cache_on(device: torch.device) -> None:
    """Hand back the memory PyTorch keeps cached for `device`'s type (nothing on the CPU). Only unused blocks go: a
    block that still holds part of a live tensor stays, so the driver keeps counting it as used."""
    if device.type != "cpu":
        getattr(torch, device.type).empty_cache()


def detect() -> torch.device:
    """The first available device in ORDER, else the CPU."""
    for kind in ORDER:
        backend = torch.backends.mps if kind == "mps" else getattr(torch, kind, None)  # some builds lack torch.xpu
        if backend is not None and backend.is_available():
            return torch.device(kind)
    return torch.device("cpu")


def setup(device: torch.device | str | None = None) -> Device:
    """Describe and log the given device (a tool's --device) or the detected one."""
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
    if device.type == "mps":  # shared RAM: what Metal allows one process
        return _cpu_name(), round(torch.mps.recommended_max_memory() / GB, 2)
    return _cpu_name(), _system_ram_gb()


def _cpu_name() -> str:
    if sys.platform == "darwin":  # "Apple M4"; platform.processor() only says "arm"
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
    except ValueError, OSError, AttributeError:
        return None


def _grid_sample_works(device: torch.device) -> bool:
    """Whether a tiny float32 3D grid_sample on the device matches the CPU's."""
    if device.type == "cpu":
        return True
    gen = torch.Generator().manual_seed(0)
    image = torch.rand(1, 2, 10, 9, 8, generator=gen)
    grid = torch.rand(1, 6, 5, 4, 3, generator=gen) * 2.2 - 1.1  # some points outside: tests border padding

    def sample(img: torch.Tensor, grd: torch.Tensor) -> torch.Tensor:
        return F.grid_sample(img, grd, mode="bilinear", padding_mode="border", align_corners=False)

    try:
        diff = (sample(image.to(device), grid.to(device)).cpu() - sample(image, grid)).abs().max().item()
    except RuntimeError as error:  # unsupported op or driver error
        log.warning("3D grid_sample fails on %s (%s); resampling will run on the CPU", device, error)
        return False
    if diff > 1e-4:
        log.warning("3D grid_sample on %s differs from the CPU by %.2g; resampling will run on the CPU", device, diff)
        return False
    return True
