"""Build NV-Segment-CT (MONAI's vista3d132), load its weights strictly, and run windows through it (step 3.2)."""

import logging
from collections.abc import Sequence
from pathlib import Path

import torch
from monai.networks.nets.vista3d import VISTA3D, vista3d132
from safetensors.torch import load_file

from segmentation.devices import Device

log = logging.getLogger(__name__)

WINDOW = 128  # window side in voxels at 1.5 mm
# The release's EVERYTHING_LABEL: 1-132 minus the parent classes (2, 20, 21) and the classes it never runs
# automatically (tumours, lesions, and 16, 18, 25, 131, 132).
EXCLUDED = {2, 16, 18, 20, 21, 23, 24, 25, 26, 27, 128, 129, 130, 131, 132}
EVERYTHING = tuple(i for i in range(1, 133) if i not in EXCLUDED)  # 117 ids, in the order of the output channels


def build(weights: Path, device: Device) -> VISTA3D:
    """vista3d132 with the safetensors weights (any missing or unexpected key raises), eval mode, on the device."""
    state = {key.removeprefix("network."): value for key, value in load_file(weights).items()}  # release's prefix
    model = vista3d132(encoder_embed_dim=48, in_channels=1)
    model.load_state_dict(state, strict=True)
    return model.eval().to(device.device)


def forward(model: VISTA3D, windows: torch.Tensor, coords: list[Sequence[slice]], device: Device) -> torch.Tensor:
    """Scores [n, 117, 128, 128, 128] for n windows [n, 1, 128, 128, 128], called as MONAI's sliding window calls it.

    `coords` holds each window's slices in the padded volume (what `with_coord=True` passes); the model uses them.
    Runs under the device's autocast when it has a reduced precision.
    """
    classes = torch.tensor(EVERYTHING, device=device.device).unsqueeze(1)  # [117, 1]
    reduced = device.precision is not None
    with torch.inference_mode(), torch.autocast(device.type, dtype=device.precision, enabled=reduced):
        return model(windows, patch_coords=coords, class_vector=classes, transpose=True)


def warm_up(model: VISTA3D, device: Device) -> None:
    """One dummy window: the first run pays for kernel compilation (and cudnn.benchmark's search), not a job."""
    window = torch.zeros(1, 1, WINDOW, WINDOW, WINDOW, device=device.device)
    coords: list[Sequence[slice]] = [(slice(0, 1), slice(None), slice(0, WINDOW), slice(0, WINDOW), slice(0, WINDOW))]
    scores = forward(model, window, coords, device)
    if scores.shape[1] != len(EVERYTHING):
        raise RuntimeError(f"NV-Segment-CT returned {scores.shape[1]} classes, expected {len(EVERYTHING)}")
    device.sync()
