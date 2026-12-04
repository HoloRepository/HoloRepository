"""Clean-up of the final label map: pieces far above or below where their structure lies (heights.json, from
tools/learn_heights.py), then stray pieces of organs that should be one piece (the prototype's rule)."""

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


# Heights are measured in vertebra levels from the scan's own vertebrae (C1 = 0 … T1 = 7 … L1 = 19 … S1 = 24), so one
# table fits every body size. Learned per structure from reference labels inside the trunk (arms and hands left out:
# the references label some hand bones as skull); see tools/learn_heights.py.
_VERTEBRAE = [f"C{i}" for i in range(1, 8)] + [f"T{i}" for i in range(1, 13)] + [f"L{i}" for i in range(1, 6)] + ["S1"]
SPINE = tuple(labels.id_of(f"vertebrae {name}") for name in _VERTEBRAE)
MIN_VERTEBRA_ML = 0.7  # a vertebra's largest piece, smaller: a fragment, not a vertebra to measure from
MIN_VERTEBRAE = 3
# A piece is dropped when it lies wholly more than this outside its structure's range. The structure's largest piece
# gets more room: a real organ out of place (a transplanted kidney) is a few levels out, the mistakes seen were 9+.
MARGIN_LEVELS = 2
MARGIN_LARGEST = 6
HEIGHTS_FILE = Path(__file__).parent / "heights.json"


def _load_heights() -> dict[int, tuple[float, float]]:
    """{id: (top, bottom level)}; a null bound in the file is open."""
    raw = json.loads(HEIGHTS_FILE.read_text(encoding="utf-8"))
    heights = {}
    for i, entry in raw.items():
        if labels.name_of(int(i)) != entry["name"]:
            raise ValueError(f"heights.json: id {i} is '{labels.name_of(int(i))}', not '{entry['name']}'")
        low, high = entry["levels"]
        heights[int(i)] = (-np.inf if low is None else low, np.inf if high is None else high)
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


def spine_scale(label_map: sitk.Image) -> SpineScale | str:
    """The height scale from the label map's vertebrae, each measured from its largest piece; or why there is none.
    Heights are in mm, so the scale fits any grid of the same scan."""
    array = sitk.GetArrayViewFromImage(label_map)
    axes, offset = height_axes(label_map)
    min_voxels = MIN_VERTEBRA_ML * 1000 / np.prod(label_map.GetSpacing())
    boxes = ndimage.find_objects(array, max_label=max(SPINE))
    points = []
    for level, vertebra in enumerate(SPINE):
        box = boxes[vertebra - 1]
        if box is None:
            continue
        pieces, _ = cast(tuple[np.ndarray, int], ndimage.label(array[box] == vertebra, structure=CONNECTIVITY))
        sizes = np.bincount(pieces.ravel())
        sizes[0] = 0
        if sizes.max() < min_voxels:
            continue
        centre = np.array(ndimage.center_of_mass(pieces == sizes.argmax())) + [s.start for s in box]
        points.append((float(axes @ centre + offset), level))
    if len(points) < MIN_VERTEBRAE:
        return f"{len(points)} vertebrae to measure from, fewer than {MIN_VERTEBRAE}"
    points.sort()
    heights, levels = (np.array(column, float) for column in zip(*points, strict=True))
    if not (np.all(np.diff(heights) > 0) and np.all(np.diff(levels) < 0)):  # higher up, lower level
        return "vertebrae out of order (mislabelled spine)"
    return SpineScale(heights, levels)


def to_level(scale: SpineScale, heights: np.ndarray) -> np.ndarray:
    """Levels at these heights: linear between vertebra centres, extended past the ends with the end segments' mm per
    level, kept within half and twice the median segment's (two vertebrae close together, e.g. a bent neck, would
    otherwise make every level past them huge)."""
    h, lv = scale.heights, scale.levels
    heights = np.asarray(heights, float)
    mm = np.diff(h) / -np.diff(lv)
    bottom, top = np.clip(mm[[0, -1]], np.median(mm) / 2, np.median(mm) * 2)
    below = lv[0] + (h[0] - heights) / bottom
    above = lv[-1] - (heights - h[-1]) / top
    return np.where(heights < h[0], below, np.where(heights > h[-1], above, np.interp(heights, h, lv)))


def remove_out_of_place_pieces(label_map: sitk.Image, scale: SpineScale) -> tuple[sitk.Image, dict[str, float]]:
    """The label map with pieces lying wholly outside their structure's height range (plus the margin) set to
    background, same geometry; and the mL dropped per structure."""
    array = sitk.GetArrayFromImage(label_map)
    axes, offset = height_axes(label_map)
    voxel_ml = float(np.prod(label_map.GetSpacing())) / 1000
    dropped: dict[str, float] = {}
    for index, box in enumerate(ndimage.find_objects(array)):
        label_id = index + 1
        if box is None or label_id not in HEIGHTS:
            continue
        low, high = HEIGHTS[label_id]
        region = array[box]
        pieces, count = cast(tuple[np.ndarray, int], ndimage.label(region == label_id, structure=CONNECTIVITY))
        sizes = np.bincount(pieces.ravel())
        sizes[0] = 0
        out = np.zeros(count + 1, bool)
        for piece, piece_box in enumerate(ndimage.find_objects(pieces), start=1):
            margin = MARGIN_LARGEST if piece == sizes.argmax() else MARGIN_LEVELS
            # the piece's box corners (voxel centres) bound its height: exact when the grid isn't tilted
            ends = [(s.start + b.start, s.start + b.stop - 1) for s, b in zip(box, piece_box, strict=True)]
            levels = to_level(scale, np.array(list(itertools.product(*ends)), float) @ axes + offset)
            out[piece] = levels.max() < low - margin or levels.min() > high + margin
        if out.any():
            region[out[pieces]] = 0
            dropped[labels.name_of(label_id)] = round(float(sizes[out].sum()) * voxel_ml, 2)
    if dropped:
        log.info("Height check: mL dropped %s", dropped)
    cleaned = sitk.GetImageFromArray(array)
    cleaned.CopyInformation(label_map)
    return cleaned, dropped
