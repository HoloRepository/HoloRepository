"""NV-Segment-CT engine (nvidia/NV-Segment-CT)."""

import logging
import time

import SimpleITK as sitk
import torch

from segmentation import labels
from segmentation.devices import Device
from segmentation.engines.base import Engine
from segmentation.engines.nv_segment_ct import model
from segmentation.engines.nv_segment_ct.inference import OVERLAP, pad, plan_rows, stream
from segmentation.engines.nv_segment_ct.mapping import Choice, LabelMap
from segmentation.engines.nv_segment_ct.preprocess import preprocess
from segmentation.engines.nv_segment_ct.weights import REVISION, WEIGHTS, ensure_weights
from segmentation.timing import StageTimer

log = logging.getLogger(__name__)

LABEL_CHOICE: Choice = "original"  # labels chosen on the CT grid; "nvidia": on the 1.5 mm grid


class NVSegmentCT(Engine):
    def __init__(self) -> None:
        self.device: Device | None = None
        self.model: model.VISTA3D | None = None
        self.window_gb: float | None = None  # memory one window needs, from warm-up

    def load(self, device: Device) -> None:
        start = time.perf_counter()
        weights = ensure_weights()[WEIGHTS]
        if device.type == "cuda":
            torch.backends.cudnn.benchmark = True  # fastest conv algorithms for the fixed window size
        self.model = model.build(weights, device)
        loaded = time.perf_counter()
        self.window_gb = model.warm_up(self.model, device)
        self.device = device
        log.info(
            "NV-Segment-CT loaded on %s in %.1f s, warm-up %.1f s, %s GB per window",
            device.device, loaded - start, time.perf_counter() - loaded, self.window_gb,
        )  # fmt: skip

    def segment(self, ct: sitk.Image, timer: StageTimer) -> tuple[sitk.Image, dict[int, str]]:
        if self.device is None or self.model is None:
            raise RuntimeError("NV-Segment-CT: call load() before segment()")
        with timer("preprocessing"):
            prepared = preprocess(ct, self.device)
        padded, padding = pad(prepared.image)
        x, y, z = padded.shape[2:]
        rows = plan_rows((x, y, z))
        label_map = LabelMap(ct, prepared, self.device, LABEL_CHOICE)
        for slab in stream(self.model, padded, padding, rows, self.device, self.window_gb, timer):  # times "inference"
            with timer("mapping back"):
                label_map.add(slab)
        with timer("mapping back"):
            image = label_map.image()
        names = {i: labels.name_of(i) for i in model.EVERYTHING}
        stages = timer.report()["stages"]
        log.info(
            "NV-Segment-CT: %d x %d x %d CT, %d rows; %s",
            *ct.GetSize(), len(rows),
            ", ".join(f"{stage} {v['seconds']} s (device {v['device_gb']} GB, RAM {v['ram_gb']} GB)"
                      for stage, v in stages.items() if stage in ("preprocessing", "inference", "mapping back")),
        )  # fmt: skip
        return image, names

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
