"""Clean-up of the final label map (`clean_up`), in this order:

1. pieces far above or below where their structure lies (heights.json, from tools/learn_heights.py) take the model's
   second label, or background;
2. stray pieces of organs that should be one piece (the prototype's rule);
3. limb-girdle pieces on the wrong side of the spine take the other side's label;
4. pieces far from the rest of their structure are dropped (after 3, so a swapped piece is relabelled, not dropped).

`missing_organs` then says which major organs are missing though the scan covers them."""

import itertools
import json
import logging
from pathlib import Path
from typing import NamedTuple, cast

import numpy as np
import SimpleITK as sitk
from scipy import ndimage
from scipy.spatial import cKDTree

from holo.segmentation import labels

log = logging.getLogger(__name__)

CONNECTIVITY = np.ones((3, 3, 3), bool)  # 26-connected: thin organs touch diagonally


def _pieces(region: np.ndarray, label_id: int) -> tuple[np.ndarray, int, np.ndarray]:
    """The structure's pieces in `region` (0 elsewhere), their count, and their sizes in voxels (index 0: 0)."""
    pieces, count = cast(tuple[np.ndarray, int], ndimage.label(region == label_id, structure=CONNECTIVITY))
    sizes = np.bincount(pieces.ravel())
    sizes[0] = 0  # background
    return pieces, count, sizes


Box = tuple[slice, ...]


def _union(boxes: list[Box]) -> Box:
    return tuple(slice(min(b[d].start for b in boxes), max(b[d].stop for b in boxes)) for d in range(len(boxes[0])))


def _within(box: Box, sub: Box) -> Box:
    """`sub` (indices in `box`) as indices in the whole array."""
    return tuple(slice(b.start + s.start, b.start + s.stop) for b, s in zip(box, sub, strict=True))


class Pieces:
    """Each structure's pieces in the label map, found when first asked for and kept while the clean-up's steps change
    the map, so each structure's are found once (finding them is most of the clean-up's time). Pieces a step drops
    (`drop`) leave here too, the rest keeping their order (as finding them afresh numbers them); a structure given
    voxels is found again when next asked for. Each box is its structure's bounding box, kept exact (later steps work
    within it); a structure with no voxels left has none."""

    def __init__(self, array: np.ndarray) -> None:
        self.array = array
        self.boxes: dict[int, Box] = {i + 1: box for i, box in enumerate(ndimage.find_objects(array)) if box}
        self._found: dict[int, tuple[np.ndarray, int, np.ndarray]] = {}

    def __call__(self, label_id: int) -> tuple[Box, np.ndarray, int, np.ndarray]:
        """The structure's box, pieces in it (0 elsewhere), their count and sizes (index 0: 0)."""
        box = self.boxes[label_id]
        if label_id not in self._found:
            self._found[label_id] = _pieces(self.array[box], label_id)
        return box, *self._found[label_id]

    def drop(self, label_id: int, which: np.ndarray, parts: list[Box] | None = None) -> np.ndarray:
        """Set the structure's pieces `which` (per piece, index 0 False) to background; returns their voxels in its
        box. `parts`: the pieces' boxes (`find_objects`), if already found."""
        box, pieces, _, sizes = self(label_id)
        voxels = which[pieces]
        self.array[box][voxels] = 0
        keep = ~which
        if keep.sum() == 1:  # only the background: none left
            del self.boxes[label_id], self._found[label_id]
            return voxels
        parts = ndimage.find_objects(pieces) if parts is None else parts
        sub = _union([part for part, kept in zip(parts, keep[1:], strict=True) if kept])
        renumber = np.cumsum(keep) - 1
        renumber[which] = 0
        self.boxes[label_id] = _within(box, sub)
        self._found[label_id] = renumber.astype(pieces.dtype)[pieces[sub]], int(keep.sum()) - 1, sizes[keep]
        return voxels

    def relabel(self, moves: list[tuple[int, np.ndarray, int]]) -> None:
        """(structure, its pieces `which`, new label) moves, all made on the pieces as they were (a left/right swap both
        ways); the structures involved are found again when next asked for."""
        taken = [(label_id, *self(label_id)[:2], which, to) for label_id, which, to in moves]
        given = []
        for label_id, box, pieces, which, to in taken:
            self.array[box][which[pieces]] = to
            parts = ndimage.find_objects(pieces)
            self._found.pop(label_id)
            if which[1:].all():
                del self.boxes[label_id]
            else:
                self.boxes[label_id] = _within(box, _union([p for p, w in zip(parts, which[1:], strict=True) if not w]))
            given.append((to, _within(box, _union([p for p, w in zip(parts, which[1:], strict=True) if w]))))
        for to, box in given:
            self.gained(to, box)

    def gained(self, label_id: int, box: Box) -> None:
        """The structure was given voxels filling out `box`: its pieces are found again when next asked for."""
        self._found.pop(label_id, None)
        self.boxes[label_id] = _union([self.boxes.get(label_id, box), box])

    def forget(self, label_ids: frozenset[int]) -> None:
        """Let go of these structures' pieces (memory): found again if asked for."""
        for label_id in label_ids:
            self._found.pop(label_id, None)


