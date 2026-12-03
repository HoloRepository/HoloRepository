from abc import ABC, abstractmethod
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


class Engine(ABC):
    """A base segmentation model. Created and loaded once at startup, then runs every job."""

    @abstractmethod
    def load(self, device: Device) -> None:
        """Load the weights onto the device and warm up."""

    @abstractmethod
    def segment(self, ct: sitk.Image, timer: StageTimer) -> Segmentation:
        """Standard CT (Int16 HU) → its labels."""

    @abstractmethod
    def describe(self) -> dict[str, Any]:
        """Engine name, model revision and settings, for the job's run.json."""
