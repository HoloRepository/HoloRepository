"""One job end to end, without HTTP: `load()` once, then `run(job, loaded)` per job (the runner; benchmarks)."""

import json
import logging
import math
import platform
import threading
import time
import traceback
from collections.abc import Collection
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import monai
import numpy as np
import SimpleITK as sitk
import torch

from holo import devices
from holo.ct_input import ras_affine, write_ct
from holo.devices import Device
from holo.jobs import eta, store
from holo.models import SegmentationModel, Status
from holo.processing.export import export_mesh_variants
from holo.processing.meshing import mesh_labels
from holo.processing.occlusion import Occlusion
from holo.processing.texturing import LABELS, Tissue
from holo.segmentation import labels
from holo.segmentation.addons import ADDONS, AddOn, TotalSegmentatorAddOn, ran_ahead, second_labels, sharing_runs
from holo.segmentation.engines import ENGINES, Engine
from holo.segmentation.postprocess import clean_up, missing_organs, spine_scale
from holo.timing import StageTimer

log = logging.getLogger(__name__)


@dataclass(frozen=True)
class Job:
    """A checked upload waiting to run."""

    id: str
    ct: sitk.Image
    model: SegmentationModel
    addons: tuple[str, ...]  # names in ADDONS, as requested
    folder: Path  # $HOLO_DATA_DIR/jobs/<id>/
    series: dict[str, Any] | None = None  # for a DICOM upload, the series used (ct_input.Series.record)
    read_notes: tuple[str, ...] = ()  # what reading it corrected (a gantry tilt, missing slices): job warnings
    # Set by the runner when the job passes its time limit; its thread can't be stopped, so it stops itself at the next
    # stage and writes nothing more. The lock makes "set it and record the failure" one step against the last write.
    abandoned: threading.Event = field(default_factory=threading.Event, compare=False, repr=False)
    record_lock: threading.Lock = field(default_factory=threading.Lock, compare=False, repr=False)


class Abandoned(Exception):
    """The job passed its time limit; the runner has already recorded the failure."""


def _go_on(job: Job) -> None:
    if job.abandoned.is_set():
        raise Abandoned(job.id)


@dataclass(frozen=True)
class Loaded:
    """What every job runs with: the device, each engine loaded and warmed up, the add-ons that are ready."""

    device: Device
    engines: dict[SegmentationModel, Engine]
    addons: dict[str, AddOn]


def load() -> Loaded:
    """Choose the device, download missing weights, load and warm up every engine, prepare the add-ons."""
    start = time.perf_counter()
    device = devices.setup()
    engines: dict[SegmentationModel, Engine] = {}
    for model, engine_class in ENGINES.items():
        engine = engine_class()
        engine.load(device)
        engines[model] = engine
    addons: dict[str, AddOn] = {}
    for name, addon_class in ADDONS.items():
        addon = addon_class()
        if addon.prepare(device):  # an add-on that can't be had is left out; the server still starts
            addons[name] = addon
    log.info(
        "Ready in %.1f s: %s; add-ons %s",
        time.perf_counter() - start, ", ".join(engines), ", ".join(addons) or "none",
    )  # fmt: skip
    return Loaded(device, engines, addons)