def _ml(grid: sitk.Image, voxels: dict[int, int]) -> dict[str, float]:
    voxel_ml = float(np.prod(grid.GetSpacing())) / 1000
    return {labels.name_of(i): round(n * voxel_ml, 2) for i, n in voxels.items() if n}


def _world_axis(image: sitk.Image, axis: int) -> tuple[np.ndarray, float]:
    """LPS coordinate `axis` (mm) = coefficients · numpy index [z, y, x] + offset."""
    direction = np.reshape(image.GetDirection(), (3, 3))
    per_step = direction[axis] * np.array(image.GetSpacing())  # along each SimpleITK axis
    return per_step[::-1], float(image.GetOrigin()[axis])


_CORNER = np.array(list(itertools.product((False, True), repeat=3)))  # which end of each axis, for 8 corners


def _corners(box: tuple[slice, ...], inner: list[tuple[slice, ...]] | None = None) -> np.ndarray:
    """Numpy indices [n, 8, 3] of the corner voxels of the boxes `inner` (in `box`), or of `box` itself [1, 8, 3]. A
    world coordinate is linear in the index, so its extremes over a box are at these corners."""
    boxes = [box] if inner is None else [_within(box, b) for b in inner]
    first = np.array([[s.start for s in b] for b in boxes])
    last = np.array([[s.stop - 1 for s in b] for b in boxes])
    return np.where(_CORNER, last[:, None], first[:, None])


def height_axes(image: sitk.Image) -> tuple[np.ndarray, float]:
    """Height (mm along the patient's superior axis) = coefficients · numpy index [z, y, x] + offset."""
    return _world_axis(image, 2)


# ---------------------------------------------------------------- stray pieces

# Organs that are one piece; tubes (aorta, venae cavae, esophagus, trachea, spinal cord) and everything else are left
# alone. Resolved at import, so a wrong name fails at startup.
SINGLE_PIECE_ORGANS = (
    "liver", "spleen", "pancreas", "gallbladder", "stomach", "left kidney", "right kidney", "left adrenal gland",
    "right adrenal gland", "bladder", "heart", "brain", "thyroid gland", "sternum", "sacrum", "prostate",
)  # fmt: skip
SINGLE_PIECE_IDS = frozenset(labels.id_of(name) for name in SINGLE_PIECE_ORGANS)
STRAY_FRACTION = 0.2  # pieces smaller than this fraction of the organ's largest piece are dropped


def remove_stray_pieces(array: np.ndarray, found: Pieces | None = None) -> None:
    """Stray pieces of single-piece organs set to background, in place (`found`: the map's pieces, kept up to date)."""
    found = found or Pieces(array)
    for label_id in sorted(SINGLE_PIECE_IDS & found.boxes.keys()):
        _, _, count, sizes = found(label_id)
        if count <= 1:
            continue
        stray = sizes < STRAY_FRACTION * sizes.max()
        stray[0] = False
        if stray.any():
            found.drop(label_id, stray)


# ---------------------------------------------------------------- height check

# Heights are measured in vertebra levels from the scan's own vertebrae (C1 = 0 … T1 = 7 … L1 = 19 … S1 = 24), so one
# table fits every body size. Learned per structure from reference labels inside the trunk (the humeri and scapulae,
# which move with the arms, bounded below only); see tools/learn_heights.py.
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


