"""Sliding-window inference: MONAI's window positions, run row by row along Z."""

import logging
import math
from collections.abc import Callable, Iterator, Sequence
from dataclasses import dataclass

import psutil
import torch
import torch.nn.functional as F
from monai.data.utils import dense_patch_slices
from monai.inferers.utils import _get_scan_interval

from holo.devices import GB, Device
from holo.segmentation.engines.nv_segment_ct.model import CHANNELS, VISTA3D, WINDOW, forward
from holo.timing import StageTimer

log = logging.getLogger(__name__)

OVERLAP = 0.25  # the release's automatic mode (0.3 is for point clicks)
MAX_PER_PASS = 4  # windows per forward call
MARGIN_GB = 1.0  # free memory kept spare when choosing windows per pass
SLAB_SLICES = 8  # Z slices per yielded slab: keeps each slab (and its mapping) small

Padding = tuple[tuple[int, int], tuple[int, int], tuple[int, int]]  # (before, after) for X, Y, Z


@dataclass(frozen=True)
class Row:
    """Windows that start at the same Z: run together, then the slab before the next row is final."""

    z_start: int
    windows: list[tuple[slice, slice, slice]]  # X, Y, Z slices in the padded image, in MONAI's order


def pad(image: torch.Tensor) -> tuple[torch.Tensor, Padding]:
    """Pad axes shorter than WINDOW up to it, as sliding_window_inference does (replicate mode).

    Returns the padded image and the padding, which is removed before labels are chosen.
    """
    x, y, z = (_split(max(WINDOW - n, 0)) for n in image.shape[2:])
    padding = (x, y, z)
    if padding == ((0, 0),) * 3:
        return image, padding
    return F.pad(image, [*z, *y, *x], mode="replicate"), padding  # F.pad lists the last axis first


def _split(missing: int) -> tuple[int, int]:
    """Padding before and after: half before, the rest after (MONAI's split)."""
    return missing // 2, missing - missing // 2


def plan_rows(shape: tuple[int, int, int]) -> list[Row]:
    """MONAI's windows for a padded image of this shape, grouped into rows by Z start, in Z order."""
    interval = _get_scan_interval(shape, (WINDOW,) * 3, 3, (OVERLAP,) * 3)
    rows: dict[int, list[tuple[slice, slice, slice]]] = {}
    for window in dense_patch_slices(shape, (WINDOW,) * 3, interval):
        x, y, z = (slice(int(axis.start), int(axis.stop)) for axis in window)  # MONAI gives numpy ints
        rows.setdefault(z.start, []).append((x, y, z))
    return [Row(z_start, windows) for z_start, windows in sorted(rows.items())]


@dataclass(frozen=True)
class Slab:
    """Finished scores for a run of Z slices: no later window can change them."""

    z: slice  # Z range in the unpadded image
    scores: torch.Tensor  # [118, X, Y, dz] (CHANNELS) float32 on the device, averaged over the windows covering it


def per_pass(device: Device, window_gb: float | None) -> int:
    """Windows per forward call. One on CUDA: the scores depend slightly on how many windows run together (2 or 4
    against 1: about 130 voxels of 20 M labelled differently on cream), and free memory would decide that, so the
    labels would change with what else is on the GPU. Costs about 7% of inference there (3.31 → 3.54 s, amos_0004)."""
    return 1 if device.type == "cuda" else windows_per_pass(device.free_gb(), window_gb)


def windows_per_pass(free_gb: float | None, window_gb: float | None) -> int:
    """How many windows fit in free memory minus MARGIN_GB, between 1 and MAX_PER_PASS; 1 when either is unknown."""
    if not free_gb or not window_gb:
        return 1
    usable = free_gb - MARGIN_GB
    windows = math.floor(usable / window_gb)
    return min(max(1, windows), MAX_PER_PASS)


