"""Sliding-window inference: MONAI's window positions, run row by row along Z."""

import math
from collections.abc import Iterator, Sequence
from dataclasses import dataclass

import torch
import torch.nn.functional as F
from monai.data.utils import dense_patch_slices
from monai.inferers.utils import _get_scan_interval

from segmentation.devices import Device
from segmentation.engines.nv_segment_ct.model import EVERYTHING, VISTA3D, WINDOW, forward
from segmentation.timing import StageTimer

OVERLAP = 0.25  # the release's automatic mode (0.3 is for point clicks)
MAX_PER_PASS = 4  # windows per forward call
MARGIN_GB = 1.0  # free memory kept spare when choosing windows per pass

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
    scores: torch.Tensor  # [117, X, Y, dz] float32 on the device, averaged over the windows covering each voxel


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
) -> Iterator[Slab]:
    """Run the rows in Z order on the padded image, yielding each slab as soon as it is final, padding stripped.

    Keeps one row's depth of scores and window counts on the device. Each row's work is timed as "inference".
    """
    X, Y, Z = image.shape[2:]
    (x_before, x_after), (y_before, y_after), (z_before, z_after) = padding
    real_z = Z - z_before - z_after
    score_buffer = torch.zeros(len(EVERYTHING), X, Y, WINDOW, device=device.device)  # sums over windows
    count_buffer = torch.zeros(X, Y, WINDOW, device=device.device)  # windows covering each voxel
    base = 0  # padded Z of the buffers' first slice
    n = windows_per_pass(device.free_gb(), window_gb)  # after the buffers, so their memory is counted

    for i, row in enumerate(rows):
        with timer("inference"):
            for first in range(0, len(row.windows), n):
                batch = row.windows[first : first + n]
                crops = torch.stack([image[0, :, x, y, z] for x, y, z in batch])  # [n, 1, 128, 128, 128]
                coords: list[Sequence[slice]] = [(slice(0, 1), slice(None), x, y, z) for x, y, z in batch]
                scores = forward(model, crops, coords, device)
                for window_scores, (x, y, z) in zip(scores, batch, strict=True):
                    in_buffer = slice(z.start - base, z.stop - base)
                    score_buffer[:, x, y, in_buffer] += window_scores.float()  # fp16 under CUDA autocast
                    count_buffer[x, y, in_buffer] += 1
                del crops, scores

            # Slices before the next row's start are final.
            end = rows[i + 1].z_start if i + 1 < len(rows) else Z
            done = end - base
            xs, ys = slice(x_before, X - x_after), slice(y_before, Y - y_after)
            slab = score_buffer[:, xs, ys, :done] / count_buffer[xs, ys, :done]  # a new tensor, safe to yield
            low, high = max(base - z_before, 0), min(end - z_before, real_z)  # unpadded Z, padding dropped
            slab = slab[..., low - (base - z_before) : high - (base - z_before)]

            # Keep the overlap the next row still adds to; clear the rest.
            kept = WINDOW - done
            score_buffer[..., :kept] = score_buffer[..., done:].clone()
            score_buffer[..., kept:] = 0
            count_buffer[..., :kept] = count_buffer[..., done:].clone()
            count_buffer[..., kept:] = 0
            base = end
            device.sync()
        if high > low:
            yield Slab(z=slice(low, high), scores=slab)