def spine_scale(label_map: sitk.Image) -> SpineScale | str:
    """The height scale from the label map's vertebrae, each measured from its largest piece; or why there is none.
    Vertebrae out of order (a stray label, e.g. a 7 mL "C5" in an abdomen scan) are left out: the scale is the
    longest run in order. Heights are in mm, so the scale fits any grid of the same scan."""
    array = sitk.GetArrayViewFromImage(label_map)
    axes, offset = height_axes(label_map)
    min_voxels = MIN_VERTEBRA_ML * 1000 / np.prod(label_map.GetSpacing())
    boxes = ndimage.find_objects(array, max_label=max(SPINE))
    points = []
    for level, vertebra in enumerate(SPINE):
        box = boxes[vertebra - 1]
        if box is None:
            continue
        pieces, _, sizes = _pieces(array[box], vertebra)
        if sizes.max() < min_voxels:
            continue
        centre = np.array(ndimage.center_of_mass(pieces == sizes.argmax())) + [s.start for s in box]
        points.append((float(axes @ centre + offset), level))
    if len(points) < MIN_VERTEBRAE:
        return f"{len(points)} vertebrae to measure from, fewer than {MIN_VERTEBRAE}"
    points.sort()
    kept = _in_order(points)
    if len(kept) < MIN_VERTEBRAE:
        return "vertebrae out of order (mislabelled spine)"
    if len(kept) < len(points):
        log.info(
            "Height scale: vertebrae out of order left out: %s", [_VERTEBRAE[v] for _, v in set(points) - set(kept)]
        )
    heights, levels = (np.array(column, float) for column in zip(*kept, strict=True))
    return SpineScale(heights, levels)


def _in_order(points: list[tuple[float, int]]) -> list[tuple[float, int]]:
    """The longest run of (height, level) points, sorted by height, whose levels fall as heights rise (the first such
    run when several are as long). At most 25 points: quadratic is fine."""
    longest, previous = [1] * len(points), [-1] * len(points)
    for i, (height, level) in enumerate(points):
        for j in range(i):
            if points[j][0] < height and points[j][1] > level and longest[j] + 1 > longest[i]:
                longest[i], previous[i] = longest[j] + 1, j
    run, i = [], int(np.argmax(longest))
    while i >= 0:
        run.append(points[i])
        i = previous[i]
    return run[::-1]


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


def remove_out_of_place_pieces(
    array: np.ndarray,
    grid: sitk.Image,
    scale: SpineScale,
    second: np.ndarray | None = None,
    found: Pieces | None = None,
) -> dict[str, float]:
    """Pieces lying wholly outside their structure's height range (plus the margin) take their `second` labels (0:
    background), in place; `grid` gives the array's geometry. Returns the mL dropped per structure.

    The second label is usually right: a "femur" piece at the shoulder is the humerus, "superior vena cava" in the
    pelvis the iliac vessels. Given after every structure is judged, so a relabelled piece isn't judged again.
    `found`: the map's pieces, kept up to date."""
    found = found or Pieces(array)
    axes, offset = height_axes(grid)
    dropped: dict[int, int] = {}
    moved = []  # (box, voxels) of the dropped pieces
    for label_id in sorted(HEIGHTS.keys() & found.boxes.keys()):
        low, high = HEIGHTS[label_id]
        box = found.boxes[label_id]
        reach = to_level(scale, _corners(box) @ axes + offset)
        if reach.min() >= low - MARGIN_LEVELS and reach.max() <= high + MARGIN_LEVELS:
            continue  # no piece can lie wholly outside: skip finding them (most structures)
        _, pieces, count, sizes = found(label_id)
        # each piece's height range, from its box corners (voxel centres): exact when the grid isn't tilted
        parts = ndimage.find_objects(pieces)
        levels = to_level(scale, _corners(box, parts) @ axes + offset)
        margin = np.full(count, MARGIN_LEVELS)
        margin[sizes.argmax() - 1] = MARGIN_LARGEST
        out = np.r_[False, (levels.max(axis=1) < low - margin) | (levels.min(axis=1) > high + margin)]
        if out.any():
            dropped[label_id] = int(sizes[out].sum())
            moved.append((box, found.drop(label_id, out, parts)))
    relabelled: dict[int, int] = {}
    if second is not None:
        for box, voxels in moved:
            new = second[box][voxels]
            array[box][voxels] = new
            for i, n in enumerate(np.bincount(new)[1:], start=1):
                if n:
                    relabelled[i] = relabelled.get(i, 0) + int(n)
            given = np.zeros(voxels.shape, new.dtype)
            given[voxels] = new
            for index, sub in enumerate(ndimage.find_objects(given)):
                if sub:
                    found.gained(index + 1, _within(box, sub))
    if dropped:
        log.info("Height check: mL dropped %s; given as %s", _ml(grid, dropped), _ml(grid, relabelled))
    return _ml(grid, dropped)


# ---------------------------------------------------------------- left / right

# Limb-girdle structures, which lie well to one side. Those near the midline (lungs, ribs, vessels) are left alone.
_GIRDLE = ("humerus", "scapula", "clavicula", "femur", "hip", "gluteus maximus", "gluteus medius", "gluteus minimus")
SIDE_PAIRS = tuple((labels.id_of(f"left {name}"), labels.id_of(f"right {name}")) for name in _GIRDLE)
SIDE_MM = 40.0  # a piece's centre this far on the other side of the midline is the other side's structure
MIDLINE_IDS = (*SPINE, labels.id_of("sacrum"))


