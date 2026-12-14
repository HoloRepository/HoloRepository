"""DICOM slices onto a regular grid: a gantry tilt straightened, missing slices filled, multi-frame files read.

A series is a stack of 2D slices, each with its own position. An image needs them evenly spaced and stacked straight
along the slice normal. When a tilt (or any sideways offset) shears the stack, each slice is shifted back in its own
plane (as dcm2niix does), onto a grid grown to hold every slice's pixels (dcm2niix crops them: decided 2026-12-14);
when slices are missing or unevenly spaced, the image is resampled at the series' usual spacing with linear
interpolation, up to MAX_MISSING slices in a row (a bigger hole would be drawn anatomy). Decided 2026-12-12.
"""

import math
from collections.abc import Callable, Sequence
from dataclasses import dataclass

import numpy as np
import pydicom
import SimpleITK as sitk
from scipy import ndimage

TOLERANCE = 0.01  # fraction of the slice spacing taken as even, or as straight
MAX_MISSING = 3  # slices in a row that may be filled
AIR = -1024.0  # HU, where a straightened slice has no data


class SliceError(ValueError):
    """The slices can't be put on a regular grid; the message is shown to the client."""


@dataclass(frozen=True)
class Stack:
    """Slices in any order: pixels per slice (HU), where each slice's first pixel is, and the shared in-plane
    geometry."""

    count: int
    pixels: Callable[[int], np.ndarray]  # slice i as (rows, columns), in HU
    positions: np.ndarray  # (count, 3), mm
    row: np.ndarray  # direction along a row (increasing column)
    column: np.ndarray  # direction down a column (increasing row)
    spacing: tuple[float, float]  # mm between columns, between rows


@dataclass(frozen=True)
class Layout:
    """How the slices sit: their order along the normal, the regular spacing, and what is off."""

    order: np.ndarray
    depths: np.ndarray  # along the normal, in `order`, from the first slice
    sideways: np.ndarray  # (count, 2): each slice's offset from the first in (columns, rows), in `order`
    spacing: float
    straight: bool  # every slice within TOLERANCE of the first's line along the normal
    tilt: float  # degrees: the offsets' best-fit slope along the normal (0 when straight)
    offset: float  # the largest offset from that line, mm
    missing: int  # slices filled in
    widest: float  # largest step, mm

    @property
    def regular(self) -> bool:
        return self.straight and self.missing == 0

    def bounds(self) -> tuple[np.ndarray, np.ndarray]:
        """The shifted slices' extent beyond the first slice's, in whole pixels (columns, rows): (below 0, past the
        end), each 0 or more; zeros when straight (offsets that small stay within the grid)."""
        if self.straight:
            return np.zeros(2, int), np.zeros(2, int)
        low = np.floor(np.minimum(self.sideways.min(axis=0), 0) + TOLERANCE).astype(int)
        high = np.ceil(np.maximum(self.sideways.max(axis=0), 0) - TOLERANCE).astype(int)
        return -np.minimum(low, 0), np.maximum(high, 0)

    def shape(self, rows: int, columns: int) -> tuple[int, int, int]:
        """The regular grid's [Z, Y, X] size for slices of this size: filled in, and grown to hold every shifted one."""
        below, past = self.bounds()
        count = round(float(self.depths[-1]) / self.spacing) + 1
        return count, rows + int(below[1] + past[1]), columns + int(below[0] + past[0])


def normal(row: np.ndarray, column: np.ndarray) -> np.ndarray:
    return np.cross(row, column)


