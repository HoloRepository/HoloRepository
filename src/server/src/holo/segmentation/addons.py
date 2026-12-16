"""Add-ons that refine the base label map with TotalSegmentator models, looked up by name."""

import itertools
import logging
import math
import os
import shutil
import time
from abc import ABC, abstractmethod
from collections.abc import Collection, Iterator, Sequence
from concurrent.futures import Future, ThreadPoolExecutor
from contextlib import contextmanager
from importlib.metadata import version
from pathlib import Path
from typing import TYPE_CHECKING, Any, ClassVar

import nibabel as nib
import numpy as np
import SimpleITK as sitk
from scipy import ndimage

from holo.ct_input import ras_affine
from holo.devices import Device
from holo.segmentation import labels
from holo.segmentation.postprocess import CONNECTIVITY, STRAY_FRACTION
from holo.settings import data_dir, totalseg_license

# TotalSegmentator keeps its weights and config under this folder; set before any of its modules is imported.
os.environ["TOTALSEG_HOME_DIR"] = str(data_dir() / "totalsegmentator")

from totalsegmentator.config import (
    get_totalseg_dir,
    get_weights_dir,
    has_valid_license_offline,
    set_license_number,
    setup_nnunet,
    setup_totalseg,
)
from totalsegmentator.libs import download_pretrained_weights
from totalsegmentator.map_tasks_config import DEFAULT_CONFIG, TASK_CONFIGS, TASK_ID_WEIGHTS_CONFIGS
from totalsegmentator.map_to_binary import class_map

if TYPE_CHECKING:
    import torch
    from nnunetv2.inference.predict_from_raw_data import nnUNetPredictor

setup_nnunet()  # points nnU-Net at those weights (its nnUNet_* variables)

log = logging.getLogger(__name__)

# TotalSegmentator names → shared names of the organs the add-ons are cropped around.
CROP_ORGAN = {
    "kidney_left": "left kidney",
    "kidney_right": "right kidney",
    "liver": "liver",
    "spleen": "spleen",
    "colon": "colon",
    "heart": "heart",
    "brain": "brain",
    "skull": "skull",
    "lung_upper_lobe_left": "left lung upper lobe",
    "lung_lower_lobe_left": "left lung lower lobe",
    "lung_upper_lobe_right": "right lung upper lobe",
    "lung_middle_lobe_right": "right lung middle lobe",
    "lung_lower_lobe_right": "right lung lower lobe",
    "clavicula_left": "left clavicula",
    "clavicula_right": "right clavicula",
    **{f"vertebrae_{level}": f"vertebrae {level}" for level in ("C1", "C5", "T1", "T4")},
}
MIN_ML = 2.0  # an add-on runs only when one of its main organs reaches this volume in the base map (as the demo)
# An add-on's pieces under this volume are left out: specks (the lung model leaves ~100 per scan, 0.5-5 mL in all).
MIN_PIECE_ML = 0.05
# An add-on's labels back onto the CT's grid: each label resampled linearly on its own, in its box (TotalSegmentator's
# higher_order_resampling), not nearest-neighbour, which leaves blocky edges on scans finer than the model's grid.
# HaN-Seg (42 scans, cream): optic nerves +0.02 Dice, eyes, parotids and brainstem +0.002, submandibular glands -0.008;
# TotalSegmentator's structures unchanged; a few seconds per job.
SMOOTH_LABELS = True
RESAMPLE_THREADS = 4
FILL_MM = 10.0  # `fills`: how far the organ's voxels beyond its structures may be given to the nearest one

# Add-ons of one TotalSegmentator task (the venous sinuses and the brain regions) share its model, and inside
# `sharing_runs` (one job) its labels: the second add-on reads the first one's run instead of running the model again.
_PREDICTORS: dict[tuple[str, str], nnUNetPredictor] = {}  # (task, torch device) → the model, loaded on first use
_RUNS: dict[str, tuple[sitk.Image, sitk.Image]] | None = None  # task → (the CT it ran on, its labels)
# The last label map's structure boxes (find_objects): an add-on's volume check, crop and reach each needed them, and
# each search went over the whole scan (about 1 s on a 0.5 mm one, cream). Kept with the map, checked by identity.
_BOXES: tuple[sitk.Image, list[tuple[slice, ...] | None]] | None = None
# Inside `sharing_runs`, each reach is measured from the main organs as the base model found them (`_BASE`, the map
# before any add-on), not as earlier add-ons left them: the lung vessels carve the lobes, and the airway wall's reach
# measured from what was left would lose the hilum. So one job's reach is the same whichever add-ons ran before, and
# the last one (main organs, reach_mm → [Z, Y, X] bool) is kept for the next add-on of the same organs: the airway
# wall's is the lung vessels', 4.8 s on a 0.5 mm chest CT (cream). Decided 2026-12-14. Let go of with the job.
_BASE: sitk.Image | None = None
_NEAR: tuple[tuple[frozenset[int], float], np.ndarray] | None = None


_BASE_BOXES: list[tuple[slice, ...] | None] | None = None  # the base map's, kept beside the last map's

# Add-on models run at once per device type, each on its crop of the base map, while the job merges their labels in
# ADDONS order: the GPU is kept busy through the others' resampling and merging, a third of an add-on's time. Every
# add-on on 33 public scans (cream, Quadro RTX 6000, 2026-12-15): job 55.6 s one at a time, 41.5 s two at once, 38.9 s
# three at once; labels the same (Dice within 0.0003), peak GPU memory the same (the base model's). At most twice that
# many runs wait to be merged. Over many jobs in one process the extra threads made glibc keep more freed memory
# (28.6 GB held after 50 jobs, against 21.4 GB one at a time); holo.memory's cap on malloc's arenas brings that to
# 16-18 GB, and MALLOC_ARENA_MAX=2 where the server starts to 12.9 GB. Elsewhere one at a time: a CPU has no idle time to fill, and PyTorch's MPS aborts the whole process
# when used from several threads (MPSGraph, Apple silicon Mac). XPU ran 3 at once safely (Arc 140V laptop, 5 scans,
# labels identical) but no faster than its own run-to-run drift, with RAM up 1.4 GB on a machine left 0.1 GB free: to
# be tried again on the project's laptops.
ADDON_WORKERS: dict[str, int] = {"cuda": 3}
_AHEAD: _Ahead | None = None  # inside `sharing_runs` with add-ons to run: their models, run ahead of their merges


def boxes_of(label_map: sitk.Image) -> list[tuple[slice, ...] | None]:
    """`ndimage.find_objects` of the map ([Z, Y, X]; index = id - 1), found once per map (the base map's kept too)."""
    global _BOXES, _BASE_BOXES
    if label_map is _BASE and _BASE is not None:
        if _BASE_BOXES is None:
            _BASE_BOXES = ndimage.find_objects(sitk.GetArrayViewFromImage(label_map))
        return _BASE_BOXES
    if _BOXES is None or _BOXES[0] is not label_map:
        _BOXES = (label_map, ndimage.find_objects(sitk.GetArrayViewFromImage(label_map)))
    return _BOXES[1]


