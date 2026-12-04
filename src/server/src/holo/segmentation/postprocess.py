"""Clean-up of the final label map: stray pieces removed from organs that should be one piece (the prototype's rule),
then pieces far above or below where their structure lies (heights.json, from tools/learn_heights.py)."""

import itertools
import json
import logging
from pathlib import Path
from typing import NamedTuple, cast

import numpy as np
import SimpleITK as sitk
from scipy import ndimage

from holo.segmentation import labels

log = logging.getLogger(__name__)

# Organs that are one piece; tubes (aorta, venae cavae, esophagus, trachea, spinal cord) and everything else are left
# alone. Resolved at import, so a wrong name fails at startup.
SINGLE_PIECE_ORGANS = (
    "liver", "spleen", "pancreas", "gallbladder", "stomach", "left kidney", "right kidney", "left adrenal gland",
    "right adrenal gland", "bladder", "heart", "brain", "thyroid gland", "sternum", "sacrum", "prostate",
)  # fmt: skip
SINGLE_PIECE_IDS = frozenset(labels.id_of(name) for name in SINGLE_PIECE_ORGANS)
STRAY_FRACTION = 0.2  # pieces smaller than this fraction of the organ's largest piece are dropped
CONNECTIVITY = np.ones((3, 3, 3), bool)  # 26-connected: thin organs touch diagonally


def remove_stray_pieces(label_map: sitk.Image) -> sitk.Image:
    """The label map with stray pieces of single-piece organs set to background; same geometry."""
    array = sitk.GetArrayFromImage(label_map)  # a copy, edited in place below
    for index, box in enumerate(ndimage.find_objects(array)):
        label_id = index + 1
        if box is None or label_id not in SINGLE_PIECE_IDS:
            continue
        region = array[box]  # a view: edits land in `array`
        pieces, count = cast(tuple[np.ndarray, int], ndimage.label(region == label_id, structure=CONNECTIVITY))
        if count <= 1:
            continue
        sizes = np.bincount(pieces.ravel())
        sizes[0] = 0  # background
        stray = sizes < STRAY_FRACTION * sizes.max()
        stray[0] = False
        region[stray[pieces]] = 0
    cleaned = sitk.GetImageFromArray(array)
    cleaned.CopyInformation(label_map)
    return cleaned


# Heights are measured in vertebra levels from the label map's own vertebrae (C1 = 0 … T1 = 7 … L1 = 19 … S1 = 24), so
# one table fits every body size. Learned per structure from reference labels inside the trunk (arms and hands left
# out: the references label some hand bones as skull); see tools/learn_heights.py.
_VERTEBRAE = [f"C{i}" for i in range(1, 8)] + [f"T{i}" for i in range(1, 13)] + [f"L{i}" for i in range(1, 6)] + ["S1"]
SPINE = tuple(labels.id_of(f"vertebrae {name}") for name in _VERTEBRAE)
MIN_VERTEBRA_ML = 0.7  # smaller: a fragment, not a vertebra to measure from
MIN_VERTEBRAE = 3
MARGIN_LEVELS = 2  # a piece is dropped when it lies wholly more than this outside its structure's range
HEIGHTS_FILE = Path(__file__).parent / "heights.json"


def _load_heights() -> dict[int, tuple[float, float]]:
    raw = json.loads(HEIGHTS_FILE.read_text(encoding="utf-8"))
    heights = {}
    for i, entry in raw.items():
        if labels.name_of(int(i)) != entry["name"]:
            raise ValueError(f"heights.json: id {i} is '{labels.name_of(int(i))}', not '{entry['name']}'")
        heights[int(i)] = (entry["levels"][0], entry["levels"][1])
    return heights


HEIGHTS = _load_heights()


class SpineScale(NamedTuple):
    """Vertebra centres: height (mm, superior +) and level, sorted by height."""

    heights: np.ndarray
    levels: np.ndarray