def spine_midline(array: np.ndarray, grid: sitk.Image, found: Pieces | None = None) -> float | None:
    """The patient's midline: LPS x (mm, left +) of the centre of the vertebrae and sacrum; None without any."""
    boxes = (found or Pieces(array)).boxes
    total, count = np.zeros(3), 0
    for label_id in MIDLINE_IDS:
        box = boxes.get(label_id)
        if box is None:
            continue
        mask = array[box] == label_id
        n = int(np.count_nonzero(mask))
        total += n * (np.array(ndimage.center_of_mass(mask)) + [s.start for s in box])
        count += n
    if not count:
        return None
    axes, offset = _world_axis(grid, 0)
    return float(axes @ (total / count) + offset)


def swap_sides(array: np.ndarray, grid: sitk.Image, midline: float, found: Pieces | None = None) -> dict[str, float]:
    """Pieces of limb-girdle structures whose centre lies more than SIDE_MM on the other side of the midline take the
    other side's label, in place; returns the mL relabelled per structure they came from. Not when the structure has
    no piece on its own side and the other side's has one on this side: both arms lying on one side."""
    found = found or Pieces(array)
    boxes = found.boxes
    axes, offset = _world_axis(grid, 0)
    swapped: dict[int, int] = {}
    centred: dict[int, np.ndarray] = {}  # id → piece centres (mm left of the midline)

    def reach(label_id: int) -> tuple[float, float]:
        """The structure's extent (mm left of the midline): its piece centres lie within it."""
        x = _corners(boxes[label_id]) @ axes + offset - midline
        return x.min(), x.max()

    def pieces_of(label_id: int) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
        """Only when needed, before any of its pair's flips: pieces, sizes, centres."""
        box, pieces, count, sizes = found(label_id)
        if label_id not in centred:
            centres = ndimage.center_of_mass(pieces > 0, pieces, range(1, count + 1))
            centred[label_id] = (np.array(centres) + [s.start for s in box]) @ axes + offset - midline
        return pieces, sizes, centred[label_id]

    def on_side(label_id: int, side_left: bool) -> bool:
        """Whether the structure has a piece centred on that side."""
        low, high = reach(label_id)
        if (low > 0) if side_left else (high <= 0):
            return True
        if (high <= 0) if side_left else (low > 0):
            return False
        return bool(np.any((pieces_of(label_id)[2] > 0) == side_left))

    for left, right in SIDE_PAIRS:
        flips = []  # applied once both are judged, on the pieces as they were
        for label_id, partner, is_left in ((left, right, True), (right, left, False)):
            if label_id not in boxes:
                continue
            low, high = reach(label_id)
            if (low >= -SIDE_MM) if is_left else (high <= SIDE_MM):
                continue  # no piece centred that far on the other side
            _, sizes, x = pieces_of(label_id)
            wrong = x < -SIDE_MM if is_left else x > SIDE_MM
            if not wrong.any():
                continue
            if partner in boxes and not on_side(label_id, is_left) and on_side(partner, not is_left):
                continue  # both on one side
            flip = np.r_[False, wrong]
            flips.append((label_id, flip, partner))
            swapped[label_id] = int(sizes[flip].sum())
        found.relabel(flips)
    if swapped:
        log.info("Left/right: mL given the other side's label %s", _ml(grid, swapped))
    return _ml(grid, swapped)


# ---------------------------------------------------------------- distant pieces

DISTANT_MM = 100.0  # a piece whose nearest voxel is further from its structure's largest piece is dropped
# Structures really in several pieces far apart; single-piece organs are the stray rule's.
SEVERAL_PIECES = frozenset(labels.id_of(name) for name in ("costal cartilages", "colon", "airway"))