@contextmanager
def sharing_runs(
    base: sitk.Image | None = None, ct: sitk.Image | None = None, ahead: Sequence[TotalSegmentatorAddOn] = ()
) -> Iterator[None]:
    """Each task's model runs once per CT inside (the pipeline: one job's add-ons), and each reach is measured from
    `base` (the map before any add-on; None: from the map each add-on is given); its labels, the last map's boxes and
    the last reach are let go after. With `ct`, `base` and `ahead` (the add-ons to run, in order), their models run
    ahead on `ct`, ADDON_WORKERS at once, each cropped on `base`; each add-on still merges in turn."""
    global _RUNS, _BOXES, _NEAR, _BASE, _BASE_BOXES, _AHEAD
    _RUNS, _BASE = {}, base
    if ct is not None and base is not None and ahead:
        try:
            _AHEAD = _Ahead(ct, base, ahead)
        except Exception:  # the add-ons still run, one at a time, and each still fails on its own
            log.warning("Add-on models can't run ahead in this job: running them one at a time", exc_info=True)
    try:
        yield
    finally:
        if _AHEAD is not None:
            _AHEAD.close()
        _RUNS = _BOXES = _NEAR = _BASE = _BASE_BOXES = _AHEAD = None  # the boxes hold their maps: let go of them


def ran_ahead(task: str) -> tuple[float, float] | None:
    """Inside `sharing_runs`: for a task whose model ran ahead, its run's seconds and how long its add-on waited for it.
    The add-on's stage minus the wait plus the run is what it takes alone: what the time estimates learn."""
    if _AHEAD is None or task not in _AHEAD.model_seconds or task not in _AHEAD.waited:
        return None
    return _AHEAD.model_seconds[task], _AHEAD.waited[task]


class _Ahead:
    """One job's add-on models running ahead of their merges: at most ADDON_WORKERS at once and as many waiting to be
    merged, so finished labels (each the size of the CT) don't pile up. A model whose add-on was passed (skipped, or
    failed) is let go. One run per task: the add-ons of one model share it, as in `predict`."""

    def __init__(self, ct: sitk.Image, base: sitk.Image, addons: Sequence[TotalSegmentatorAddOn]) -> None:
        self.ct, self.base = ct, base
        device = next((a.device for a in addons if a.device is not None), None)
        workers = ADDON_WORKERS.get(device.type, 1) if device is not None else 1
        # one per task, in order, for the add-ons that will run (their main organs reach MIN_ML in the base map)
        first: dict[str, TotalSegmentatorAddOn] = {}
        for addon in addons:
            if addon.task not in first and addon.main_organ_ml(base) >= MIN_ML:
                first[addon.task] = addon
        self.waiting = list(first.values())
        self.order = list(first)
        self.running: dict[str, Future[sitk.Image]] = {}
        self.model_seconds: dict[str, float] = {}  # per task: its model's run, in its thread
        self.waited: dict[str, float] = {}  # per task: how long its add-on waited for that run
        self.pool = ThreadPoolExecutor(workers, thread_name_prefix="add-on") if workers > 1 and len(first) > 1 else None
        self.limit = 2 * workers
        self._top_up()

    def _top_up(self) -> None:
        while self.pool is not None and self.waiting and len(self.running) < self.limit:
            addon = self.waiting.pop(0)
            self.running[addon.task] = self.pool.submit(self._timed, addon)

    def _timed(self, addon: TotalSegmentatorAddOn) -> sitk.Image:
        start = time.perf_counter()
        try:
            return addon._predict_once(self.ct, self.base)
        finally:
            self.model_seconds[addon.task] = time.perf_counter() - start

    def take(self, task: str) -> Future[sitk.Image] | None:
        """The task's run, started ahead; None when it wasn't (run it now). Runs of tasks before it are let go, and
        neither it nor they start later."""
        if task not in self.order:
            return None
        done = self.order[: self.order.index(task) + 1]
        for passed in done[:-1]:
            if (future := self.running.pop(passed, None)) is not None:
                future.cancel()  # a run already going finishes, unread
        future = self.running.pop(task, None)
        self.waiting = [addon for addon in self.waiting if addon.task not in done]
        self._top_up()
        return future

    def close(self) -> None:
        if self.pool is not None:
            self.pool.shutdown(wait=True, cancel_futures=True)  # the GPU is the next job's once they're done


