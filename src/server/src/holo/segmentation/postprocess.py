"""Clean-up of the final label map (`clean_up`), in this order:

0. pieces of a bone label that aren't bone on the CT (a head rest, a positioning pad) are dropped, when the CT is given;
1. pieces far above or below where their structure lies (heights.json, from tools/learn_heights.py) take the model's
   second label, or background;
2. stray pieces of organs that should be one piece (the prototype's rule);
3. limb-girdle pieces on the wrong side of the spine take the other side's label;
4. a lung lobe's pieces lying in another lobe take that lobe's label;
5. pieces far from the rest of their structure are dropped (after 3 and 4, so a moved piece is relabelled, not dropped);
6. a stretch of rib carrying a neighbouring rib's number joins the rib it lies along.

`missing_organs` then says which major organs are missing though the scan covers them.

Each step judges its structures (a left/right pair together) on a thread pool: a structure's check reads and edits
only its own voxels (a pair's, its two structures'), so the order they run in can't change the map. The slow parts
(scipy's labelling and erosion, numpy's comparisons and indexing) let go of the GIL."""

import itertools
import json
import logging
import os
from collections.abc import Callable, Sequence
from concurrent.futures import ThreadPoolExecutor, wait
from pathlib import Path
from typing import NamedTuple, cast

import numpy as np
import SimpleITK as sitk
from scipy import ndimage
from scipy.spatial import cKDTree

from holo.processing.texturing import Tissue, tissue_of
from holo.segmentation import labels

log = logging.getLogger(__name__)

CONNECTIVITY = np.ones((3, 3, 3), bool)  # 26-connected: thin organs touch diagonally


def _pieces(region: np.ndarray, label_id: int) -> tuple[np.ndarray, int, np.ndarray]:
    """The structure's pieces in `region` (0 elsewhere), their count, and their sizes in voxels (index 0: 0)."""
    mask = region == label_id
    pieces, count = cast(tuple[np.ndarray, int], ndimage.label(mask, structure=CONNECTIVITY))
    return pieces, count, np.bincount(pieces[mask], minlength=count + 1)  # its own voxels: often few in the box


Box = tuple[slice, ...]

THREADS = min(8, os.cpu_count() or 1)  # more gives little: one large structure takes most of a step's time
_pool: ThreadPoolExecutor | None = None


def _each[T, R](check: Callable[[T], R], items: Sequence[T], size: Callable[[T], int]) -> list[R]:
    """`check` on each item on the thread pool, the largest (`size`) first; the results in `items`' order. When a check
    raises, the checks not yet started are cancelled and the running ones finished before it is raised again: they edit
    the caller's arrays."""
    if THREADS == 1 or len(items) <= 1:
        return [check(item) for item in items]
    global _pool
    if _pool is None:
        _pool = ThreadPoolExecutor(THREADS, thread_name_prefix="clean-up")
    futures = {i: _pool.submit(check, items[i]) for i in sorted(range(len(items)), key=lambda i: -size(items[i]))}
    try:
        return [futures[i].result() for i in range(len(items))]
    except BaseException:
        for future in futures.values():
            future.cancel()
        wait(futures.values())
        raise


def _volume(box: Box) -> int:
    return int(np.prod([s.stop - s.start for s in box]))


def _union(boxes: list[Box]) -> Box:
    return tuple(slice(min(b[d].start for b in boxes), max(b[d].stop for b in boxes)) for d in range(len(boxes[0])))


def _overlap(a: Box, b: Box) -> Box | None:
    """Where two boxes (indices in the whole array) overlap; None when they don't."""
    both = tuple(slice(max(x.start, y.start), min(x.stop, y.stop)) for x, y in zip(a, b, strict=True))
    return None if any(s.start >= s.stop for s in both) else both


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
        ways, a lobe's pieces to two lobes); the structures involved are found again when next asked for."""
        taken = [(label_id, *self(label_id)[:2], which, to) for label_id, which, to in moves]
        given, gone = [], {}  # gone: structure → (its box, pieces, every piece it gave)
        for label_id, box, pieces, which, to in taken:
            self.array[box][which[pieces]] = to
            parts = ndimage.find_objects(pieces)
            given.append((to, _within(box, _union([p for p, w in zip(parts, which[1:], strict=True) if w]))))
            _, _, all_gone = gone.get(label_id, (box, pieces, np.zeros_like(which)))
            gone[label_id] = (box, pieces, all_gone | which)
        for label_id, (box, pieces, which) in gone.items():
            self._found.pop(label_id)
            if which[1:].all():
                del self.boxes[label_id]
            else:
                parts = ndimage.find_objects(pieces)
                self.boxes[label_id] = _within(box, _union([p for p, w in zip(parts, which[1:], strict=True) if not w]))
        for to, box in given:
            self.gained(to, box)

    def gained(self, label_id: int, box: Box) -> None:
        """The structure was given voxels filling out `box`: its pieces are found again when next asked for."""
        self._found.pop(label_id, None)
        self.boxes[label_id] = _union([self.boxes.get(label_id, box), box])

    def size(self, label_id: int) -> int:
        """Voxels in the structure's box: how long checking it takes, roughly."""
        return _volume(self.boxes[label_id])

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