def remove_distant_pieces(
    array: np.ndarray, grid: sitk.Image, exempt: frozenset[int] = frozenset(), found: Pieces | None = None
) -> dict[str, float]:
    """Pieces more than DISTANT_MM (nearest voxels) from their structure's largest piece set to background, in place,
    except single-piece organs, SEVERAL_PIECES and `exempt`; returns the mL dropped per structure.

    Distances between surface voxels only, found with a k-d tree: exact, as the voxel of a piece closest to another
    piece is on its surface, and far fewer voxels than a distance transform over the structure's box. `found`: the
    map's pieces, kept up to date; each structure's are let go of once checked (the last step to use them)."""
    found = found or Pieces(array)
    skip = SINGLE_PIECE_IDS | SEVERAL_PIECES | exempt
    found.forget(frozenset(found.boxes) & skip)
    spacing = np.array(grid.GetSpacing())[::-1]  # numpy axes; distances are the same in any (orthonormal) direction
    dropped: dict[int, int] = {}
    for label_id in sorted(found.boxes.keys() - skip):
        box = found.boxes[label_id]
        if np.linalg.norm([(s.stop - s.start - 1) * mm for s, mm in zip(box, spacing, strict=True)]) <= DISTANT_MM:
            found.forget(frozenset({label_id}))
            continue  # no two voxels that far apart: skip finding the pieces
        _, pieces, count, sizes = found(label_id)
        if count <= 1:
            found.forget(frozenset({label_id}))
            continue
        main = int(sizes.argmax())
        inside = pieces > 0
        where = np.nonzero(inside & ~ndimage.binary_erosion(inside, structure=CONNECTIVITY))  # surface voxels
        piece = pieces[where]
        points = np.stack(where, axis=1) * spacing
        on_main = piece == main
        gap, _ = cKDTree(points[on_main]).query(points[~on_main], distance_upper_bound=DISTANT_MM * 1.0001)
        nearest = np.full(count + 1, np.inf)
        np.minimum.at(nearest, piece[~on_main], gap)
        far = nearest > DISTANT_MM
        far[0] = far[main] = False
        if far.any():
            dropped[label_id] = int(sizes[far].sum())
            found.drop(label_id, far)
        found.forget(frozenset({label_id}))
    if dropped:
        log.info("Distant pieces: mL dropped %s", _ml(grid, dropped))
    return _ml(grid, dropped)


# ---------------------------------------------------------------- all of it


class Cleaned(NamedTuple):
    image: sitk.Image
    dropped_ml: dict[str, float]  # by the height check, per structure
    midline: float | None  # what the left/right rule used


def clean_up(
    label_map: sitk.Image,
    scale: SpineScale | None,
    midline: float | None = None,
    second: sitk.Image | None = None,
    exempt: frozenset[int] = frozenset(),
) -> Cleaned:
    """The label map cleaned (the module's steps, in order), same geometry. No `scale`: no height check. No `midline`:
    this map's own, once the height check and stray rule have run. `second`: the model's second labels on this grid,
    for the pieces the height check drops. `exempt`: ids the distance rule leaves alone."""
    array = sitk.GetArrayFromImage(label_map)  # a copy, edited in place
    found = Pieces(array)  # shared by the steps: each structure's pieces found once
    dropped = {}
    if scale is not None:
        second_array = None if second is None else sitk.GetArrayViewFromImage(second)
        dropped = remove_out_of_place_pieces(array, label_map, scale, second_array, found)
    remove_stray_pieces(array, found)
    found.forget(SINGLE_PIECE_IDS)  # done with: the later steps leave them alone
    if midline is None:
        midline = spine_midline(array, label_map, found)
    if midline is not None:
        swap_sides(array, label_map, midline, found)
    remove_distant_pieces(array, label_map, exempt, found)
    cleaned = sitk.GetImageFromArray(array)
    cleaned.CopyInformation(label_map)
    return Cleaned(cleaned, dropped, midline)


# ---------------------------------------------------------------- warnings

MAJOR_ORGANS = ("liver", "spleen", "left kidney", "right kidney", "pancreas", "stomach", "heart", "bladder", "aorta")
MISSING_ML = 1.0


def missing_organs(label_map: sitk.Image, scale: SpineScale) -> list[str]:
    """Major organs under MISSING_ML though the scan reaches a level past both ends of their height range: removed
    (a kidney) or missed by the model. Not the gallbladder: often removed."""
    array = sitk.GetArrayViewFromImage(label_map)
    axes, offset = height_axes(label_map)
    corners = np.array(list(itertools.product(*[(0, n - 1) for n in array.shape])), float)
    levels = to_level(scale, corners @ axes + offset)
    top, bottom = levels.min() + 1, levels.max() - 1
    ids = [labels.id_of(organ) for organ in MAJOR_ORGANS]
    boxes = ndimage.find_objects(array, max_label=max(ids))
    min_voxels = MISSING_ML * 1000 / np.prod(label_map.GetSpacing())
    missing = []
    for organ, label_id in zip(MAJOR_ORGANS, ids, strict=True):
        low, high = HEIGHTS.get(label_id, (-np.inf, np.inf))
        if low < top or high > bottom:  # open bounds never fit
            continue
        box = boxes[label_id - 1]
        if box is None or np.count_nonzero(array[box] == label_id) < min_voxels:
            missing.append(organ)
    return missing
