"""NV-Segment-CT engine (nvidia/NV-Segment-CT)."""

import logging
import time
from collections.abc import Callable
from typing import Any

import SimpleITK as sitk
import torch

from holo.devices import Device
from holo.segmentation.engines.base import Engine, Segmentation
from holo.segmentation.engines.nv_segment_ct import model
from holo.segmentation.engines.nv_segment_ct.inference import OVERLAP, pad, plan_rows, stream
from holo.segmentation.engines.nv_segment_ct.mapping import Choice, LabelMap
from holo.segmentation.engines.nv_segment_ct.model import WINDOW
from holo.segmentation.engines.nv_segment_ct.preprocess import ct_affine, output_grid, preprocess
from holo.segmentation.engines.nv_segment_ct.weights import REVISION, WEIGHTS, ensure_weights
from holo.timing import StageTimer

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
            # The same labels on every run (with one window per pass, inference.per_pass): autotuned algorithms change
            # between runs and differ by 30-120 voxels per scan. Costs about 11% of inference on cream (Quadro RTX 6000), saves the autotuning's 5 s first job.
            torch.backends.cudnn.benchmark = False
            torch.backends.cudnn.deterministic = True
        self.model = model.build(weights, device)
        loaded = time.perf_counter()
        self.window_gb = model.warm_up(self.model, device)
        self.device = device
        log.info(
            "NV-Segment-CT loaded on %s in %.1f s, warm-up %.1f s, %s GB per window",
            device.device, loaded - start, time.perf_counter() - loaded, self.window_gb,
        )  # fmt: skip

    def work(self, ct: sitk.Image) -> int:
        """Windows for the CT on the model's grid, padded as `pad` does; before the crop to the body (unknown until
        preprocessing), so at least what inference runs. Orienting to RAS only reorders the axes: same count."""
        shape, _ = output_grid(ct.GetSize(), ct_affine(ct).numpy())
        x, y, z = (max(WINDOW, n) for n in shape)
        return sum(len(row.windows) for row in plan_rows((x, y, z)))

    def segment(
        self, ct: sitk.Image, timer: StageTimer, progress: Callable[[int, int], None] | None = None
    ) -> Segmentation:
        if self.device is None or self.model is None:
            raise RuntimeError("NV-Segment-CT: call load() before segment()")
        with timer("preprocessing"):
            prepared = preprocess(ct, self.device)
            padded, padding = pad(prepared.image)
            x, y, z = padded.shape[2:]
            rows = plan_rows((x, y, z))
            label_map = LabelMap(ct, prepared, self.device, LABEL_CHOICE)
        slabs = stream(self.model, padded, padding, rows, self.device, self.window_gb, timer, progress)
        for slab in slabs:  # times "inference"
            with timer("mapping back"):
                label_map.add(slab)
        with timer("mapping back"):
            segmentation = Segmentation(
                label_map.image(), label_map.model_grid_image(), label_map.image(True), label_map.model_grid_image(True)
            )
        if progress:  # the end: after the last slabs' mapping back, which the ETA counts as inference
            windows = sum(len(row.windows) for row in rows)
            progress(windows, windows)
        stages = timer.report()["stages"]
        log.info(
            "NV-Segment-CT: %d x %d x %d CT, %d rows; %s",
            *ct.GetSize(), len(rows),
            ", ".join(f"{stage} {v['seconds']} s (device {v['device_gb']} GB, RAM {v['ram_gb']} GB)"
                      for stage, v in stages.items() if stage in ("preprocessing", "inference", "mapping back")),
        )  # fmt: skip
        return segmentation

    def describe(self) -> dict[str, Any]:
        return {
            "engine": "nv-segment-ct",
            "revision": REVISION,
            **(self.device.describe() if self.device else {}),
            "overlap": OVERLAP,
            "label_choice": LABEL_CHOICE,
            "resampling": "grid_sample float32" if self.device and self.device.grid_sample else "MONAI Spacingd, CPU",
            "streaming": True,
        }