def _centres(pieces: np.ndarray, count: int) -> np.ndarray:
    """Each piece's centre [count, 3] (numpy index in `pieces`): `ndimage.center_of_mass` over the pieces' own
    voxels, not the whole box (a structure may fill a thousandth of its box), with the same sums in the same order."""
    where = np.nonzero(pieces)
    piece = pieces[where]
    voxels = np.bincount(piece, minlength=count + 1)[1:]
    return np.stack([np.bincount(piece, axis, count + 1)[1:] for axis in where], axis=1) / voxels[:, None]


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
    """Stray pieces of single-piece organs set to background, in place (`found`: the map's pieces, kept up to date).
    An organ with parts in the map (the heart's chambers, from an add-on) is judged with them: what's left of the
    heart is a shell in many pieces, each joined to the chambers."""
    found = found or Pieces(array)

    def check(label_id: int) -> None:
        box, pieces, count, sizes = found(label_id)
        if count <= 1:
            return
        if parts := sorted((labels.family(label_id) - {label_id}) & found.boxes.keys()):
            sizes = _sizes_with_parts(array, label_id, parts, found, box, pieces, count)
        stray = sizes < STRAY_FRACTION * sizes.max()
        stray[0] = False
        if stray.any():
            found.drop(label_id, stray)

    _each(check, sorted(SINGLE_PIECE_IDS & found.boxes.keys()), found.size)


def _sizes_with_parts(
    array: np.ndarray, label_id: int, parts: list[int], found: Pieces, box: Box, pieces: np.ndarray, count: int
) -> np.ndarray:
    """Per piece of the organ (index 0: 0), the voxels of the piece of organ-and-parts it lies in. Reads the parts'
    voxels, which this step never changes (parts aren't single-piece organs)."""
    whole = _union([box, *(found.boxes[part] for part in parts)])
    together, _ = ndimage.label(np.isin(array[whole], [label_id, *parts]), structure=CONNECTIVITY)
    within = tuple(slice(b.start - w.start, b.stop - w.start) for b, w in zip(box, whole, strict=True))
    joined = np.zeros(count + 1, np.int64)
    joined[pieces[pieces > 0]] = together[within][pieces > 0]  # each piece lies in one piece of the whole
    sizes = np.bincount(together.ravel())[joined]
    sizes[0] = 0
    return sizes


# ---------------------------------------------------------------- not bone

BONE_IDS = frozenset(i for i, label in labels.BY_ID.items() if tissue_of(label.name) == Tissue.bone)
# A bone piece whose median CT value is below this is foam or air, not bone. On the 89 TotalSegmentator scans
# (eval55, bone_pieces) the only pieces below it were 3 outside every reference structure (head rests at -183 and
# -228 HU, a 0.8 mL "T1" at -810); the lowest real bone was a fatty-marrow humerus at -61 HU.
NOT_BONE_HU = -120.0