def layout(positions: np.ndarray, row: np.ndarray, column: np.ndarray, spacing: tuple[float, float]) -> Layout:
    """Where the slices sit; SliceError when two share a position or more than MAX_MISSING are missing in a row."""
    axis = normal(row, column)
    order = np.argsort(positions @ axis, kind="stable")
    ordered = positions[order]
    depths = (ordered - ordered[0]) @ axis
    steps = np.diff(depths)
    if len(steps) == 0:
        raise SliceError("The DICOM series has only one slice; a 3D CT scan is needed")
    step = float(np.median(steps))
    if step <= 0 or np.any(steps <= TOLERANCE * step):
        raise SliceError("The DICOM series has slices at the same position")
    if np.any(steps > (MAX_MISSING + 1 + TOLERANCE) * step):
        raise SliceError(
            f"The DICOM series is missing more than {MAX_MISSING} slices in a row "
            f"(a gap of {steps.max():.1f} mm between slices {step:.2f} mm apart)"
        )
    uneven = np.abs(steps - step) > TOLERANCE * step
    missing = int(sum(max(1, round(s / step) - 1) for s in steps[uneven]))
    offsets = (ordered - ordered[0]) - np.outer(depths, axis)
    sideways = np.stack([offsets @ row / spacing[0], offsets @ column / spacing[1]], axis=1)
    distances = np.linalg.norm(offsets, axis=1)
    # Judged slice by slice: offsets that come back (0, 1, 0 mm) leave the ends in line but still need resampling
    straight = bool(np.all(distances <= TOLERANCE * step))
    centred = depths - depths.mean()  # the offsets' best-fit line (least squares): its drift per mm along the normal
    slope = (centred @ (offsets - offsets.mean(axis=0))) / float(centred @ centred)
    tilt = 0.0 if straight else math.degrees(math.atan(float(np.linalg.norm(slope))))
    return Layout(order, depths, sideways, step, straight, tilt, float(distances.max()), missing, float(steps.max()))


def notes(found: Layout) -> list[str]:
    """What was corrected, for the job's warnings."""
    said = []
    if found.tilt >= 0.05:
        said.append(f"The scan's gantry tilt of {found.tilt:.1f} degrees was straightened by resampling.")
    elif not found.straight:
        said.append(f"Slices offset sideways by up to {found.offset:.1f} mm were lined up by resampling.")
    if found.missing:
        said.append(
            f"{found.missing} missing or unevenly spaced slice{'s' * (found.missing > 1)} filled in by interpolation "
            f"(the widest gap {found.widest:.1f} mm, slices {found.spacing:.2f} mm apart)."
        )
    return said


def regular_image(stack: Stack, found: Layout) -> sitk.Image:
    """The stack on an even, untilted grid from its first slice, grown to hold every shifted slice: Int16 HU, AIR
    where a slice has no data."""
    axis = normal(stack.row, stack.column)
    first = stack.pixels(int(found.order[0]))
    count, height, width = found.shape(*first.shape)
    before, _ = found.bounds()  # pixels (columns, rows) before the first slice's first pixel
    out = np.empty((count, height, width), np.int16)
    cache: dict[int, np.ndarray] = {}

    def straight(k: int) -> np.ndarray:
        """Slice k (in order), shifted back by its offset onto the grown grid; the last two kept."""
        if k not in cache:
            image = stack.pixels(int(found.order[k])).astype(np.float32)
            columns, rows = found.sideways[k]
            if abs(columns) > TOLERANCE or abs(rows) > TOLERANCE:
                # grid pixel (r, c) is the slice's (r - before_r - rows, c - before_c - columns)
                image = ndimage.affine_transform(
                    image, np.ones(2), offset=(-before[1] - rows, -before[0] - columns), output_shape=(height, width),
                    order=1, mode="constant", cval=AIR,
                )  # fmt: skip
            elif (height, width) != image.shape:
                grown = np.full((height, width), AIR, np.float32)
                grown[before[1] : before[1] + image.shape[0], before[0] : before[0] + image.shape[1]] = image
                image = grown
            cache[k] = image
            for old in [key for key in cache if key < k - 1]:
                del cache[old]
        return cache[k]

    below = 0
    for i in range(count):
        depth = min(i * found.spacing, float(found.depths[-1]))
        while below < len(found.depths) - 2 and found.depths[below + 1] <= depth:
            below += 1
        low, high = float(found.depths[below]), float(found.depths[below + 1])
        weight = min(1.0, max(0.0, (depth - low) / (high - low)))
        value = straight(below) if weight == 0.0 else (1 - weight) * straight(below) + weight * straight(below + 1)
        out[i] = np.clip(np.rint(value), -32768, 32767)
    image = sitk.GetImageFromArray(out)
    image.SetSpacing((*stack.spacing, found.spacing))
    origin = stack.positions[found.order[0]] - before[0] * stack.spacing[0] * stack.row
    origin = origin - before[1] * stack.spacing[1] * stack.column
    image.SetOrigin(tuple(float(v) for v in origin))
    image.SetDirection(tuple(float(v) for v in np.stack([stack.row, stack.column, axis], axis=1).ravel()))
    return image


