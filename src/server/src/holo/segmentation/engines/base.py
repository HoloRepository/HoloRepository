from abc import ABC, abstractmethod
from typing import Any

import SimpleITK as sitk

from holo.devices import Device
from holo.timing import StageTimer


class Engine(ABC):
    """A base segmentation model. Created and loaded once at startup, then runs every job."""

    @abstractmethod
    def load(self, device: Device) -> None:
        """Load the weights onto the device and warm up."""

    @abstractmethod
    def segment(self, ct: sitk.Image, timer: StageTimer) -> sitk.Image:
        """Standard CT (Int16 HU) → uint16 label map on the CT's grid, with ids from the shared label list."""

    @abstractmethod
    def describe(self) -> dict[str, Any]:
        """Engine name, model revision and settings, for the job's run.json."""