def remove_non_bone_pieces(array: np.ndarray, ct: np.ndarray, grid: sitk.Image, found: Pieces | None = None) -> None:
    """Pieces of bone labels whose median CT value (`ct`, same shape) is below NOT_BONE_HU set to background, in
    place."""
    found = found or Pieces(array)
    dropped: dict[int, int] = {}

    def check(label_id: int) -> None:
        box, pieces, count, sizes = found(label_id)
        # The median is under NOT_BONE_HU exactly when over half the piece's voxels are (sorting each piece's values,
        # ndimage.median, took 14 s on a 0.5 mm head-and-neck scan). A tie (an even piece, half of it under) depends on
        # the two middle values: those few pieces get their true median, from their own voxels (ndimage.median sorts
        # every voxel it is given, whichever pieces are asked for).
        values = ct[box]
        under = np.bincount(pieces[(pieces > 0) & (values < NOT_BONE_HU)], minlength=count + 1)
        which = 2 * under > sizes
        tied = np.flatnonzero((2 * under == sizes) & (sizes > 0))
        if tied.size:
            in_tied = np.isin(pieces, tied)
            which[tied] = np.asarray(ndimage.median(values[in_tied], pieces[in_tied], tied)) < NOT_BONE_HU
        which[0] = False
        if which.any():
            dropped[label_id] = int(found.drop(label_id, which).sum())

    _each(check, sorted(BONE_IDS & found.boxes.keys()), found.size)
    if dropped:
        log.info("Not bone: mL dropped %s", _ml(grid, dropped))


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

    def height(level: int) -> float | None:
        """The vertebra's height (its largest piece's centre); None when it's missing or a fragment."""
        vertebra = SPINE[level]
        box = boxes[vertebra - 1]
        assert box is not None
        pieces, _, sizes = _pieces(array[box], vertebra)
        if sizes.max() < min_voxels:
            return None
        centre = np.array(ndimage.center_of_mass(pieces == sizes.argmax())) + [s.start for s in box]
        return float(axes @ centre + offset)

    present = [level for level, vertebra in enumerate(SPINE) if boxes[vertebra - 1] is not None]
    measured = _each(height, present, lambda level: _volume(cast(Box, boxes[SPINE[level] - 1])))
    points = [(h, level) for h, level in zip(measured, present, strict=True) if h is not None]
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

    def reaches_out(label_id: int) -> bool:
        """Whether its box reaches past the range (plus the margin); if not, no piece can lie wholly outside, so its
        pieces needn't be found (most structures)."""
        low, high = HEIGHTS[label_id]
        reach = to_level(scale, _corners(found.boxes[label_id]) @ axes + offset)
        return bool(reach.min() < low - MARGIN_LEVELS or reach.max() > high + MARGIN_LEVELS)

    def check(label_id: int) -> tuple[int, Box, np.ndarray] | None:
        """The voxels it loses, as a mask over their own box; None when none."""
        low, high = HEIGHTS[label_id]
        box, pieces, count, sizes = found(label_id)
        # each piece's height range, from its box corners (voxel centres): exact when the grid isn't tilted
        parts = ndimage.find_objects(pieces)
        levels = to_level(scale, _corners(box, parts) @ axes + offset)
        margin = np.full(count, MARGIN_LEVELS)
        margin[sizes.argmax() - 1] = MARGIN_LARGEST
        out = np.r_[False, (levels.max(axis=1) < low - margin) | (levels.min(axis=1) > high + margin)]
        if not out.any():
            return None
        sub = _union([part for part, gone in zip(parts, out[1:], strict=True) if gone])
        return int(sizes[out].sum()), _within(box, sub), found.drop(label_id, out, parts)[sub]

    def give(lost: tuple[Box, np.ndarray]) -> tuple[np.ndarray, list[tuple[int, Box]]]:
        """Second labels for one structure's dropped voxels: voxels given per label, and each label's box gained."""
        box, voxels = lost
        new = second[box][voxels]
        array[box][voxels] = new
        given = np.zeros(voxels.shape, new.dtype)
        given[voxels] = new
        gained = [(i + 1, _within(box, sub)) for i, sub in enumerate(ndimage.find_objects(given)) if sub]
        return np.bincount(new), gained

    checked = [label_id for label_id in sorted(HEIGHTS.keys() & found.boxes.keys()) if reaches_out(label_id)]
    dropped: dict[int, int] = {}
    lost = []  # (box, voxels) of each structure's dropped pieces
    for label_id, result in zip(checked, _each(check, checked, found.size), strict=True):
        if result is not None:
            dropped[label_id] = result[0]
            lost.append(result[1:])
    relabelled: dict[int, int] = {}
    if second is not None:  # given after every structure is judged; each structure's voxels are its own
        for counts, gained in _each(give, lost, lambda item: item[1].size):
            for i, n in enumerate(counts[1:], start=1):
                if n:
                    relabelled[i] = relabelled.get(i, 0) + int(n)
            for label_id, box in gained:
                found.gained(label_id, box)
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

    def weighted(label_id: int) -> tuple[np.ndarray, int]:
        """Its voxels' count, and their centre times it."""
        box = boxes[label_id]
        mask = array[box] == label_id
        n = int(np.count_nonzero(mask))
        return n * (np.array(ndimage.center_of_mass(mask)) + [s.start for s in box]), n

    present = [label_id for label_id in MIDLINE_IDS if label_id in boxes]
    total, count = np.zeros(3), 0
    for centre, n in _each(weighted, present, lambda label_id: _volume(boxes[label_id])):  # summed in order
        total += centre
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

    def reach(label_id: int) -> tuple[float, float]:
        """The structure's extent (mm left of the midline): its piece centres lie within it."""
        x = _corners(boxes[label_id]) @ axes + offset - midline
        return x.min(), x.max()

    def check(pair: tuple[int, int]) -> dict[int, int]:
        """One pair: its swaps made; the voxels each structure gave the other."""
        centred: dict[int, np.ndarray] = {}  # id → piece centres (mm left of the midline)

        def pieces_of(label_id: int) -> tuple[np.ndarray, np.ndarray]:
            """Only when needed, before any of the pair's flips: sizes, centres."""
            box, pieces, count, sizes = found(label_id)
            if label_id not in centred:
                centred[label_id] = (_centres(pieces, count) + [s.start for s in box]) @ axes + offset - midline
            return sizes, centred[label_id]

        def on_side(label_id: int, side_left: bool) -> bool:
            """Whether the structure has a piece centred on that side."""
            low, high = reach(label_id)
            if (low > 0) if side_left else (high <= 0):
                return True
            if (high <= 0) if side_left else (low > 0):
                return False
            return bool(np.any((pieces_of(label_id)[1] > 0) == side_left))

        left, right = pair
        flips, swapped = [], {}  # flips applied once both are judged, on the pieces as they were
        for label_id, partner, is_left in ((left, right, True), (right, left, False)):
            if label_id not in boxes:
                continue
            low, high = reach(label_id)
            if (low >= -SIDE_MM) if is_left else (high <= SIDE_MM):
                continue  # no piece centred that far on the other side
            sizes, x = pieces_of(label_id)
            wrong = x < -SIDE_MM if is_left else x > SIDE_MM
            if not wrong.any():
                continue
            if partner in boxes and not on_side(label_id, is_left) and on_side(partner, not is_left):
                continue  # both on one side
            flip = np.r_[False, wrong]
            flips.append((label_id, flip, partner))
            swapped[label_id] = int(sizes[flip].sum())
        found.relabel(flips)
        return swapped

    def size(pair: tuple[int, int]) -> int:
        return sum(found.size(label_id) for label_id in pair if label_id in boxes)

    swapped = {k: v for part in _each(check, SIDE_PAIRS, size) for k, v in part.items()}
    if swapped:
        log.info("Left/right: mL given the other side's label %s", _ml(grid, swapped))
    return _ml(grid, swapped)


