"""One job end to end, without HTTP: `load()` once, then `run(job, loaded)` per job (the runner; benchmarks)."""

import json
import logging
import math
import os
import platform
import time
import traceback
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path

import monai
import nibabel as nib
import numpy as np
import SimpleITK as sitk
import torch

from models import SegmentationModel
from processing.export import export_mesh_variants
from segmentation import devices, labels
from segmentation.addons import ADDONS, AddOn
from segmentation.ct_input import write_ct
from segmentation.devices import Device
from segmentation.engines import ENGINES, Engine
from segmentation.postprocess import remove_stray_pieces
from segmentation.timing import StageTimer

log = logging.getLogger(__name__)

# Largest scan a job takes (memory guard): just above the largest scan tested, 192.4 M voxels (512 x 512 x 734).
# Change per machine with HOLO_MAX_VOXELS (README, "Settings and limits").
MAX_VOXELS = int(os.environ.get("HOLO_MAX_VOXELS", "200000000"))


@dataclass(frozen=True)
class Job:
    """A checked upload waiting to run."""

    id: str
    ct: sitk.Image
    model: SegmentationModel
    addons: tuple[str, ...]  # names in ADDONS, as requested
    folder: Path  # $HOLO_DATA_DIR/jobs/<id>/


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


def run(job: Job, loaded: Loaded) -> None:
    """Segment one job and write its files to job.folder; raises on failure (run.json is written either way)."""
    timer = StageTimer(loaded.device)
    record: dict = {
        "job": job.id,
        "started": datetime.now(UTC).isoformat(timespec="seconds"),
        "model": job.model,
        "voxels": math.prod(job.ct.GetSize()),
        "ct": {"size": job.ct.GetSize(), "spacing": job.ct.GetSpacing()},
        "versions": _versions(),
        "addons": {"requested": list(job.addons), "run": [], "skipped": [], "unavailable": [], "failed": {}},
    }
    start = time.perf_counter()
    try:
        with timer("writing ct"):
            write_ct(job.ct, job.folder / "ct.nii")
        engine = loaded.engines[job.model]
        record["engine"] = engine.describe()
        label_map, _ = engine.segment(job.ct, timer)
        label_map = _run_addons(job, loaded, label_map, timer, record["addons"])
        with timer("post-processing"):
            label_map = remove_stray_pieces(label_map)
        with timer("writing labels"):
            label_map = sitk.Cast(label_map, sitk.sitkUInt16)
            sitk.WriteImage(label_map, str(job.folder / "labels.nii"), useCompression=False)
            ids = np.unique(sitk.GetArrayViewFromImage(label_map))
            (job.folder / "labels.json").write_text(json.dumps(labels.table_for(ids), indent=2), encoding="utf-8")
        with timer("meshing"):
            _mesh(job.folder, job.model)
        record["status"] = "done"
    except Exception as error:
        record |= {"status": "error", "error": str(error), "traceback": traceback.format_exc()}
        raise
    finally:
        record["seconds"] = round(time.perf_counter() - start, 2)
        record["timing"] = timer.report()
        (job.folder / "run.json").write_text(json.dumps(record, indent=2, default=str), encoding="utf-8")
        log.info("Job %s %s in %.1f s", job.id, record.get("status", "error"), record["seconds"])


def _run_addons(job: Job, loaded: Loaded, label_map: sitk.Image, timer: StageTimer, record: dict) -> sitk.Image:
    """The requested add-ons in ADDONS order; each one's outcome goes in `record`, and the job continues in every case."""
    for name in ADDONS:
        if name not in job.addons:
            continue
        addon = loaded.addons.get(name)
        if addon is None:
            record["unavailable"].append(name)
            continue
        try:
            with timer(f"add-on {name}"):
                merged = addon.run(job.ct, label_map)
        except Exception as error:
            log.exception("%s add-on failed on job %s", name, job.id)
            record["failed"][name] = str(error)
            continue
        if merged is None:
            record["skipped"].append(name)
        else:
            label_map = merged
            record["run"].append(addon.describe())
    return label_map


def _mesh(folder: Path, model: SegmentationModel) -> None:
    """The job's MZ3 meshes from labels.nii, next to it; an exception here fails the job."""
    written = export_mesh_variants(nib.load(folder / "labels.nii"), model, folder)
    log.info("Meshes written: %s", ", ".join(path.name for path in written.values()) or "none (no labels)")


def _versions() -> dict:
    return {
        "python": platform.python_version(),
        "torch": torch.__version__,
        "monai": monai.__version__,
        "simpleitk": sitk.Version.VersionString(),
    }