def stream(
    model: VISTA3D,
    image: torch.Tensor,
    padding: Padding,
    rows: list[Row],
    device: Device,
    window_gb: float | None,
    timer: StageTimer,
    progress: Callable[[int, int], None] | None = None,
) -> Iterator[Slab]:
    """Run the rows in Z order on the padded image, yielding each slab as soon as it is final, padding stripped.

    Keeps one row's depth of scores and window counts on the device, or in system RAM when they don't fit there
    (same sums, slower). Each row's work is timed as "inference". `progress` gets (0, windows) before the first window,
    then the windows done after each row but the last, once the device has run them (it queues work ahead). The
    caller reports the end, once it has also mapped the last slabs back.
    """
    X, Y, Z = image.shape[2:]
    (x_before, x_after), (y_before, y_after), (z_before, z_after) = padding
    real_z = Z - z_before - z_after
    with timer("preprocessing"):  # setting up: timed, so the ETA learns it with the rest of the preparing
        # The plan below reads the driver's free memory, which counts PyTorch's cache as used: hand back what
        # preprocessing (or a job before) left cached, so the plan sees all the memory there is.
        device.empty_cache()
        where = buffer_device(len(CHANNELS) * X * Y * WINDOW * 4 / 1024**3, device, window_gb)
        score_buffer = torch.zeros(len(CHANNELS), X, Y, WINDOW, device=where)  # sums over windows
        count_buffer = torch.zeros(X, Y, WINDOW, device=where)  # windows covering each voxel
        n = per_pass(device, window_gb)  # after the buffers, so their memory is counted
    base = 0  # padded Z of the buffers' first slice

    xs, ys = slice(x_before, X - x_after), slice(y_before, Y - y_after)
    total, done = sum(len(row.windows) for row in rows), 0
    report = progress or (lambda done, total: None)
    report(0, total)
    for i, row in enumerate(rows):
        with timer("inference"):
            first = 0
            while first < len(row.windows):
                batch = row.windows[first : first + n]
                try:
                    scores = _forward_windows(model, image, batch, device)
                except torch.OutOfMemoryError:
                    if n == 1:
                        raise
                    scores = None
                if scores is None:  # after the handler: its traceback holds the failed pass's memory until it ends
                    # The driver's free memory overstates what it will hand out (Intel Arc: memory shared with
                    # every other program), so the plan can ask for too many: halve it, rounding up (3 → 2, not 1),
                    # for the rest of the job.
                    n = (n + 1) // 2
                    log.warning("Device out of memory: running %d window(s) per pass", n)
                    device.empty_cache()
                    continue
                for window_scores, (x, y, z) in zip(scores, batch, strict=True):
                    in_buffer = slice(z.start - base, z.stop - base)
                    score_buffer[:, x, y, in_buffer] += window_scores.to(where)  # fp16 on CUDA: added as float32
                    count_buffer[x, y, in_buffer] += 1
                del scores
                first += len(batch)
            device.sync()
        done += len(row.windows)
        if done < total:
            report(done, total)

        # Slices before the next row's start are final: hand them out a few at a time, so no copy of the whole
        # slab is ever made (the buffer is the only large allocation).
        end = rows[i + 1].z_start if i + 1 < len(rows) else Z
        for first in range(base, end, SLAB_SLICES):
            last = min(first + SLAB_SLICES, end)
            low, high = max(first - z_before, 0), min(last - z_before, real_z)  # unpadded Z, padding dropped
            if high <= low:
                continue
            with timer("inference"):
                in_buffer = slice(low + z_before - base, high + z_before - base)
                slab = (score_buffer[:, xs, ys, in_buffer] / count_buffer[xs, ys, in_buffer]).to(device.device)
            yield Slab(z=slice(low, high), scores=slab)

        if i + 1 < len(rows):
            with timer("inference"):
                _shift(score_buffer, end - base)
                _shift(count_buffer, end - base)
            base = end


def _forward_windows(
    model: VISTA3D, image: torch.Tensor, batch: list[tuple[slice, slice, slice]], device: Device
) -> torch.Tensor:
    """The model's scores for these windows of the padded image, in one pass."""
    crops = torch.stack([image[0, :, x, y, z] for x, y, z in batch])  # [n, 1, 128, 128, 128]
    coords: list[Sequence[slice]] = [(slice(0, 1), slice(None), x, y, z) for x, y, z in batch]
    return forward(model, crops, coords, device)


class ScanTooWideError(RuntimeError):
    """The score buffer doesn't fit in this machine's memory (a very wide body)."""


def buffer_device(buffer_gb: float, device: Device, window_gb: float | None) -> torch.device:
    """Where the score buffer goes: the device, unless it and one window don't fit in its free memory; then system
    RAM. On MPS it stays on the device: system RAM is the same memory, so moving it there would save nothing.

    Raises ScanTooWideError when it doesn't fit in RAM (shared memory on MPS) either, instead of running out of memory.
    """
    free = device.free_gb()
    where = device.device
    if device.type != "mps" and free is not None and window_gb is not None and buffer_gb + window_gb + MARGIN_GB > free:
        log.info("Score buffer (%.1f GB) doesn't fit in %.1f GB free on %s: kept in system RAM", buffer_gb, free, where)
        where = torch.device("cpu")
    if where.type in ("cpu", "mps") and buffer_gb + MARGIN_GB > (ram := _free_ram_gb(where)):
        raise ScanTooWideError(
            f"The scan is too wide for this machine: it needs {buffer_gb:.1f} GB of working memory, {ram:.1f} GB is free"
        )
    return where


def _free_ram_gb(where: torch.device) -> float:
    """Memory the buffer can use. On MPS, what Metal still allows this process: macOS compresses and swaps other apps'
    memory, so the system's "available" figure (~6 GB on a 16 GB Mac with apps open) rejects scans that run fine."""
    if where.type == "mps":
        torch.mps.empty_cache()  # the warm-up's cached memory, ~3 GB
        return (torch.mps.recommended_max_memory() - torch.mps.driver_allocated_memory()) / GB
    return psutil.virtual_memory().available / GB


def _shift(buffer: torch.Tensor, done: int) -> None:
    """Move the last WINDOW − done slices (the overlap the next row still adds to) to the front; zero the rest.

    Copied in pieces no longer than `done`, front to back, so source and destination never overlap and no copy of
    the buffer is made.
    """
    kept = WINDOW - done
    for first in range(0, kept, done):
        last = min(first + done, kept)
        buffer[..., first:last] = buffer[..., done + first : done + last]
    buffer[..., kept:] = 0