# ---------------------------------------------------------------- lobe pieces

LUNG_LOBES = tuple(
    labels.id_of(name)
    for name in ("left lung upper lobe", "left lung lower lobe", "right lung upper lobe", "right lung middle lobe",
                 "right lung lower lobe")
)  # fmt: skip
LOBE_SHARE = 0.5  # a lobe's piece takes another lobe's label when that lobe is at least this share of all around it


def relabel_lobe_pieces(array: np.ndarray, grid: sitk.Image, found: Pieces | None = None) -> dict[str, float]:
    """Pieces of a lung lobe other than its largest that lie in another lobe (that lobe is at least LOBE_SHARE of the
    voxels touching the piece, unlabelled ones included) take that lobe's label, in place; returns the mL relabelled per lobe they came
    from. The model's fissures are where it is least sure: a stretch of one lobe across the fissure is the neighbour's
    tissue, and as its own label it floats in 3D. All lobes are judged on the map as it was, then relabelled at once."""
    found = found or Pieces(array)
    lobes = [label_id for label_id in LUNG_LOBES if label_id in found.boxes]

    def check(label_id: int) -> list[tuple[int, np.ndarray, int]]:
        """The lobe's moves: (lobe, its pieces going to that lobe, the lobe they go to)."""
        box, pieces, count, sizes = found(label_id)
        if count <= 1:
            return []
        main = int(sizes.argmax())
        moves: dict[int, np.ndarray] = {}
        for index, part in enumerate(ndimage.find_objects(pieces), start=1):
            if index == main or part is None:
                continue
            # the piece's box in the whole map, one voxel wider (its neighbours can lie outside the lobe's box)
            around = tuple(
                slice(max(b.start + p.start - 1, 0), min(b.start + p.stop + 1, n))
                for b, p, n in zip(box, part, array.shape, strict=True)
            )
            piece = np.zeros([s.stop - s.start for s in around], bool)
            inner = tuple(slice(b.start + p.start - a.start, b.start + p.stop - a.start)
                          for b, p, a in zip(box, part, around, strict=True))  # fmt: skip
            piece[inner] = pieces[part] == index
            # unlabelled voxels count too: a piece in empty space touching a lobe at one edge isn't inside it
            touching_it = array[around][ndimage.binary_dilation(piece, structure=CONNECTIVITY) & ~piece]
            ids, counts = np.unique(touching_it, return_counts=True)
            best = int(ids[counts.argmax()])
            if best != label_id and best in LUNG_LOBES and counts.max() >= LOBE_SHARE * touching_it.size:
                moves.setdefault(best, np.zeros(count + 1, bool))[index] = True
        return [(label_id, which, to) for to, which in moves.items()]

    moves = [move for part in _each(check, lobes, found.size) for move in part]
    moved = {}
    for label_id, which, _ in moves:
        moved[label_id] = moved.get(label_id, 0) + int(found(label_id)[3][which].sum())
    found.relabel(moves)
    if moved:
        log.info("Lobe pieces: mL given the surrounding lobe's label %s", _ml(grid, moved))
    return _ml(grid, moved)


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

    def wide(label_id: int) -> bool:
        """Whether two of its voxels can be that far apart; if not, its pieces needn't be found."""
        box = found.boxes[label_id]
        return bool(
            np.linalg.norm([(s.stop - s.start - 1) * mm for s, mm in zip(box, spacing, strict=True)]) > DISTANT_MM
        )

    def check(label_id: int) -> int:
        """The voxels it loses."""
        _, pieces, count, sizes = found(label_id)
        if count <= 1:
            return 0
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
        if not far.any():
            return 0
        found.drop(label_id, far)
        return int(sizes[far].sum())

    def check_and_let_go(label_id: int) -> int:
        try:
            return check(label_id)
        finally:
            found.forget(frozenset({label_id}))

    checked = [label_id for label_id in sorted(found.boxes.keys() - skip) if wide(label_id)]
    found.forget(frozenset(found.boxes.keys() - skip - set(checked)))  # never that far apart: not needed either
    lost = _each(check_and_let_go, checked, found.size)
    dropped = {label_id: n for label_id, n in zip(checked, lost, strict=True) if n}
    if dropped:
        log.info("Distant pieces: mL dropped %s", _ml(grid, dropped))
    return _ml(grid, dropped)


