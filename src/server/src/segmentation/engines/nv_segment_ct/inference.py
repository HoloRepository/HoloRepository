"""Sliding-window inference: MONAI's window positions, run row by row along Z."""

from dataclasses import dataclass

import torch
import torch.nn.functional as F
from monai.data.utils import dense_patch_slices
from monai.inferers.utils import _get_scan_interval

from segmentation.engines.nv_segment_ct.model import WINDOW

OVERLAP = 0.25  # the release's automatic mode (0.3 is for point clicks)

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