class AddOn(ABC):
    """Prepared once at startup; its model is loaded on each run."""

    @abstractmethod
    def prepare(self, device: Device) -> bool:
        """Download missing weights; False when they can't be had (the add-on is then unavailable)."""

    @abstractmethod
    def run(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image | None:
        """The merged label map, or None when skipped (organ under 2 mL)."""

    @abstractmethod
    def describe(self) -> dict[str, Any]:
        """TotalSegmentator version, task id and settings, for the job's run.json."""

    def hand_back(self, image: sitk.Image) -> sitk.Image:
        """`image` with the base model's voxels of this add-on's structures given to their parent organ: what a run
        does to the base map before writing its own; also applied to the second labels, which the height check falls
        back to, so it can't bring a replaced structure back."""
        return image

    def second_labels(self, image: sitk.Image) -> sitk.Image:
        """The model's second labels as this add-on leaves them usable: what the height check gives a dropped piece."""
        return self.hand_back(image)


class TotalSegmentatorAddOn(AddOn):
    """An add-on backed by one TotalSegmentator task, run with that task's own settings."""

    name: str
    task: str  # TotalSegmentator task name
    main: tuple[str, ...]  # shared names of the organs it is for: it runs when any of them reaches MIN_ML
    kept: ClassVar[
        dict[str, str]
    ]  # the task's structures written to the label map (TotalSegmentator name → shared name)
    # Base structures its voxels never replace (shared names, with their parts): the lung-vessel model calls the left
    # atrium "lung veins".
    never_over: ClassVar[tuple[str, ...]] = ()
    # None: it writes over anything but `never_over`. Otherwise only over these (with their parts), background, its own
    # structures and the organ each of them is a part of: chambers inside the heart or outside every organ, never over
    # the aorta or the lungs, so no neighbour loses voxels to it.
    writes_over: ClassVar[tuple[str, ...] | None] = None
    # An organ it splits into its structures: what the base map has of it beyond them goes to the nearest one within
    # FILL_MM, so no loose shell of the organ is left where the two models' outlines differ; further away, it's a
    # stray scrap of the base model's and goes. The organ itself is then left out of the map.
    fills: ClassVar[str | None] = None
    # ...and only when its structures cover at least this share of that organ (else the organ is kept beside them, and
    # that is logged): with a few found, the organ near them would become them and the rest would go without a trace.
    fill_share: ClassVar[float] = 0.0
    # Base structures it supersedes (shared name → one of its own shared names): their voxels become that structure.
    absorbs: ClassVar[dict[str, str]] = {}
    # Its structures' pieces (its own and absorbed) are kept only if they come this close (mm) to its main organs' main
    # pieces: a "lung vein" in the pelvis is a false positive. None: kept wherever they are (an add-on whose main
    # organs are landmarks for the crop, not the organ its structures lie in).
    reach_mm: ClassVar[float | None] = None
    # Its pieces under MIN_PIECE_ML are left to the base map (the lung model's specks); False keeps them all (a 4 mm
    # kidney cyst is real).
    drops_specks: ClassVar[bool] = True
    # Set per subclass from TotalSegmentator's task config, so an unknown name fails at import:
    config: dict[
        str, Any
    ]  # the task's settings over TotalSegmentator's defaults (trainer, resampling, model, folds, ...)
    task_id: int
    licensed: bool  # TotalSegmentator's weights need a licence number (README, "Add-ons")
    crop_ids: frozenset[int]  # shared ids of the organs the add-on is cropped around; empty: the whole scan
    margin: list[int]  # mm added around the crop on each axis (TotalSegmentator's crop_addon)
    outputs: dict[int, int]  # add-on label value → shared id (dropped labels left out)
    main_ids: frozenset[int]
    protected_ids: frozenset[int]
    allowed_ids: dict[int, frozenset[int]]  # with `writes_over`: shared id → the ids it may replace
    absorbed_ids: dict[int, int]

    def __init_subclass__(cls, **kwargs) -> None:
        super().__init_subclass__(**kwargs)
        cls.config = {**DEFAULT_CONFIG, **TASK_CONFIGS[cls.task]}
        cls.task_id = cls.config["task_id"]
        cls.licensed = bool(cls.config["commercial"])
        cls.crop_ids = frozenset(labels.id_of(CROP_ORGAN[name]) for name in cls.config["crop"] or ())
        cls.margin = list(cls.config["crop_addon"])
        classes = set(class_map[cls.task].values())
        if unknown := cls.kept.keys() - classes:
            raise KeyError(f"{cls.task} has no {sorted(unknown)}")
        cls.outputs = {
            value: labels.id_of(cls.kept[name]) for value, name in class_map[cls.task].items() if name in cls.kept
        }
        cls.main_ids = frozenset(labels.id_of(name) for name in cls.main)
        cls.protected_ids = labels.family(*(labels.id_of(name) for name in cls.never_over))
        if cls.writes_over is not None:
            shared = {0, *labels.family(*(labels.id_of(name) for name in cls.writes_over)), *cls.outputs.values()}
            cls.allowed_ids = {i: frozenset(shared | {*labels.ancestors(i)}) for i in cls.outputs.values()}
        if stray := set(cls.absorbs.values()) - set(cls.kept.values()):
            raise KeyError(f"{cls.name} absorbs into {sorted(stray)}, which it doesn't write")
        cls.absorbed_ids = {labels.id_of(base): labels.id_of(own) for base, own in cls.absorbs.items()}

    def __init__(self) -> None:
        self.device: Device | None = None
        # The last merge's reach (`reach_mm`): its main organs plus the reach, cropped to its box, with that box's
        # geometry (one empty voxel when nothing was near); None before a merge. Read by `second_labels`, after the
        # merge, in the same job.
        self.reach: sitk.Image | None = None
        # Whether the last merge filled the organ it `fills` (it does only when its own structures were written)
        self.filled = False

    def weights_dir(self) -> Path:
        return get_weights_dir() / TASK_ID_WEIGHTS_CONFIGS[self.task_id]["foldername"]

    def prepare(self, device: Device) -> bool:
        self.device = device
        folder = self.weights_dir()
        if self.licensed:
            use_licence_from_settings()
        if self.licensed and not _has_checkpoint(folder) and has_valid_license_offline()[0] != "yes":
            log.info("%s add-on unavailable: its weights need a TotalSegmentator licence (README, Add-ons)", self.name)
            return False
        if folder.is_dir() and not _has_checkpoint(folder):  # an interrupted download: fetch it again
            log.warning("%s add-on weights incomplete, downloading again: %s", self.name, folder)
            shutil.rmtree(folder)
        if not folder.is_dir():
            log.info("Downloading %s add-on weights (TotalSegmentator task %d)", self.name, self.task_id)
            start = time.perf_counter()
            try:
                download_pretrained_weights(self.task_id)
            except Exception, SystemExit:  # TotalSegmentator exits the process on a licence it rejects
                log.exception("%s add-on unavailable: weights download failed", self.name)
                return False
            log.info("Downloaded %s add-on weights in %.1f s", self.name, time.perf_counter() - start)
        if not _has_checkpoint(folder):
            log.error("%s add-on unavailable: no checkpoint in %s", self.name, folder)
            return False
        return True

    def main_organ_ml(self, label_map: sitk.Image) -> float:
        """Volume in mL of the largest main organ in the base map, with its parts (the heart's chambers): counted in
        each structure's own box, not over the whole scan."""
        array, boxes = sitk.GetArrayViewFromImage(label_map), boxes_of(label_map)

        def voxels(label_id: int) -> int:
            box = boxes[label_id - 1] if label_id <= len(boxes) else None
            return 0 if box is None else int(np.count_nonzero(array[box] == label_id))

        largest = max(sum(voxels(i) for i in labels.family(organ)) for organ in self.main_ids)
        return largest * float(np.prod(label_map.GetSpacing())) / 1000

    def crop_mask(self, label_map: sitk.Image, organ_ids: frozenset[int] | None = None) -> np.ndarray:
        """The crop organs' main pieces, [Z, Y, X] uint8 on the label map's grid. The add-ons run before clean-up, and
        a stray scrap far away (some "heart" in the pelvis) would stretch the crop over the whole scan: on a whole-body
        CT that made the add-ons 5-25 times slower. So, as clean-up does, each organ's pieces smaller than
        STRAY_FRACTION of its largest are left out; an organ in several real pieces (the colon) keeps them. An organ
        with parts (the heart and its chambers, from an add-on run before) is taken whole. `organ_ids`: other organs'
        main pieces instead of the crop organs'."""
        organ_ids = self.crop_ids if organ_ids is None else organ_ids
        mask = np.zeros(sitk.GetArrayViewFromImage(label_map).shape, np.uint8)
        if (found := self.main_pieces(label_map, organ_ids)) is not None:
            around, inside = found
            mask[around] = inside
        return mask

    def main_pieces(
        self, label_map: sitk.Image, organ_ids: frozenset[int]
    ) -> tuple[tuple[slice, ...], np.ndarray] | None:
        """`crop_mask` inside the organs' box only (nothing of it lies outside): (the box, the mask in it); None when
        none of the organs is there. A whole-scan mask took a second to make on a 0.5 mm CT."""
        if (around := self.organs_box(label_map, organ_ids)) is None:
            return None
        array = sitk.GetArrayViewFromImage(label_map)[around]
        inside = np.zeros(array.shape, np.uint8)
        boxes = dict(zip(itertools.count(1), boxes_of(label_map), strict=False))
        for organ_id in organ_ids:
            members = [i for i in labels.family(organ_id) if boxes.get(i) is not None]
            if not members:
                continue
            box = tuple(slice(min(boxes[i][a].start for i in members) - around[a].start,
                              max(boxes[i][a].stop for i in members) - around[a].start) for a in range(3))  # fmt: skip
            pieces, _ = ndimage.label(np.isin(array[box], members), structure=CONNECTIVITY)
            sizes = np.bincount(pieces.ravel())
            sizes[0] = 0
            inside[box][(sizes >= STRAY_FRACTION * sizes.max())[pieces]] = 1
        return around, inside

    def organs_box(self, label_map: sitk.Image, organ_ids: frozenset[int]) -> tuple[slice, ...] | None:
        """The box around these organs and their parts (`crop_mask`'s pieces lie inside it); None when none is there."""
        boxes = boxes_of(label_map)
        found = [boxes[i - 1] for organ in organ_ids for i in labels.family(organ) if i <= len(boxes) and boxes[i - 1]]
        if not found:
            return None
        return tuple(slice(min(b[a].start for b in found), max(b[a].stop for b in found)) for a in range(3))

    def near_main(self, label_map: sitk.Image) -> np.ndarray:
        """[Z, Y, X] bool: within `reach_mm` of the main organs' main pieces (all False when there are none). Inside
        `sharing_runs` with a base map, measured on that map (same grid), whatever `label_map` earlier add-ons left."""
        assert self.reach_mm is not None
        global _NEAR
        key = (self.main_ids, self.reach_mm)
        sharing = _RUNS is not None and _BASE is not None  # measured on the base map, so kept for the next one
        if sharing and _NEAR is not None and _NEAR[0] == key:
            return _NEAR[1]  # an add-on of the same organs and reach just worked it out, in this job
        if sharing:
            label_map = _BASE
        shape = sitk.GetArrayViewFromImage(label_map).shape
        near = np.zeros(shape, bool)
        if (found := self.main_pieces(label_map, self.main_ids)) is None:
            return near
        around, inside = found
        if not (boxes := [b for b in ndimage.find_objects(inside) if b is not None]):
            return near
        spacing = label_map.GetSpacing()[::-1]  # [Z, Y, X]
        box = tuple(
            slice(max(0, a.start + b.start - math.ceil(self.reach_mm / d)),
                  min(n, a.start + b.stop + math.ceil(self.reach_mm / d)))
            for a, b, d, n in zip(around, boxes[0], spacing, shape, strict=True)
        )  # the organs plus the reach: nothing outside it is near  # fmt: skip
        mask = np.zeros(tuple(b.stop - b.start for b in box), np.uint8)  # the main pieces in that box
        overlap = tuple(slice(max(a.start, b.start), min(a.stop, b.stop)) for a, b in zip(around, box, strict=True))
        mask[tuple(slice(o.start - b.start, o.stop - b.start) for o, b in zip(overlap, box, strict=True))] = inside[
            tuple(slice(o.start - a.start, o.stop - a.start) for o, a in zip(overlap, around, strict=True))
        ]
        organs = sitk.GetImageFromArray(mask)
        organs.SetSpacing(label_map.GetSpacing())
        # SimpleITK's distance map: multithreaded and float32 (scipy's EDT on a whole-body box takes GBs)
        distance = sitk.SignedMaurerDistanceMap(organs, insideIsPositive=False, squaredDistance=False,
                                                useImageSpacing=True)  # fmt: skip
        near[box] = sitk.GetArrayViewFromImage(distance) <= self.reach_mm
        if sharing:
            _NEAR = (key, near)
        return near

    def run(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image | None:
        ml = self.main_organ_ml(label_map)
        if ml < MIN_ML:
            log.info("%s add-on skipped: %s at %.1f mL (under %.0f mL)", self.name, " / ".join(self.main), ml, MIN_ML)
            return None
        return self.merge(label_map, self.predict(ct, label_map))

    def hand_back_lut(self, size: int) -> np.ndarray:
        """`hand_back` as a lookup table over ids 0..size-1: its structures to their parent, absorbed ones to its own."""
        lut = np.arange(size, dtype=np.uint16)
        for shared_id in self.outputs.values():
            if (parent := labels.BY_ID[shared_id].parent) is not None:
                lut[shared_id] = parent
        absorbed = np.arange(size, dtype=np.uint16)
        for base_id, own_id in self.absorbed_ids.items():
            absorbed[base_id] = own_id
        return absorbed[lut]

    def second_lut(self, size: int) -> np.ndarray:
        """`second_labels` as a lookup table: handed back, and the organ it `fills` to background (if it did)."""
        lut = self.hand_back_lut(size)
        if self.filled:
            lut[lut == labels.id_of(self.fills)] = 0
        return lut

    def handed_back(self, label_map: sitk.Image) -> np.ndarray:
        """`hand_back` of the map as a new array, changed only inside the boxes of the ids it changes (most add-ons
        change none of the map's: the table over the whole map took 0.8 s per add-on on a 0.5 mm CT)."""
        original = sitk.GetArrayViewFromImage(label_map)
        merged = original.copy()
        boxes = boxes_of(label_map)
        lut = self.hand_back_lut(lut_size(original))
        for label_id in np.flatnonzero(lut != np.arange(len(lut))):
            if label_id <= len(boxes) and (box := boxes[label_id - 1]) is not None:
                # read from the map, not from what's been changed: an id handed to one that's handed on stays put
                merged[box][original[box] == label_id] = lut[label_id]
        return merged

    def hand_back(self, image: sitk.Image) -> sitk.Image:
        array = sitk.GetArrayViewFromImage(image)
        # one pass over the scan (a pass per structure took seconds on a fine head-and-neck CT)
        lut = self.hand_back_lut(lut_size(array))
        handed = sitk.GetImageFromArray(lut[array].astype(array.dtype, copy=False))
        handed.CopyInformation(image)
        return handed

    def second_labels(self, image: sitk.Image) -> sitk.Image:
        """Handed back, and without the organ it `fills`: the map has none of it left, so a dropped piece given it
        would bring a plain heart back beside the chambers. The structures it took over are kept only within its
        reach, as its merge kept them."""
        return second_labels([self], image)

    def merge(self, label_map: sitk.Image, output: sitk.Image) -> sitk.Image:
        """The base map with the add-on's structures replaced by its own: base voxels of those structures go back to
        their parent organ (NV-Segment-CT's kidney cysts → kidney), structures it supersedes become its own, then the
        add-on's voxels are written over, except on the structures it never replaces, its pieces under MIN_PIECE_ML
        (left to the base map) and, with `reach_mm`, pieces that don't come that close to its main organs. With
        `writes_over`, only over those, background and its own structures' organs."""
        merged = self.handed_back(label_map)
        found = sitk.GetArrayViewFromImage(output)
        # Each structure is checked inside its own box only: its pieces can't leave it, and checking the whole scan
        # per structure made a 19-structure add-on's merge take a minute on a fine head-and-neck CT.
        boxes = ndimage.find_objects(found)
        min_voxels = MIN_PIECE_ML * 1000 / float(np.prod(label_map.GetSpacing()))
        near = None if self.reach_mm is None else self.near_main(label_map)
        if near is not None:  # absorbed base pieces far from the organ go: the base model's false positives
            self.reach = _cropped(near, label_map) if self.absorbed_ids else None
            map_boxes = boxes_of(label_map)
            for own_id in set(self.absorbed_ids.values()):
                ids = [i for i, own in self.absorbed_ids.items() if own == own_id] + [own_id]
                if (box := _union([map_boxes[i - 1] for i in ids if i <= len(map_boxes)])) is None:
                    continue
                region = merged[box]  # a view: written through
                absorbed = region == own_id
                region[absorbed & ~touching(absorbed, near[box])] = 0
        written = 0  # voxels of its own structures, past the filters
        for value, shared_id in self.outputs.items():  # dropped labels (liver tumour) leave the base as it is
            if value > len(boxes) or (box := boxes[value - 1]) is None:
                continue
            region = merged[box]  # a view: written through
            mask = found[box] == value
            if self.writes_over is not None:  # as it stands: a lens goes inside the eye just written
                mask &= np.isin(region, list(self.allowed_ids[shared_id]))
            elif self.protected_ids:
                mask &= ~np.isin(region, list(self.protected_ids))
            kept = kept_pieces(mask, min_voxels if self.drops_specks else 0, None if near is None else near[box])
            region[kept] = shared_id
            written += int(np.count_nonzero(kept))
        # Only around structures it found: with none, what it absorbed (the appendage, as left atrium) would be the
        # nearest structure everywhere and take the whole heart; the base heart stays instead. Also not when they cover
        # under `fill_share` of the organ.
        self.filled = self.fills is not None and written > 0 and self.covers(merged, label_map, written)
        if self.filled:
            fill_nearest(merged, labels.id_of(self.fills), self.outputs.values(), label_map.GetSpacing()[::-1])
        image = sitk.GetImageFromArray(merged)
        image.CopyInformation(label_map)
        return image

    def covers(self, merged: np.ndarray, label_map: sitk.Image, written: int) -> bool:
        """Whether its `written` voxels are at least `fill_share` of them and the organ it `fills` left in `merged`;
        if not, the organ is kept as it is, beside them, and that is logged."""
        assert self.fills is not None
        organ_id, boxes = labels.id_of(self.fills), boxes_of(label_map)
        box = _union([boxes[i - 1] for i in labels.family(organ_id) if i <= len(boxes)])
        left = 0 if box is None else int(np.count_nonzero(merged[box] == organ_id))
        if written >= self.fill_share * (written + left):
            return True
        log.warning("%s add-on: its structures cover %.0f%% of the %s, under %.0f%%: the rest is kept as %s",
                    self.name, 100 * written / (written + left), self.fills, 100 * self.fill_share, self.fills)  # fmt: skip
        return False

    def within_reach(self, image: sitk.Image) -> sitk.Image:
        """Second labels already handed back (`image`, on any grid) without the structures it took over where its last
        merge dropped them: with `reach_mm`, away from its main organs. `image` itself when nothing changes."""
        if self.reach is None or not self.absorbed_ids:  # no reach, or not merged yet
            return image
        view, array = sitk.GetArrayViewFromImage(image), None  # copied only when something goes
        for own_id in set(self.absorbed_ids.values()):  # the base model's second labels hold none of its own
            absorbed = view == own_id
            if not (boxes := ndimage.find_objects(absorbed.view(np.uint8))):
                continue
            box = boxes[0]
            region = image[tuple(slice(b.start, b.stop) for b in reversed(box))]
            near = sitk.GetArrayFromImage(  # the reach on this grid, over these voxels' box only (a copy: a view
                sitk.Resample(self.reach, region, sitk.Transform(), sitk.sitkNearestNeighbor, 0)  # would outlive it)
            ).astype(bool)
            mask = absorbed[box]
            far = mask & ~touching(mask, near)
            if far.any():
                array = sitk.GetArrayFromImage(image) if array is None else array
                array[box][far] = 0
        if array is None:
            return image
        result = sitk.GetImageFromArray(array)
        result.CopyInformation(image)
        return result

    def predict(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image:
        """The add-on's own labels on the CT's grid. A failure on a GPU is retried once on the CPU. Inside
        `sharing_runs`, another add-on's run of the same task on this CT is used instead (its crop: the task's), and
        with add-ons run ahead, the run started for it (cropped on the base map)."""
        if _RUNS is not None and (run := _RUNS.get(self.task)) is not None and run[0] is ct:
            return run[1]
        ahead = _AHEAD.take(self.task) if _AHEAD is not None and _AHEAD.ct is ct else None
        if ahead is None:
            found = self._predict_once(ct, label_map)
        else:
            start = time.perf_counter()
            try:
                found = ahead.result()
            finally:
                _AHEAD.waited[self.task] = time.perf_counter() - start
        if _RUNS is not None:
            _RUNS[self.task] = (ct, found)
        return found

    def _predict_once(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image:
        assert self.device is not None, "prepare() first"
        self.device.empty_cache()  # the engine's cached memory (~10 GB, system RAM on a Mac) isn't needed here
        try:
            return self._predict(ct, label_map, self.device)
        except Exception:
            if self.device.type == "cpu":
                raise
            log.warning("%s add-on failed on %s: retrying on the CPU", self.name, self.device.type, exc_info=True)
        # After the handler: its traceback holds the failed attempt's tensors until it ends, so only now can they go.
        self.device.empty_cache()
        return self._predict(ct, label_map, None)

    def _predict(self, ct: sitk.Image, label_map: sitk.Image, device: Device | None) -> sitk.Image:
        """The task's labels inside the crop box, zero elsewhere."""
        import torch

        where = torch.device("cpu") if device is None or device.type == "cpu" else device.device
        found = np.zeros(sitk.GetArrayViewFromImage(ct).shape, np.uint8)
        box = self.crop_box(label_map) if self.crop_ids else (slice(0, found.shape[0]), slice(0, found.shape[1]),
                                                               slice(0, found.shape[2]))  # fmt: skip
        if box is not None:
            found[box] = self.segment_box(ct, box, where)
        image = sitk.GetImageFromArray(found)
        image.CopyInformation(ct)
        return image

    def crop_box(self, label_map: sitk.Image) -> tuple[slice, slice, slice] | None:
        """[Z, Y, X] box around the crop organs' main pieces plus the task's margin (mm, cut at the scan's edge), as
        TotalSegmentator crops; None when there are none."""
        if (found := self.main_pieces(label_map, self.crop_ids)) is None:
            return None
        around, inside = found  # its pieces lie in the organs' box: searched there, not over the whole scan
        shape = sitk.GetArrayViewFromImage(label_map).shape
        box = []
        for axis, (spacing, margin) in enumerate(zip(label_map.GetSpacing()[::-1], self.margin[::-1], strict=True)):
            hits = np.flatnonzero(inside.any(axis=tuple(a for a in range(3) if a != axis))) + around[axis].start
            if not len(hits):
                return None
            pad = int(margin / spacing)
            box.append(slice(max(0, int(hits[0]) - pad), min(shape[axis], int(hits[-1]) + 1 + pad)))
        return box[0], box[1], box[2]

    def segment_box(self, ct: sitk.Image, box: tuple[slice, slice, slice], device: torch.device) -> np.ndarray:
        """The task's labels for the CT inside `box`, [Z, Y, X] uint8. TotalSegmentator's steps without its files and
        worker processes: the crop as a RAS NIfTI turned to the closest canonical orientation, resampled to the
        task's spacing, segmented by the cached nnU-Net model, then resampled and turned back."""
        from totalsegmentator.alignment import as_closest_canonical, undo_canonical
        from totalsegmentator.resampling import change_spacing

        use_gpu = device.type == "cuda"  # TotalSegmentator resamples on a CUDA GPU when it has one
        voxels = sitk.GetArrayViewFromImage(ct)[box].astype(np.int32)  # [Z, Y, X], as TotalSegmentator's int32 crop
        affine = ras_affine(ct)
        affine[:3, 3] = (affine @ [box[2].start, box[1].start, box[0].start, 1])[:3]  # the crop's first voxel
        crop = nib.Nifti1Image(voxels.transpose(2, 1, 0), affine)
        canonical = as_closest_canonical(crop)
        resample = self.config["resample"]
        if isinstance(resample, float):
            resample = [resample] * 3
        network_in = canonical if resample is None else resample_ct(canonical, resample)
        # As nnU-Net's NibabelIOWithReorient reads it: [C, Z, Y, X] float32, spacing reversed.
        data = np.asarray(network_in.dataobj, np.float32).transpose(2, 1, 0)[None]
        spacing = [float(z) for z in network_in.header.get_zooms()[::-1]]
        seg = self.predictor(device).predict_single_npy_array(data, {"spacing": spacing})
        found = nib.Nifti1Image(np.asarray(seg, np.uint8).transpose(2, 1, 0), network_in.affine)
        if resample is not None and SMOOTH_LABELS:
            found = change_spacing(found, resample, canonical.shape, order=1, dtype=np.uint8, nr_cpus=RESAMPLE_THREADS,
                                   force_affine=canonical.affine, crop_resample=True)  # fmt: skip
        elif resample is not None:
            found = change_spacing(found, resample, canonical.shape, order=0, dtype=np.uint8, nr_cpus=1,
                                   force_affine=canonical.affine, use_gpu=use_gpu)  # fmt: skip
        return np.asarray(undo_canonical(found, crop).dataobj, np.uint8).transpose(2, 1, 0)

    def predictor(self, device: torch.device) -> nnUNetPredictor:
        """The task's nnU-Net model on `device`, loaded on first use and kept (about 125 MB of weights), shared by the
        task's add-ons: TotalSegmentator loads it again on every run, in worker processes."""
        if (predictor := _PREDICTORS.get((self.task, str(device)))) is None:
            from nnunetv2.inference.predict_from_raw_data import nnUNetPredictor
            from totalsegmentator.nnunet import get_output_folder

            config = self.config
            predictor = nnUNetPredictor(
                tile_step_size=0.5,  # TotalSegmentator's step for every task but its "total" ones
                use_gaussian=True,
                use_mirroring=False,  # TotalSegmentator's default: no test-time augmentation
                perform_everything_on_device=True,
                device=device,
                verbose=False,
                verbose_preprocessing=False,
                allow_tqdm=False,
            )
            folder = get_output_folder(
                self.task_id, config["trainer"], config["plans"] or "nnUNetPlans", config["model"]
            )
            predictor.initialize_from_trained_model_folder(folder, use_folds=config["folds"],
                                                           checkpoint_name="checkpoint_final.pth")  # fmt: skip
            _PREDICTORS[self.task, str(device)] = predictor
        return predictor

    def describe(self) -> dict[str, Any]:
        return {
            "addon": self.name,
            "totalsegmentator": version("TotalSegmentator"),
            "task": self.task,
            "task_id": self.task_id,
        }


def resample_ct(image: nib.Nifti1Image, new_spacing: Sequence[float]) -> nib.Nifti1Image:
    """TotalSegmentator's `change_spacing(image, new_spacing, order=1, dtype=np.int32)` on the CPU, the same values,
    on several threads: it runs scipy's zoom on one core, 6-7 s for the lung vessels' crop of a 0.5 mm chest CT (its
    GPU path needs cuCIM, which we don't install)."""
    data = image.get_fdata()
    img_spacing = np.array(image.header.get_zooms())[:3]
    spacing = np.array(new_spacing)
    zoom = img_spacing / spacing
    if np.array_equal(img_spacing, spacing):
        return image
    affine = np.copy(image.affine)
    for axis in range(3):
        affine[:3, axis] = affine[:3, axis] / zoom[axis]
    return nib.Nifti1Image(zoom_linear(data, zoom).astype(np.int32), affine)


def zoom_linear(data: np.ndarray, zoom: Sequence[float]) -> np.ndarray:
    """`ndimage.zoom(data, zoom, order=1, mode="nearest")`, bit for bit, in slabs along the first axis on threads
    (scipy lets go of the GIL). Each slab is sampled at zoom's own coordinates: output index × (in - 1) / (out - 1)."""
    shape = tuple(round(n * z) for n, z in zip(data.shape, zoom, strict=True))
    factors = [(n - 1) / (m - 1) if m > 1 else 0.0 for n, m in zip(data.shape, shape, strict=True)]
    out = np.empty(shape, np.float64)
    rest = [np.arange(m, dtype=np.float64) * f for m, f in zip(shape[1:], factors[1:], strict=True)]
    slab = max(1, 2_000_000 // max(1, shape[1] * shape[2]))  # about 48 MB of coordinates per slab

    def sample(start: int) -> None:
        first = np.arange(start, min(start + slab, shape[0]), dtype=np.float64) * factors[0]
        coordinates = np.array(np.meshgrid(first, *rest, indexing="ij"))
        out[start : start + len(first)] = ndimage.map_coordinates(data, coordinates, order=1, mode="nearest")

    with ThreadPoolExecutor(RESAMPLE_THREADS) as pool:
        list(pool.map(sample, range(0, shape[0], slab)))
    return out


def lut_size(array: np.ndarray) -> int:
    """A lookup table's length for this map: every id in it and every shared id."""
    return max(int(array.max()), max(labels.BY_ID)) + 1


def second_labels(ran: Sequence[AddOn], image: sitk.Image) -> sitk.Image:
    """The model's second labels as the add-ons that ran (in order) leave them usable, in one pass over the map: their
    lookup tables chained (one pass per add-on took 7.5 s on a 0.5 mm head-and-neck scan). Add-ons without a table
    are applied one by one. Then the structures each took over are kept only within its reach (`within_reach`): a
    "pulmonary vein" second label in the pelvis would otherwise become lung veins, which the distance rule leaves to
    the add-ons."""
    array = sitk.GetArrayViewFromImage(image)
    lut = None
    for addon in ran:
        if isinstance(addon, TotalSegmentatorAddOn):
            own = addon.second_lut(lut_size(array))
            lut = own if lut is None else own[lut]
            continue
        if lut is not None:
            image, lut = _apply(lut, image), None
            array = sitk.GetArrayViewFromImage(image)
        image = addon.second_labels(image)
        array = sitk.GetArrayViewFromImage(image)
    image = image if lut is None else _apply(lut, image)
    for addon in ran:  # their structures are their own: no later table changes them
        if isinstance(addon, TotalSegmentatorAddOn):
            image = addon.within_reach(image)
    return image


def _apply(lut: np.ndarray, image: sitk.Image) -> sitk.Image:
    array = sitk.GetArrayViewFromImage(image)
    applied = sitk.GetImageFromArray(lut[array].astype(array.dtype, copy=False))
    applied.CopyInformation(image)
    return applied


def fill_nearest(array: np.ndarray, organ_id: int, ids: Collection[int], spacing: Sequence[float]) -> None:
    """Give each `organ_id` voxel in `array` ([Z, Y, X], changed in place) the nearest of `ids` within FILL_MM, and
    those further from every one background. Only the organ's box plus FILL_MM is searched: the nearest-voxel indices
    of a whole 0.5 mm heart would take GBs. Nothing changes when none of `ids` is near the organ (no structures found)."""
    left = array == organ_id
    if not (found := ndimage.find_objects(left.astype(np.uint8))):
        return
    box = tuple(
        slice(max(0, b.start - math.ceil(FILL_MM / d)), min(n, b.stop + math.ceil(FILL_MM / d)))
        for b, d, n in zip(found[0], spacing, array.shape, strict=True)
    )
    region = array[box]  # a view: written through
    targets = np.isin(region, list(ids))
    if not targets.any():
        return
    # The nearest target's indices only, int32 (the distances too, float64, would double it): 200 MB for a whole
    # 0.5 mm heart
    indices = np.empty((3, *region.shape), np.int32)
    ndimage.distance_transform_edt(~targets, sampling=spacing, return_distances=False, return_indices=True,
                                   indices=indices)  # fmt: skip
    where = np.nonzero(region == organ_id)
    nearest = tuple(axis[where] for axis in indices)
    mm = np.sqrt(sum(((n - w) * d) ** 2 for n, w, d in zip(nearest, where, spacing, strict=True)))
    close = mm <= FILL_MM
    region[tuple(w[close] for w in where)] = region[tuple(n[close] for n in nearest)]
    region[tuple(w[~close] for w in where)] = 0


def _cropped(mask: np.ndarray, grid: sitk.Image) -> sitk.Image:
    """`mask` ([Z, Y, X] bool on `grid`) cropped to its box, as a uint8 image with that box's geometry; its first
    voxel when it's empty."""
    boxes = ndimage.find_objects(mask.view(np.uint8))
    box = boxes[0] if boxes else (slice(0, 1),) * 3
    image = sitk.GetImageFromArray(mask[box].astype(np.uint8))
    image.CopyInformation(grid[tuple(slice(b.start, b.stop) for b in reversed(box))])
    return image


def touching(mask: np.ndarray, region: np.ndarray) -> np.ndarray:
    """`mask` without its pieces (26-connected) that have no voxel in `region`."""
    return kept_pieces(mask, 0, region)


def kept_pieces(mask: np.ndarray, min_voxels: float, region: np.ndarray | None) -> np.ndarray:
    """`mask` without its pieces (26-connected) under `min_voxels` and, with a `region`, those with no voxel in it:
    `without_specks` and `touching` in one labelling (each labelled the lung vessels again: 2 s on a 0.5 mm CT)."""
    if min_voxels <= 0 and region is None:
        return mask
    box = ndimage.find_objects(mask.view(np.uint8) if mask.dtype == bool else mask.astype(np.uint8))
    if not box:
        return mask
    pieces, count = ndimage.label(mask[box[0]], structure=CONNECTIVITY)
    keep = np.bincount(pieces.ravel(), minlength=count + 1) >= min_voxels
    if region is not None:
        hit = np.zeros(count + 1, bool)
        hit[pieces[region[box[0]]]] = True  # a lookup, not np.unique's sort
        keep &= hit
    keep[0] = False  # the background
    kept = np.zeros_like(mask)
    kept[box[0]] = keep[pieces]
    return kept


def without_specks(mask: np.ndarray, min_voxels: float) -> np.ndarray:
    """`mask` without its pieces (26-connected) under `min_voxels`."""
    return kept_pieces(mask, min_voxels, None)


def _union(boxes: Sequence[tuple[slice, ...] | None]) -> tuple[slice, ...] | None:
    """The box around these boxes (None ones left out); None when there are none."""
    if not (found := [b for b in boxes if b is not None]):
        return None
    return tuple(slice(min(b[a].start for b in found), max(b[a].stop for b in found)) for a in range(3))


def use_licence_from_settings() -> None:
    """Save $HOLO_TOTALSEG_LICENSE in TotalSegmentator's config.json (in the data folder), readable by this user only,
    so the licensed add-ons' weights can be downloaded. Not checked online here: a number the licence server rejects
    makes the download fail, and the add-on unavailable."""
    if (number := totalseg_license()) is None:
        return
    setup_totalseg()  # creates config.json if missing
    set_license_number(number, skip_validation=True)
    (get_totalseg_dir() / "config.json").chmod(0o600)


def _has_checkpoint(folder: Path) -> bool:
    return any(folder.rglob("checkpoint_final.pth"))


class KidneyAddOn(TotalSegmentatorAddOn):
    name, task, main = "kidney", "kidney_cysts", ("left kidney", "right kidney")
    kept: ClassVar = {"kidney_cyst_left": "left kidney cyst", "kidney_cyst_right": "right kidney cyst"}
    drops_specks = False


class LiverAddOn(TotalSegmentatorAddOn):
    name, task, main = "liver", "liver_vessels", ("liver",)
    reach_mm = 10.0  # hepatic veins leave the liver for the vena cava just outside it
    kept: ClassVar = {"liver_vessels": "hepatic vessel"}  # not its liver tumours


# The vessels of TotalSegmentator's other tasks; only those (a task's other structures are left out).
LUNGS = tuple(f"{side} lung {lobe} lobe" for side, lobe in (("left", "upper"), ("left", "lower"), ("right", "upper"),
                                                           ("right", "middle"), ("right", "lower")))  # fmt: skip


class LungVesselsAddOn(TotalSegmentatorAddOn):
    name, task, main = "lung_vessels", "lung_vessels", LUNGS
    kept: ClassVar = {
        "lung_arteries": "lung arteries",
        "lung_veins": "lung veins",
    }  # not its airways: the base map has them
    # Its "lung veins" reach into the left atrium: 116 mL of the heart on a whole-body scan. The pulmonary artery: the
    # heart chambers add-on's, run before.
    never_over = ("heart", "pulmonary artery")
    absorbs: ClassVar = {"pulmonary vein": "lung veins"}  # else left as scraps between its veins
    # The hilum: pulmonary arteries and veins leave the lungs for the heart. amos_0124's "lung vein" 259 mm away, by
    # the hip, was the base model's "pulmonary vein".
    reach_mm = 15.0


class NeckVesselsAddOn(TotalSegmentatorAddOn):
    name, task, main = "neck_vessels", "headneck_bones_vessels", tuple(f"vertebrae C{n}" for n in range(1, 8))
    kept: ClassVar = {
        "internal_carotid_artery_left": "left internal carotid artery",
        "internal_carotid_artery_right": "right internal carotid artery",
        "internal_jugular_vein_left": "left internal jugular vein",
        "internal_jugular_vein_right": "right internal jugular vein",
    }


class CoronaryArteriesAddOn(TotalSegmentatorAddOn):
    name, task, main = "coronary_arteries", "coronary_arteries", ("heart",)
    reach_mm = 10.0  # on the heart's surface, from the aortic root
    kept: ClassVar = {"coronary_arteries": "coronary arteries"}


class AbdominalArteriesAddOn(TotalSegmentatorAddOn):
    name, task, main = "abdominal_arteries", "renal_arteries", ("left kidney", "right kidney")
    kept: ClassVar = {
        "celiac_trunk": "celiac trunk",
        "superior_mesenteric_artery": "superior mesenteric artery",
        "renal_arteries": "renal arteries",
    }


class VenousSinusesAddOn(TotalSegmentatorAddOn):
    name, task, main = "venous_sinuses", "brain_structures", ("brain",)
    kept: ClassVar = {"venous_sinuses": "venous sinuses"}  # not its brain regions


# Structures other than vessels. Each writes only over its organ and empty space (`writes_over`): the lung model's veins
# took 116 mL of the heart until kept off it.


class HeartChambersAddOn(TotalSegmentatorAddOn):
    name, task, main = "heart_chambers", "heartchambers_highres", ("heart",)
    kept: ClassVar = {
        "heart_myocardium": "myocardium",
        "heart_atrium_left": "left atrium",
        "heart_ventricle_left": "left ventricle",
        "heart_atrium_right": "right atrium",
        "heart_ventricle_right": "right ventricle",
        "pulmonary_artery": "pulmonary artery",
    }  # not its aorta: the base model's scores 0.954
    # The pulmonary artery too: the base heart takes in its trunk and main branches (45 mL on aeropath_23). Against
    # TotalSegmentator's reference, which counts the trunk's root as heart, that costs the heart 0.03 Dice.
    writes_over = ("heart",)
    fills = "heart"
    absorbs: ClassVar = {"left atrial appendage": "left atrium"}
    reach_mm = 10.0  # the pulmonary artery leaves the heart; pieces away from it are false positives


class BrainRegionsAddOn(TotalSegmentatorAddOn):
    name, task, main = "brain_regions", "brain_structures", ("brain",)  # the venous sinuses add-on's model
    kept: ClassVar = {
        "brainstem": "brainstem",
        "subarachnoid_space": "subarachnoid space",
        "septum_pellucidum": "septum pellucidum",
        "cerebellum": "cerebellum",
        "caudate_nucleus": "caudate nucleus",
        "lentiform_nucleus": "lentiform nucleus",
        "insular_cortex": "insular cortex",
        "internal_capsule": "internal capsule",
        "ventricle": "brain ventricles",
        "central_sulcus": "central sulcus",
        "frontal_lobe": "frontal lobe",
        "parietal_lobe": "parietal lobe",
        "occipital_lobe": "occipital lobe",
        "temporal_lobe": "temporal lobe",
        "thalamus": "thalamus",
    }
    writes_over = ()
    # The brain beyond the parts goes to the nearest one, as the heart to its chambers: left as "brain", it was 15-25 mL
    # of scattered pieces between them on head scans (cream, 2026-12-15: 4.9 pieces >= 0.1 mL over 20 mm away per head
    # scan, none after; 0.07 mL per scan lies over FILL_MM from every part and goes; whole-brain Dice unchanged)
    fills = "brain"
    # With only a speck of brainstem found, the brain within 10 mm became brainstem and the rest went. On 78 scans with
    # brain regions (cream, 2026-12-15) the regions covered 67% of the brain at the least, and filling dropped 3.0 mL at
    # the most (1.1% of that brain)
    fill_share = 0.5
    reach_mm = 10.0


class LarynxAddOn(TotalSegmentatorAddOn):
    name, task, main = "larynx", "headneck_bones_vessels", NeckVesselsAddOn.main  # the neck vessels add-on's model
    kept: ClassVar = {
        "larynx_air": "larynx air",
        "thyroid_cartilage": "thyroid cartilage",
        "hyoid": "hyoid",
        "cricoid_cartilage": "cricoid cartilage",
        "zygomatic_arch_right": "right zygomatic arch",
        "zygomatic_arch_left": "left zygomatic arch",
        "styloid_process_right": "right styloid process",
        "styloid_process_left": "left styloid process",
    }
    writes_over = ("bone",)  # the base model's unnamed bone: the hyoid and calcified cartilage


class AirwayWallAddOn(TotalSegmentatorAddOn):
    name, task, main = "airway_wall", "lung_vessels", LUNGS  # the lung vessels add-on's model
    kept: ClassVar = {"lung_airways_wall": "airway wall"}
    # Only the bronchi's: the base trachea is its lumen and wall, as TotalSegmentator's reference outlines it (written
    # over, the trachea lost 0.05 Dice on all 43 TotalSegmentator scans that have it)
    writes_over = ("airway",)
    reach_mm = 15.0


class HeadGlandsAddOn(TotalSegmentatorAddOn):
    name, task, main = "head_glands", "head_glands_cavities", ("skull",)
    kept: ClassVar = {
        "eye_left": "left eye",
        "eye_right": "right eye",
        "eye_lens_left": "left eye lens",
        "eye_lens_right": "right eye lens",
        "optic_nerve_left": "left optic nerve",
        "optic_nerve_right": "right optic nerve",
        "parotid_gland_left": "left parotid gland",
        "parotid_gland_right": "right parotid gland",
        "submandibular_gland_right": "right submandibular gland",
        "submandibular_gland_left": "left submandibular gland",
        "nasopharynx": "nasopharynx",
        "oropharynx": "oropharynx",
        "hypopharynx": "hypopharynx",
        "nasal_cavity_right": "right nasal cavity",
        "nasal_cavity_left": "left nasal cavity",
        "auditory_canal_right": "right auditory canal",
        "auditory_canal_left": "left auditory canal",
        "soft_palate": "soft palate",
        "hard_palate": "hard palate",
    }
    writes_over = ()  # the hard palate: inside the skull, its organ
    reach_mm = 15.0  # the submandibular glands lie under the jaw


# Run order: the heart's chambers before the add-ons kept off the heart; the venous sinuses before the brain regions,
# which can't write over them.
ADDONS: dict[str, type[AddOn]] = {
    "kidney": KidneyAddOn,
    "liver": LiverAddOn,
    "heart_chambers": HeartChambersAddOn,
    "lung_vessels": LungVesselsAddOn,
    "airway_wall": AirwayWallAddOn,
    "neck_vessels": NeckVesselsAddOn,
    "larynx": LarynxAddOn,
    "coronary_arteries": CoronaryArteriesAddOn,
    "abdominal_arteries": AbdominalArteriesAddOn,
    "venous_sinuses": VenousSinusesAddOn,
    "brain_regions": BrainRegionsAddOn,
    "head_glands": HeadGlandsAddOn,
}
# The viewer's two lists, each ticked whole by its box: the heart and vessels, and other structures.
CIRCULATORY = (
    "heart_chambers", "coronary_arteries", "lung_vessels", "neck_vessels", "abdominal_arteries", "liver",
    "venous_sinuses",
)  # fmt: skip
STRUCTURES = ("brain_regions", "larynx", "airway_wall", "head_glands")
