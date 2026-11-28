"""NV-Segment-CT engine (nvidia/NV-Segment-CT in MONAI's vista3d132). Loading done (3.2); segment from 3.3 on."""

import logging
import time

import SimpleITK as sitk
import torch

from segmentation.devices import Device
from segmentation.engines.base import Engine
from segmentation.engines.nv_segment_ct import model
from segmentation.engines.nv_segment_ct.weights import REVISION, WEIGHTS, ensure_weights
from segmentation.timing import StageTimer

log = logging.getLogger(__name__)

OVERLAP = 0.25  # MONAI's default; the release's 0.3 is only for point clicks
LABEL_CHOICE = "original"  # labels chosen on the CT grid; "nvidia" = on the 1.5 mm grid (step 4 compares both)


class NVSegmentCT(Engine):
    def __init__(self) -> None:
        self.device: Device | None = None
        self.model: model.VISTA3D | None = None

    def load(self, device: Device) -> None:
        start = time.perf_counter()
        weights = ensure_weights()[WEIGHTS]
        if device.type == "cuda":
            torch.backends.cudnn.benchmark = True  # picks the fastest conv algorithms for the fixed window size
        self.model = model.build(weights, device)
        loaded = time.perf_counter()
        model.warm_up(self.model, device)
        self.device = device
        log.info(
            "NV-Segment-CT loaded on %s in %.1f s, warm-up %.1f s",
            device.device, loaded - start, time.perf_counter() - loaded,
        )  # fmt: skip

    def segment(self, ct: sitk.Image, timer: StageTimer) -> tuple[sitk.Image, dict[int, str]]:
        raise NotImplementedError("NV-Segment-CT segment: step 3.3-3.6")

    def describe(self) -> dict:
        return {
            "engine": "nv-segment-ct",
            "revision": REVISION,
            **(self.device.describe() if self.device else {}),
            "overlap": OVERLAP,
            "label_choice": LABEL_CHOICE,
            "resampling": "grid_sample float32" if self.device and self.device.grid_sample else "MONAI Spacingd, CPU",
            "streaming": True,
        }
