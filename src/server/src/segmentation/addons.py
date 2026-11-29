"""Add-ons that refine the base label map with TotalSegmentator models, looked up by name."""

import logging
import os
import shutil
import time
from abc import ABC, abstractmethod
from importlib.metadata import version
from pathlib import Path

import SimpleITK as sitk

from segmentation import labels
from segmentation.devices import Device
from settings import data_dir

# TotalSegmentator keeps its weights and config under this folder; set before any of its modules is imported.
os.environ["TOTALSEG_HOME_DIR"] = str(data_dir() / "totalsegmentator")

from totalsegmentator.config import get_weights_dir
from totalsegmentator.libs import download_pretrained_weights
from totalsegmentator.map_tasks_config import DEFAULT_CONFIG, TASK_CONFIGS, TASK_ID_WEIGHTS_CONFIGS
from totalsegmentator.map_to_binary import class_map

log = logging.getLogger(__name__)

# TotalSegmentator names → shared names, for the crop organs and the add-ons' outputs.
SHARED_NAME = {
    "kidney_left": "left kidney",
    "kidney_right": "right kidney",
    "liver": "liver",
    "spleen": "spleen",
    "colon": "colon",
    "kidney_cyst_left": "left kidney cyst",
    "kidney_cyst_right": "right kidney cyst",
    "liver_vessels": "hepatic vessel",
}
DROPPED = {"liver_tumor"}  # add-on outputs left out of the label map


class AddOn(ABC):
    """Prepared once at startup; its model is loaded on each run."""

    @abstractmethod
    def prepare(self, device: Device) -> bool:
        """Download missing weights; False when they can't be had (the add-on is then unavailable)."""

    @abstractmethod
    def run(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image | None:
        """The merged label map, or None when skipped (organ under 2 mL)."""

    @abstractmethod
    def describe(self) -> dict:
        """TotalSegmentator version, task id and settings, for the job's run.json."""


class TotalSegmentatorAddOn(AddOn):
    """An add-on backed by one TotalSegmentator task, run with that task's own settings."""

    name: str
    task: str  # TotalSegmentator task name
    # Set per subclass from TotalSegmentator's task config, so an unknown name fails at import:
    config: dict  # the task's settings over TotalSegmentator's defaults (trainer, resampling, model, folds, ...)
    task_id: int
    crop_ids: frozenset[int]  # shared ids of the organs the add-on is cropped around
    margin: list[int]  # voxels added around the crop on each axis
    outputs: dict[int, int]  # add-on label value → shared id (dropped labels left out)

    def __init_subclass__(cls, **kwargs) -> None:
        super().__init_subclass__(**kwargs)
        cls.config = {**DEFAULT_CONFIG, **TASK_CONFIGS[cls.task]}
        cls.task_id = cls.config["task_id"]
        cls.crop_ids = frozenset(_shared_id(name) for name in cls.config["crop"])
        cls.margin = list(cls.config["crop_addon"])
        cls.outputs = {value: _shared_id(name) for value, name in class_map[cls.task].items() if name not in DROPPED}

    def __init__(self) -> None:
        self.device: Device | None = None

    def weights_dir(self) -> Path:
        return get_weights_dir() / TASK_ID_WEIGHTS_CONFIGS[self.task_id]["foldername"]

    def prepare(self, device: Device) -> bool:
        self.device = device
        folder = self.weights_dir()
        if folder.is_dir() and not _has_checkpoint(folder):  # an interrupted download: fetch it again
            log.warning("%s add-on weights incomplete, downloading again: %s", self.name, folder)
            shutil.rmtree(folder)
        if not folder.is_dir():
            log.info("Downloading %s add-on weights (TotalSegmentator task %d)", self.name, self.task_id)
            start = time.perf_counter()
            try:
                download_pretrained_weights(self.task_id)
            except Exception:
                log.exception("%s add-on unavailable: weights download failed", self.name)
                return False
            log.info("Downloaded %s add-on weights in %.1f s", self.name, time.perf_counter() - start)
        if not _has_checkpoint(folder):
            log.error("%s add-on unavailable: no checkpoint in %s", self.name, folder)
            return False
        return True

    def run(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image | None:
        raise NotImplementedError(f"{self.name} add-on: run not written yet")

    def describe(self) -> dict:
        return {
            "addon": self.name,
            "totalsegmentator": version("TotalSegmentator"),
            "task": self.task,
            "task_id": self.task_id,
        }


def _shared_id(totalsegmentator_name: str) -> int:
    return labels.id_of(SHARED_NAME[totalsegmentator_name])


def _has_checkpoint(folder: Path) -> bool:
    return any(folder.rglob("checkpoint_final.pth"))


class KidneyAddOn(TotalSegmentatorAddOn):
    name, task = "kidney", "kidney_cysts"


class LiverAddOn(TotalSegmentatorAddOn):
    name, task = "liver", "liver_vessels"


# Run order.
ADDONS: dict[str, type[AddOn]] = {
    "kidney": KidneyAddOn,
    "liver": LiverAddOn,
}
