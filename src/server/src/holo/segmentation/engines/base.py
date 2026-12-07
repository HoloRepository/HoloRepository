from abc import ABC, abstractmethod
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any

import SimpleITK as sitk

from holo.devices import Device
from holo.timing import StageTimer


@dataclass(frozen=True)
class Segmentation:
    """One engine run's labels, with ids from the shared label list."""

    labels: sitk.Image
    """uint16 label map on the CT's grid: what is saved and shown in the slice view."""
    model_grid: sitk.Image | None = None
    """The same labels on the grid the model predicted on (finer than thick-slice CT): meshed when it is finer."""
    second: sitk.Image | None = None
    """Per voxel of `labels`, the model's next best label where it scores it as present, else 0: what a piece the
    clean-up finds out of place becomes. None: the engine has none."""
    model_grid_second: sitk.Image | None = None
    """The same on `model_grid`."""


class Engine(ABC):
    """A base segmentation model. Created and loaded once at startup, then runs every job."""

    @abstractmethod
    def load(self, device: Device) -> None:
        """Load the weights onto the device and warm up."""

    @abstractmethod
    def work(self, ct: sitk.Image) -> int:
        """How much work segmenting `ct` is, from its size alone: what the ETA's rates are per. In model windows
        (NV-Segment-CT's sliding-window count), whatever the engine: the server keeps one set of rates for every model,
        so an engine counting other units would skew every job's estimate."""

    @abstractmethod
    def segment(
        self, ct: sitk.Image, timer: StageTimer, progress: Callable[[int, int], None] | None = None
    ) -> Segmentation:
        """Standard CT (Int16 HU) → its labels. `progress(done, total)`: (0, total) when inference starts, then
        work done as it goes, and (total, total) once inference is over (the ETA's pace comes from done / total)."""

    @abstractmethod
    def describe(self) -> dict[str, Any]:
        """Engine name, model revision and settings, for the job's run.json."""