# ---------------------------------------------------------------- multi-frame files


def multi_frame_stack(paths: Sequence[str]) -> Stack:
    """Every frame of one or more multi-frame (Enhanced) CT files, placed by its per-frame position; SliceError when
    a frame has no position or the files don't share a plane."""
    slices: list[np.ndarray] = []
    positions: list[np.ndarray] = []
    geometry: tuple[np.ndarray, np.ndarray, tuple[float, float]] | None = None
    for path in paths:
        try:
            data = pydicom.dcmread(path)
            pixels = data.pixel_array
        except Exception as error:
            raise SliceError("The multi-frame DICOM file can't be read") from error
        if pixels.ndim == 2:
            pixels = pixels[np.newaxis]
        shared = _first(data, "SharedFunctionalGroupsSequence")
        per_frame = data.get("PerFrameFunctionalGroupsSequence") or []
        if len(per_frame) != len(pixels):
            raise SliceError("The multi-frame DICOM file has no position for each frame")
        for index, frame in enumerate(per_frame):
            position = _attribute(frame, shared, "PlanePositionSequence", "ImagePositionPatient")
            orientation = _attribute(frame, shared, "PlaneOrientationSequence", "ImageOrientationPatient", data)
            spacing = _attribute(frame, shared, "PixelMeasuresSequence", "PixelSpacing", data)
            if position is None or orientation is None or spacing is None:
                raise SliceError("The multi-frame DICOM file has no position for each frame")
            row, column = np.array(orientation[:3], float), np.array(orientation[3:], float)
            here = (row, column, (float(spacing[1]), float(spacing[0])))  # DICOM gives (between rows, between columns)
            if geometry is None:
                geometry = here
            elif not (np.allclose(here[0], geometry[0], atol=1e-4) and np.allclose(here[1], geometry[1], atol=1e-4)
                      and np.allclose(here[2], geometry[2], rtol=1e-4)):  # fmt: skip
                raise SliceError("The multi-frame DICOM frames aren't all in the same plane")
            slope = _attribute(frame, shared, "PixelValueTransformationSequence", "RescaleSlope", data) or 1
            intercept = _attribute(frame, shared, "PixelValueTransformationSequence", "RescaleIntercept", data) or 0
            slices.append(pixels[index].astype(np.float32) * float(slope) + float(intercept))
            positions.append(np.array(position, float))
    assert geometry is not None
    return Stack(len(slices), slices.__getitem__, np.array(positions), *geometry)


def _first(data: pydicom.Dataset, keyword: str) -> pydicom.Dataset | None:
    sequence = data.get(keyword)
    return sequence[0] if sequence else None


def _attribute(
    frame: pydicom.Dataset, shared: pydicom.Dataset | None, group: str, keyword: str, top: pydicom.Dataset | None = None
):
    """A functional-group attribute: the frame's own, else the shared one, else (for some) the top-level one."""
    for source in (frame, shared):
        item = _first(source, group) if source is not None else None
        if item is not None and keyword in item:
            return item.get(keyword)
    return top.get(keyword) if top is not None else None