def run(job: Job, loaded: Loaded, progress: eta.Progress | None = None) -> None:
    """Segment one job and write its files to job.folder; raises on failure (run.json is written either way).
    `progress` is told how inference and the add-ons go, for the job's time estimate."""
    timer = StageTimer(loaded.device)
    outcome = store.AddonOutcome(requested=list(job.addons))
    record = store.RunRecord(
        job=job.id,
        started=datetime.now(UTC).isoformat(timespec="seconds"),
        model=job.model,
        voxels=math.prod(job.ct.GetSize()),
        ct=store.CTGeometry(size=job.ct.GetSize(), spacing=job.ct.GetSpacing()),
        series=job.series,
        warnings=list(job.read_notes),
        versions=_versions(),
        addons=outcome,
        status=Status.in_progress,
    )
    start = time.perf_counter()
    try:
        with timer("writing ct"):
            write_ct(job.ct, job.folder / store.FILES["ct"][0])
        engine = loaded.engines[job.model]
        record.engine = engine.describe()
        segmentation = engine.segment(job.ct, timer, progress.inference if progress else None)
        _go_on(job)
        label_map, ran = _run_addons(job, loaded, segmentation.labels, timer, outcome, progress)
        model_grid = _finer(segmentation.model_grid, label_map)
        _go_on(job)
        with timer("post-processing"):
            from_addons = _written_by_addons(segmentation.labels, label_map)
            second = segmentation.second
            model_grid_second = segmentation.model_grid_second if model_grid is not None else None
            # the second labels can't bring back a structure an add-on replaced
            second = None if second is None else second_labels(ran, second)
            for addon in ran:  # the model grid has no add-on structures: its organs stay whole
                model_grid_second = None if model_grid_second is None else addon.hand_back(model_grid_second)
            label_map, model_grid, record.height_check, cleaned = _clean_up(
                label_map, model_grid, second, model_grid_second, frozenset(from_addons), job.ct
            )
            record.warnings = [*job.read_notes, *cleaned]
        _go_on(job)
        with timer("writing labels"):
            label_map = sitk.Cast(label_map, sitk.sitkUInt16)
            sitk.WriteImage(label_map, str(job.folder / store.FILES["labels"][0]), useCompression=False)
            store.gzip_copy(job.folder / store.FILES["labels"][0])  # what clients that accept gzip are sent
            ids, counts = np.unique(sitk.GetArrayViewFromImage(label_map), return_counts=True)
            voxel_ml = float(np.prod(label_map.GetSpacing())) / 1000  # mm³ to mL
            table = labels.table_for(dict(zip(ids, counts, strict=True)), voxel_ml, LABELS)
            (job.folder / store.LABEL_TABLE).write_text(json.dumps(table, indent=2), encoding="utf-8")
        _go_on(job)
        with timer("meshing"):
            _mesh(label_map, job.folder, model_grid, from_addons | _split_organs(ran))
        record.status = Status.done
    except Exception as error:
        record.status = Status.error
        record.error = str(error)
        record.traceback = traceback.format_exc()
        raise
    finally:
        record.seconds = round(time.perf_counter() - start, 2)
        record.timing = timer.report()
        with job.record_lock:
            if not job.abandoned.is_set():  # else the runner's failure record stays
                store.write_run(job.folder, record)
                log.info("Job %s %s in %.1f s", job.id, record.status, record.seconds)


def _run_addons(
    job: Job,
    loaded: Loaded,
    label_map: sitk.Image,
    timer: StageTimer,
    outcome: store.AddonOutcome,
    progress: eta.Progress | None = None,
) -> tuple[sitk.Image, list[AddOn]]:
    """Record the outcome of each requested add-on in ADDONS order and continue even if one fails; the merged map and
    the add-ons that ran."""
    # add-ons of one model (venous sinuses, brain regions) run it once; each reach is measured on the base map; on a
    # GPU their models run ahead, several at once, while each merges in turn
    ahead = [
        a for name in ADDONS if name in job.addons and isinstance(a := loaded.addons.get(name), TotalSegmentatorAddOn)
    ]
    with sharing_runs(label_map, job.ct, ahead):
        return _run_each_addon(job, loaded, label_map, timer, outcome, progress)


def _run_each_addon(
    job: Job,
    loaded: Loaded,
    label_map: sitk.Image,
    timer: StageTimer,
    outcome: store.AddonOutcome,
    progress: eta.Progress | None = None,
) -> tuple[sitk.Image, list[AddOn]]:
    ran: list[AddOn] = []
    for name in ADDONS:
        if name not in job.addons:
            continue
        addon = loaded.addons.get(name)
        if addon is None:
            outcome.unavailable.append(name)
            continue
        if progress:
            progress.addon_started(name)
        try:
            with timer(f"add-on {name}"):
                merged = addon.run(job.ct, label_map)
            if isinstance(addon, TotalSegmentatorAddOn) and (ahead := ran_ahead(addon.task)) is not None:
                model, waited = ahead  # its model ran in another thread: what it takes alone is what estimates learn
                timer.alone[f"add-on {name}"] = timer.seconds[f"add-on {name}"] - waited + model
        except Exception as error:
            log.exception("%s add-on failed on job %s", name, job.id)
            outcome.failed[name] = str(error)
            continue
        finally:
            if progress:
                progress.addon_finished(name)
        if merged is None:
            outcome.skipped.append(name)
        else:
            label_map = merged
            outcome.run.append(addon.describe())
            ran.append(addon)
    return label_map, ran