def height_axes(image: sitk.Image) -> tuple[np.ndarray, float]:
    """Height (mm along the patient's superior axis) = coefficients · numpy index [z, y, x] + offset."""
    direction = np.reshape(image.GetDirection(), (3, 3))
    per_step = direction[2] * np.array(image.GetSpacing())  # LPS z per step along each SimpleITK axis
    return per_step[::-1], float(image.GetOrigin()[2])


def spine_scale(array: np.ndarray, image: sitk.Image) -> SpineScale | None:
    """The height scale from the vertebrae in `array` (numpy order, `image`'s geometry); None with fewer than
    MIN_VERTEBRAE whole ones, or when they aren't in order from top to bottom."""
    axes, offset = height_axes(image)
    min_voxels = MIN_VERTEBRA_ML * 1000 / np.prod(image.GetSpacing())
    boxes = ndimage.find_objects(array, max_label=max(SPINE))
    points = []
    for level, vertebra in enumerate(SPINE):
        box = boxes[vertebra - 1]
        if box is None:
            continue
        mask = array[box] == vertebra
        if mask.sum() < min_voxels:
            continue
        centre = np.array(ndimage.center_of_mass(mask)) + [s.start for s in box]
        points.append((float(axes @ centre + offset), level))
    if len(points) < MIN_VERTEBRAE:
        return None
    points.sort()
    heights, levels = (np.array(column, float) for column in zip(*points, strict=True))
    if not np.all(np.diff(levels) < 0):  # higher up, lower level: anything else is a mislabelled spine
        return None
    return SpineScale(heights, levels)


def to_level(scale: SpineScale, heights: np.ndarray) -> np.ndarray:
    """Levels at these heights: linear between vertebra centres, extended past the ends with the end segments' slopes."""
    h, lv = scale.heights, scale.levels
    heights = np.asarray(heights, float)
    below = lv[0] + (heights - h[0]) * (lv[1] - lv[0]) / (h[1] - h[0])
    above = lv[-1] + (heights - h[-1]) * (lv[-1] - lv[-2]) / (h[-1] - h[-2])
    return np.where(heights < h[0], below, np.where(heights > h[-1], above, np.interp(heights, h, lv)))


def remove_out_of_place_pieces(label_map: sitk.Image) -> sitk.Image:
    """The label map with pieces lying wholly more than MARGIN_LEVELS outside their structure's height range set to
    background; unchanged when the scan has no height scale (too few vertebrae). Same geometry."""
    array = sitk.GetArrayFromImage(label_map)
    scale = spine_scale(array, label_map)
    if scale is None:
        log.info("Height check skipped: fewer than %d vertebrae to measure from", MIN_VERTEBRAE)
        return label_map
    axes, offset = height_axes(label_map)
    dropped: dict[str, int] = {}
    for index, box in enumerate(ndimage.find_objects(array)):
        label_id = index + 1
        if box is None or label_id not in HEIGHTS:
            continue
        low, high = HEIGHTS[label_id]
        region = array[box]
        pieces, count = cast(tuple[np.ndarray, int], ndimage.label(region == label_id, structure=CONNECTIVITY))
        out = np.zeros(count + 1, bool)
        for piece, piece_box in enumerate(ndimage.find_objects(pieces), start=1):
            # the piece's box corners (voxel centres) bound its height: exact when the grid isn't tilted
            ends = [(s.start + b.start, s.start + b.stop - 1) for s, b in zip(box, piece_box, strict=True)]
            levels = to_level(scale, np.array(list(itertools.product(*ends)), float) @ axes + offset)
            out[piece] = levels.max() < low - MARGIN_LEVELS or levels.min() > high + MARGIN_LEVELS
        if out.any():
            region[out[pieces]] = 0
            dropped[labels.name_of(label_id)] = int(out.sum())
    if dropped:
        log.info("Height check: pieces dropped %s", dropped)
    cleaned = sitk.GetImageFromArray(array)
    cleaned.CopyInformation(label_map)
    return cleaned
