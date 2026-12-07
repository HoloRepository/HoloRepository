"""Add-ons that refine the base label map with TotalSegmentator models, looked up by name."""

import logging
import os
import shutil
import time
from abc import ABC, abstractmethod
from importlib.metadata import version
from pathlib import Path
from typing import Any

import nibabel as nib
import numpy as np
import SimpleITK as sitk

from holo.ct_input import ras_affine
from holo.devices import Device
from holo.segmentation import labels
from holo.settings import data_dir

# TotalSegmentator keeps its weights and config under this folder; set before any of its modules is imported.
os.environ["TOTALSEG_HOME_DIR"] = str(data_dir() / "totalsegmentator")

from totalsegmentator.config import get_weights_dir, setup_nnunet
from totalsegmentator.libs import download_pretrained_weights
from totalsegmentator.map_tasks_config import DEFAULT_CONFIG, TASK_CONFIGS, TASK_ID_WEIGHTS_CONFIGS
from totalsegmentator.map_to_binary import class_map

setup_nnunet()  # points nnU-Net at those weights (its nnUNet_* variables)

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
MIN_ML = 2.0  # an add-on runs only when one of its main organs reaches this volume in the base map (as the demo)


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


class TotalSegmentatorAddOn(AddOn):
    """An add-on backed by one TotalSegmentator task, run with that task's own settings."""

    name: str
    task: str  # TotalSegmentator task name
    main: tuple[str, ...]  # shared names of the organs it is for: it runs when any of them reaches MIN_ML
    # Set per subclass from TotalSegmentator's task config, so an unknown name fails at import:
    config: dict[
        str, Any
    ]  # the task's settings over TotalSegmentator's defaults (trainer, resampling, model, folds, ...)
    task_id: int
    crop_ids: frozenset[int]  # shared ids of the organs the add-on is cropped around
    margin: list[int]  # voxels added around the crop on each axis
    outputs: dict[int, int]  # add-on label value → shared id (dropped labels left out)
    main_ids: frozenset[int]

    def __init_subclass__(cls, **kwargs) -> None:
        super().__init_subclass__(**kwargs)
        cls.config = {**DEFAULT_CONFIG, **TASK_CONFIGS[cls.task]}
        cls.task_id = cls.config["task_id"]
        cls.crop_ids = frozenset(_shared_id(name) for name in cls.config["crop"])
        cls.margin = list(cls.config["crop_addon"])
        cls.outputs = {value: _shared_id(name) for value, name in class_map[cls.task].items() if name not in DROPPED}
        cls.main_ids = frozenset(labels.id_of(name) for name in cls.main)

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

    def main_organ_ml(self, label_map: sitk.Image) -> float:
        """Volume in mL of the largest main organ in the base map."""
        counts = np.bincount(sitk.GetArrayViewFromImage(label_map).ravel(), minlength=max(self.main_ids) + 1)
        return max(int(counts[i]) for i in self.main_ids) * float(np.prod(label_map.GetSpacing())) / 1000

    def crop_mask(self, label_map: sitk.Image) -> np.ndarray:
        """The crop organs' voxels, [Z, Y, X] uint8 on the label map's grid."""
        return np.isin(sitk.GetArrayViewFromImage(label_map), list(self.crop_ids)).astype(np.uint8)

    def run(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image | None:
        ml = self.main_organ_ml(label_map)
        if ml < MIN_ML:
            log.info("%s add-on skipped: %s at %.1f mL (under %.0f mL)", self.name, " / ".join(self.main), ml, MIN_ML)
            return None
        return self.merge(label_map, self.predict(ct, label_map))

    def hand_back(self, image: sitk.Image) -> sitk.Image:
        array = sitk.GetArrayFromImage(image)  # a copy
        for shared_id in self.outputs.values():
            if (parent := labels.BY_ID[shared_id].parent) is not None:
                array[array == shared_id] = parent
        handed = sitk.GetImageFromArray(array)
        handed.CopyInformation(image)
        return handed

    def merge(self, label_map: sitk.Image, output: sitk.Image) -> sitk.Image:
        """The base map with the add-on's structures replaced by its own: base voxels of those structures go back to
        their parent organ (NV-Segment-CT's kidney cysts → kidney), then the add-on's voxels are written over."""
        merged = sitk.GetArrayFromImage(self.hand_back(label_map))
        found = sitk.GetArrayViewFromImage(output)
        for value, shared_id in self.outputs.items():  # dropped labels (liver tumour) leave the base as it is
            merged[found == value] = shared_id
        image = sitk.GetImageFromArray(merged)
        image.CopyInformation(label_map)
        return image

    def predict(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image:
        """The add-on's own labels on the CT's grid. A failure on a GPU is retried once on the CPU."""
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
        """TotalSegmentator crops the CT around the mask (plus the margin), runs the task and pastes the result back."""
        from totalsegmentator.nnunet import nnUNet_predict_image  # heavy: imported on first use

        # nnU-Net takes "cpu" (all CPU threads) or a torch.device (one CPU thread: the GPU does the work).
        where = "cpu" if device is None or device.type == "cpu" else device.device
        config = self.config
        output, _, _ = nnUNet_predict_image(
            to_nifti(ct),
            None,
            self.task_id,
            model=config["model"],
            folds=config["folds"],
            trainer=config["trainer"],
            plans=config["plans"] or "nnUNetPlans",
            resample=config["resample"],
            crop=to_nifti(self.crop_mask(label_map), label_map),
            crop_addon=self.margin,
            task_name=self.task,
            multilabel_image=True,
            tta=False,
            nr_threads_resampling=1,  # extra worker processes multiply RAM
            nr_threads_saving=1,
            skip_saving=True,
            quiet=True,
            device=where,  # pyright: ignore[reportArgumentType]  (typed str, also takes a torch.device)
        )
        return from_nifti(output, ct)

    def describe(self) -> dict[str, Any]:
        return {
            "addon": self.name,
            "totalsegmentator": version("TotalSegmentator"),
            "task": self.task,
            "task_id": self.task_id,
        }


def to_nifti(image: sitk.Image | np.ndarray, reference: sitk.Image | None = None) -> nib.Nifti1Image:
    """An in-memory NIfTI (RAS, [X, Y, Z]) of a SimpleITK image, or of a [Z, Y, X] array on `reference`'s grid.

    The voxels are a transposed view, not a copy: keep the image alive while the NIfTI is in use.
    """
    if isinstance(image, sitk.Image):
        reference, array = image, sitk.GetArrayViewFromImage(image)
    else:
        array = image
    assert reference is not None
    return nib.Nifti1Image(array.transpose(2, 1, 0), ras_affine(reference))


def from_nifti(nifti: nib.Nifti1Image, reference: sitk.Image) -> sitk.Image:
    """A NIfTI on `reference`'s grid back as a SimpleITK image with exactly its geometry; raises if the grids differ."""
    affine = nifti.affine
    if (
        tuple(nifti.shape) != reference.GetSize()
        or affine is None
        or not np.allclose(affine, ras_affine(reference), atol=1e-4)
    ):
        raise ValueError(
            f"Add-on output is not on the CT's grid (shape {nifti.shape} vs {reference.GetSize()}, or its affine)"
        )
    image = sitk.GetImageFromArray(np.asarray(nifti.dataobj).transpose(2, 1, 0))
    image.CopyInformation(reference)
    return image


def _shared_id(totalsegmentator_name: str) -> int:
    return labels.id_of(SHARED_NAME[totalsegmentator_name])


def _has_checkpoint(folder: Path) -> bool:
    return any(folder.rglob("checkpoint_final.pth"))


class KidneyAddOn(TotalSegmentatorAddOn):
    name, task, main = "kidney", "kidney_cysts", ("left kidney", "right kidney")


class LiverAddOn(TotalSegmentatorAddOn):
    name, task, main = "liver", "liver_vessels", ("liver",)


# Run order.
ADDONS: dict[str, type[AddOn]] = {
    "kidney": KidneyAddOn,
    "liver": LiverAddOn,
}
