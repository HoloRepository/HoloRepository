"""The NV-Segment-CT network (MONAI's vista3d132): build, warm up, run windows."""

import logging
from collections.abc import Sequence
from pathlib import Path

import torch
from monai.networks.nets.vista3d import VISTA3D, vista3d132
from safetensors.torch import load_file

from holo.devices import Device

log = logging.getLogger(__name__)

WINDOW = 128  # voxels per side
# The release's EVERYTHING_LABEL: 1-132 minus parent classes (2, 20, 21), tumours/lesions and 16, 18, 25, 131, 132.
EXCLUDED = {2, 16, 18, 20, 21, 23, 24, 25, 26, 27, 128, 129, 130, 131, 132}
EVERYTHING = tuple(i for i in range(1, 133) if i not in EXCLUDED)  # 117 ids the label is chosen among
# Also asked for the airway: left out of the release's everything mode, but it needs no clicks. Not chosen among the
# others; laid over background and lung (mapping.choose). One more class: about 1/118 more inference work.
AIRWAY = 132
CHANNELS = (*EVERYTHING, AIRWAY)  # classes asked of the model, in output channel order


def build(weights: Path, device: Device) -> VISTA3D:
    """vista3d132 with the weights loaded strictly, in eval mode, on the device."""
    state = {key.removeprefix("network."): value for key, value in load_file(weights).items()}
    model = vista3d132(encoder_embed_dim=48, in_channels=1)
    model.load_state_dict(state, strict=True)
    return model.eval().to(device.device)


def forward(model: VISTA3D, windows: torch.Tensor, coords: Sequence[Sequence[slice]], device: Device) -> torch.Tensor:
    """Scores [n, 118, 128³] (CHANNELS) for windows [n, 1, 128³], called as MONAI's sliding window does.

    `coords`: each window's slices in the padded volume (with_coord=True).
    """
    classes = torch.tensor(CHANNELS, device=device.device).unsqueeze(1)  # [118, 1]
    reduced = device.precision is not None
    with torch.inference_mode(), torch.autocast(device.type, dtype=device.precision, enabled=reduced):
        return model(windows, patch_coords=list(coords), class_vector=classes, transpose=True)


def warm_up(model: VISTA3D, device: Device) -> float | None:
    """Run one dummy window, so the first job doesn't pay for kernel setup. Returns the GB one window needs (None
    when it can't be measured: CPU)."""
    device.reset_peak()
    before = device.used_gb()
    window = torch.zeros(1, 1, WINDOW, WINDOW, WINDOW, device=device.device)
    coords = [(slice(0, 1), slice(None), slice(0, WINDOW), slice(0, WINDOW), slice(0, WINDOW))]
    scores = forward(model, window, coords, device)
    if scores.shape[1] != len(CHANNELS):
        raise RuntimeError(f"NV-Segment-CT returned {scores.shape[1]} classes, expected {len(CHANNELS)}")
    peak, _ = device.peak_gb()  # syncs first
    return None if peak is None or before is None else round(max(peak - before, 0.0), 2)