def _clean_up(
    label_map: sitk.Image,
    model_grid: sitk.Image | None,
    second: sitk.Image | None = None,
    model_grid_second: sitk.Image | None = None,
    from_addons: frozenset[int] = frozenset(),
    ct: sitk.Image | None = None,
) -> tuple[sitk.Image, sitk.Image | None, store.HeightCheck, list[str]]:
    """Both maps cleaned (postprocess.clean_up), with one height scale and one midline, from the finer map, so that
    the slices and the mesh agree; each map's pieces are still judged on that map. Add-on labels are left to the
    add-ons' own rules. Also the warnings for run.json: the height check skipped, major organs missing."""
    scale = spine_scale(model_grid if model_grid is not None else label_map)
    check, warnings = store.HeightCheck(), []
    if isinstance(scale, str):
        log.info("Height check skipped: %s", scale)
        check.skipped = scale
        warnings.append(f"Height check skipped: {scale}")
    judged = None if isinstance(scale, str) else scale
    midline = None
    if model_grid is not None:
        model_grid, _, midline = clean_up(model_grid, judged, None, model_grid_second, ct=ct)
    label_map, check.dropped_ml, _ = clean_up(label_map, judged, midline, second, from_addons, ct)
    if judged is not None and (missing := missing_organs(label_map, judged)):
        log.warning("Major organs missing though the scan covers them: %s", missing)
        warnings += [f"No {organ} found, though the scan covers it" for organ in missing]
    return label_map, model_grid, check, warnings


def _finer(model_grid: sitk.Image | None, label_map: sitk.Image) -> sitk.Image | None:
    """`model_grid` when its coarsest spacing is finer than the CT's (thick slices), else None: the CT grid is meshed."""
    if model_grid is None or max(model_grid.GetSpacing()) >= max(label_map.GetSpacing()):
        return None
    return model_grid


def _split_organs(ran: list[AddOn]) -> set[int]:
    """The organs the structure add-ons that ran split into parts (the heart into its chambers): the model grid still
    has them whole, which would hide the parts. Not the liver or kidneys: their vessels and cysts are small."""
    return {
        organ
        for addon in ran
        if getattr(addon, "writes_over", None) is not None
        for part in getattr(addon, "outputs", {}).values()
        for organ in labels.ancestors(part)
    }


def _written_by_addons(base: sitk.Image, merged: sitk.Image) -> set[int]:
    """Label ids the add-ons wrote into the base map (their structures and the parents they handed voxels back to)."""
    before, after = sitk.GetArrayViewFromImage(base), sitk.GetArrayViewFromImage(merged)
    return set(np.unique(after[before != after]).tolist()) - {0}


def _mesh(
    label_map: sitk.Image, folder: Path, model_grid: sitk.Image | None = None, from_ct: Collection[int] = ()
) -> None:
    """The job's MZ3 meshes, in the same RAS space as labels.nii; an exception here fails the job.

    Each label in `label_map` is meshed from `model_grid` when there is one (smooth where thick CT slices leave steps),
    except those in `from_ct` (written by add-ons, which only exist on the CT grid, and the organs the structure
    add-ons split into parts) or missing from it. Vessels and nerves are meshed as thin structures, so narrow branches
    stay joined.
    """
    ids = set(np.unique(sitk.GetArrayViewFromImage(label_map)).tolist()) - {0}
    vessels = {i for i in ids if LABELS.get(i) in (Tissue.artery, Tissue.vein, Tissue.nerve)}
    meshes = {}
    if model_grid is not None:
        meshes = mesh_labels(_voxels(model_grid), ras_affine(model_grid), only=ids - from_ct, thin=vessels)
    on_model_grid = len(meshes)
    meshes |= mesh_labels(_voxels(label_map), ras_affine(label_map), only=ids - set(meshes), thin=vessels)
    occlusion = Occlusion(_voxels(label_map), ras_affine(label_map))
    written = export_mesh_variants(dict(sorted(meshes.items())), folder, occlusion)
    log.info(
        "Meshes written: %s; %d of %d labels from the model grid",
        ", ".join(path.name for path in written.values()) or "none (no labels)", on_model_grid, len(meshes),
    )  # fmt: skip


def _voxels(image: sitk.Image) -> np.ndarray:
    return sitk.GetArrayViewFromImage(image).transpose(2, 1, 0)  # [Z, Y, X] → [X, Y, Z], as the affine indexes


def _versions() -> dict[str, Any]:
    return {
        "python": platform.python_version(),
        "torch": torch.__version__,
        "monai": monai.__version__,
        "simpleitk": sitk.Version.VersionString(),
    }
