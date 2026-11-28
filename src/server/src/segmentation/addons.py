"""Optional add-ons that refine the base label map, looked up by name. Stubs until step 6."""

from abc import ABC, abstractmethod

import SimpleITK as sitk

from segmentation.devices import Device


class AddOn(ABC):
    """Prepared once at startup; its model is loaded on each run."""

    @abstractmethod
    def prepare(self, device: Device) -> bool:
        """Download missing weights; False when unavailable (extra not installed)."""

    @abstractmethod
    def run(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image | None:
        """The merged label map, or None when skipped (organ missing or tiny)."""

    @abstractmethod
    def describe(self) -> dict:
        """TotalSegmentator version, task id and settings, for the job's run.json."""


class KidneyAddOn(AddOn):
    def prepare(self, device: Device) -> bool:
        raise NotImplementedError("Kidney add-on: step 6")

    def run(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image | None:
        raise NotImplementedError("Kidney add-on: step 6")

    def describe(self) -> dict:
        return {"addon": "kidney"}


class LiverAddOn(AddOn):
    def prepare(self, device: Device) -> bool:
        raise NotImplementedError("Liver add-on: step 6")

    def run(self, ct: sitk.Image, label_map: sitk.Image) -> sitk.Image | None:
        raise NotImplementedError("Liver add-on: step 6")

    def describe(self) -> dict:
        return {"addon": "liver"}


# Run order.
ADDONS: dict[str, type[AddOn]] = {
    "kidney": KidneyAddOn,
    "liver": LiverAddOn,
}