# ---------------------------------------------------------------- all of it


# Each side's ribs, top to bottom: a rib's neighbours are the ones above and below it on the same side.
RIBS = {side: [labels.id_of(f"{side} rib {n}") for n in range(1, 13)] for side in ("left", "right")}


def renumber_rib_stretches(array: np.ndarray) -> int:
    """A piece of a rib that isn't that rib's largest, and touches the largest piece of the rib above or below it (same
    side), takes that rib's number (the one it touches over more voxels, if both), in place; returns how many pieces
    moved. All decided on the map as it was, then applied. (A piece never touches the rest of its own rib: it would be
    one piece with it.)

    The model sometimes gives a stretch of one rib the next rib's number: the rib then shows a gap (that stretch is
    meshed with the other rib) and the other rib a stray piece. Measured on 89 TotalSegmentator scans averaged into
    5 mm slices (cream), after the rest of the clean-up: ribs in pieces 14.1% -> 5.2%, rib Dice 0.8706 -> 0.8756; 120
    ribs better by 0.01 or more, 5 worse. Filling the gaps left between a rib's pieces was tried and dropped: most of
    what it filled lay outside the rib."""
    boxes = ndimage.find_objects(array, max_label=max(max(ids) for ids in RIBS.values()))
    mains: dict[int, tuple[Box, np.ndarray]] = {}

    def main_piece(label_id: int) -> tuple[Box, np.ndarray]:
        """The rib's largest piece: its box, and the piece in it."""
        if label_id not in mains:
            box = cast(Box, boxes[label_id - 1])
            pieces, _, sizes = _pieces(array[box], label_id)
            mains[label_id] = box, pieces == sizes.argmax()
        return mains[label_id]

    moves: list[tuple[np.ndarray, int]] = []
    for ids in RIBS.values():
        for index, label_id in enumerate(ids):
            if boxes[label_id - 1] is None:
                continue
            neighbours = [ids[i] for i in (index - 1, index + 1) if 0 <= i < len(ids) and boxes[ids[i] - 1] is not None]
            if not neighbours:
                continue
            box = tuple(slice(max(0, s.start - 1), s.stop + 1) for s in cast(Box, boxes[label_id - 1]))
            region = array[box]
            pieces, count, sizes = _pieces(region, label_id)
            if count < 2:
                continue
            near = {}  # each neighbour's largest piece, within this box
            for other in neighbours:
                other_box, piece = main_piece(other)
                overlap = _overlap(box, other_box)
                if overlap is None:
                    continue
                mask = np.zeros(region.shape, bool)
                mask[tuple(slice(o.start - b.start, o.stop - b.start) for o, b in zip(overlap, box, strict=True))] = (
                    piece[
                        tuple(
                            slice(o.start - b.start, o.stop - b.start) for o, b in zip(overlap, other_box, strict=True)
                        )
                    ]
                )
                near[other] = mask
            if not near:
                continue
            largest = int(sizes.argmax())
            for number in range(1, count + 1):
                if number == largest:
                    continue
                piece = pieces == number
                ring = ndimage.binary_dilation(piece, CONNECTIVITY) & ~piece
                touches = {other: int(np.count_nonzero(ring & mask)) for other, mask in near.items()}
                other = max(touches, key=touches.__getitem__)
                if touches[other] > 0:
                    moves.append((np.argwhere(piece) + [s.start for s in box], other))
    for where, other in moves:
        array[tuple(where.T)] = other
    if moves:
        log.info("Ribs: %d stretches given the number of the rib they lie along", len(moves))
    return len(moves)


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
    ct: sitk.Image | None = None,
) -> Cleaned:
    """The label map cleaned (the module's steps, in order), same geometry. No `scale`: no height check. No `midline`:
    this map's own, once the height check and stray rule have run. `second`: the model's second labels on this grid,
    for the pieces the height check drops. `exempt`: ids the distance rule leaves alone. `ct`: the scan, on any grid
    (resampled to this one), for the not-bone step; none: that step is skipped."""
    array = sitk.GetArrayFromImage(label_map)  # a copy, edited in place
    found = Pieces(array)  # shared by the steps: each structure's pieces found once
    if ct is not None:
        if not _same_grid(ct, label_map):
            ct = sitk.Resample(ct, label_map, sitk.Transform(), sitk.sitkLinear, -1024.0, sitk.sitkFloat32)
        remove_non_bone_pieces(array, sitk.GetArrayViewFromImage(ct), label_map, found)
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
    relabel_lobe_pieces(array, label_map, found)
    remove_distant_pieces(array, label_map, exempt, found)
    renumber_rib_stretches(array)
    cleaned = sitk.GetImageFromArray(array)
    cleaned.CopyInformation(label_map)
    return Cleaned(cleaned, dropped, midline)


def _same_grid(a: sitk.Image, b: sitk.Image) -> bool:
    return a.GetSize() == b.GetSize() and all(
        np.allclose(x, y)
        for x, y in (
            (a.GetOrigin(), b.GetOrigin()),
            (a.GetSpacing(), b.GetSpacing()),
            (a.GetDirection(), b.GetDirection()),
        )
    )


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
    boxes = ndimage.find_objects(array)
    min_voxels = MISSING_ML * 1000 / np.prod(label_map.GetSpacing())
    missing = []
    for organ, label_id in zip(MAJOR_ORGANS, ids, strict=True):
        low, high = HEIGHTS.get(label_id, (-np.inf, np.inf))
        if low < top or high > bottom:  # open bounds never fit
            continue
        members = [i for i in labels.family(label_id) if i <= len(boxes) and boxes[i - 1] is not None]  # with parts
        if sum(np.count_nonzero(array[boxes[i - 1]] == i) for i in members) < min_voxels:
            missing.append(organ)
    return missing
