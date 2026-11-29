"""One job end to end, without HTTP: `load()` once, then `run(job, loaded)` per job (the runner; step 8's benchmark)."""

import logging
import os
import time
from dataclasses import dataclass
from pathlib import Path

import SimpleITK as sitk

from models import SegmentationModel
from segmentation import devices
from segmentation.addons import ADDONS, AddOn
from segmentation.devices import Device
from segmentation.engines import ENGINES, Engine

log = logging.getLogger(__name__)

# Largest scan a job takes (memory guard): just above the largest scan tested, 192.4 M voxels (512 x 512 x 734).
# Change per machine with HOLO_MAX_VOXELS; plan section 9, "Limits".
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
    """Segment one job and write its files to job.folder; raises on failure."""
    raise NotImplementedError
