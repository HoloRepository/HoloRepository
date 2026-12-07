"""Slab scores → labels on the CT's grid."""

from typing import Literal

import numpy as np
import SimpleITK as sitk
import torch
import torch.nn.functional as F
from monai.data.utils import orientation_ras_lps

from holo.devices import Device
from holo.segmentation import labels as label_list
from holo.segmentation.engines.nv_segment_ct.inference import Slab
from holo.segmentation.engines.nv_segment_ct.model import AIRWAY, EVERYTHING
from holo.segmentation.engines.nv_segment_ct.preprocess import Prepared, ct_affine

Choice = Literal["original", "nvidia"]
CHUNK = 250_000  # CT voxels interpolated at once: 118 float32 scores each, about 0.1 GB
LUNG_LOBES = frozenset(i for i, label in label_list.BY_ID.items() if label.name.startswith(("left lung", "right lung")))


def _tables(device: torch.device) -> tuple[torch.Tensor, torch.Tensor]:
    """EVERYTHING's ids by channel, and which channels are lung lobes, on the device (made once per device)."""
    key = (device, EVERYTHING)
    if key not in _TABLES:
        ids = torch.tensor(EVERYTHING, dtype=torch.uint8, device=device)
        lungs = torch.tensor([i in LUNG_LOBES for i in EVERYTHING], dtype=torch.bool, device=device)
        _TABLES[key] = ids, lungs
    return _TABLES[key]


_TABLES: dict[tuple[torch.device, tuple[int, ...]], tuple[torch.Tensor, torch.Tensor]] = {}


def choose(scores: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
    """Labels and second labels from [118, ...] scores (CHANNELS: EVERYTHING's, then the airway's).

    Label: the release's rule, the best of EVERYTHING's channels (the first on a tie), 0 where every score is ≤ 0;
    then the airway where its score is > 0 and the label is background or a lung lobe (the bronchi run inside the
    lungs). Second label: the next best channel where its score is > 0, else 0; where the airway is laid, the label it
    displaced (the lung lobe, or 0); what a piece the height check drops becomes. `scores` is left as it was (changed in place meanwhile: no copy of it is made).
    """
    ids, lungs = _tables(scores.device)
    classes = scores[:-1]
    best, channel = classes.max(dim=0)
    labels = torch.where(best > 0, ids[channel], 0)
    # The best out of the way, the max is the second best: 2-3x a max, against 10x for topk on the CPU.
    winner = channel.unsqueeze(0)
    kept = classes.gather(0, winner)
    classes.scatter_(0, winner, -torch.inf)
    runner_up, second_channel = classes.max(dim=0)
    classes.scatter_(0, winner, kept)
    second = torch.where(runner_up > 0, ids[second_channel], 0)
    airway = (scores[-1] > 0) & ((best <= 0) | lungs[channel])
    second = torch.where(airway, labels, second)
    return torch.where(airway, AIRWAY, labels).to(torch.uint8), second.to(torch.uint8)


class LabelMap:
    """The label map on the CT's grid, filled slab by slab as `stream` yields them, and on the 1.5 mm grid (for
    meshing: thick-slice CT leaves 3-5 mm steps on the CT grid that the model's own grid doesn't have); and on each
    grid the second labels (`choose`)."""

    def __init__(self, ct: sitk.Image, prepared: Prepared, device: Device, choice: Choice) -> None:
        self.ct = ct
        self.affine = prepared.affine  # model grid voxel → RAS world
        self.choice = choice
        self.grid_sample = device.grid_sample  # False: interpolate on the CPU, as preprocessing does
        self.model_shape = tuple(prepared.image.shape[2:])  # X, Y, Z of the 1.5 mm grid
        self.model_labels = torch.zeros(self.model_shape, dtype=torch.uint8, device=device.device)
        self.model_second = torch.zeros_like(self.model_labels)
        if choice == "original":
            self.labels = torch.zeros(ct.GetSize(), dtype=torch.uint8, device=device.device)  # [X, Y, Z] of the CT
            self.second = torch.zeros_like(self.labels)
            self.ct_to_model = torch.linalg.solve(self.affine, ct_affine(ct))  # CT voxel → model grid voxel
            self.previous: torch.Tensor | None = None  # last slice of the previous slab, [118, X, Y, 1]
        else:
            self.labels, self.second = self.model_labels, self.model_second  # chosen on the 1.5 mm grid

    def add(self, slab: Slab) -> None:
        """original: label the CT voxels that fall in this slab, from interpolated scores (keep the slab's last
        slice: the next slab's first CT voxels interpolate across it). Both: label the slab on the 1.5 mm grid."""
        self.model_labels[:, :, slab.z], self.model_second[:, :, slab.z] = choose(slab.scores)
        if self.choice == "nvidia":
            return

        # The block of model slices this slab can interpolate in: the previous slab's last slice + this slab.
        block = slab.scores if self.previous is None else torch.cat([self.previous, slab.scores], dim=-1)
        block_start = slab.z.start - (self.previous is not None)
        self.previous = slab.scores[..., -1:].clone()
        if not self.grid_sample:
            block = block.cpu()

        # CT voxels owned by this slab: model z in [low, high). A voxel needs the slice above it, which comes with
        # the next slab, so ownership lags one slice; the first and last slabs reach the box's outer edges (±0.5).
        last = slab.z.stop == self.model_shape[2]
        low = -0.5 if block_start == slab.z.start else block_start
        high = self.model_shape[2] - 0.5 if last else slab.z.stop - 1
        box = self._ct_box(low, high)
        if box is None:
            return
        ijk = torch.stack(torch.meshgrid(*box, indexing="ij"), dim=-1).reshape(-1, 3)  # CT voxel indices
        model_xyz = self._to_model(ijk)
        x, y, z = model_xyz.unbind(-1)
        owned = (z >= low) & (z < high)
        for axis, n in ((x, self.model_shape[0]), (y, self.model_shape[1])):
            owned &= (axis >= -0.5) & (axis < n - 0.5)  # outside the body box: stays 0
        ijk, model_xyz = ijk[owned], model_xyz[owned]

        for first in range(0, len(ijk), CHUNK):
            chunk = model_xyz[first : first + CHUNK]
            offset = torch.tensor([0.0, 0.0, block_start], device=chunk.device)
            scores = _interpolate(block, (chunk - offset).to(block.device))
            i, j, k = ijk[first : first + CHUNK].unbind(-1)
            chosen, second = choose(scores)
            self.labels[i, j, k] = chosen.to(self.labels.device)
            self.second[i, j, k] = second.to(self.labels.device)

    def _ct_box(self, low: float, high: float) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor] | None:
        """CT index ranges (one per axis) covering the model region z in [low, high]; None when it misses the CT."""
        model_to_ct = torch.linalg.inv(self.ct_to_model)
        nx, ny, _ = self.model_shape
        corners = torch.tensor(
            [[x, y, z, 1.0] for x in (-0.5, nx - 0.5) for y in (-0.5, ny - 0.5) for z in (low, high)],
            dtype=torch.float64,
        )
        ct = (model_to_ct @ corners.T)[:3]
        ranges = []
        for axis, size in enumerate(self.ct.GetSize()):
            start = max(int(np.floor(ct[axis].min().item())) - 1, 0)
            stop = min(int(np.ceil(ct[axis].max().item())) + 2, size)
            if start >= stop:
                return None
            ranges.append(torch.arange(start, stop, device=self.labels.device))
        return ranges[0], ranges[1], ranges[2]

    def _to_model(self, ijk: torch.Tensor) -> torch.Tensor:
        """CT voxel indices [N, 3] → model grid positions [N, 3], float32 on the device.

        Element by element rather than a matrix product, so a voxel gets the same position in every slab (a matmul's
        rounding can depend on the batch) and the ownership test can't give it to two slabs or none.
        """
        m = self.ct_to_model.to(torch.float32).tolist()
        ijk = ijk.to(torch.float32)
        i, j, k = ijk.unbind(-1)
        return torch.stack([m[r][0] * i + m[r][1] * j + m[r][2] * k + m[r][3] for r in range(3)], dim=-1)

    def image(self, second: bool = False) -> sitk.Image:
        """The finished uint16 label map (or uint8 second labels) with the CT's exact geometry (nvidia: nearest-neighbour
        onto the CT grid)."""
        if self.choice == "original":
            labels = _to_image(self.second, sitk.sitkUInt8) if second else _to_image(self.labels)
            labels.CopyInformation(self.ct)
            return labels
        return sitk.Resample(
            self.model_grid_image(second),
            self.ct,
            sitk.Transform(),
            sitk.sitkNearestNeighbor,
            0,
            sitk.sitkUInt8 if second else sitk.sitkUInt16,
        )

    def model_grid_image(self, second: bool = False) -> sitk.Image:
        """The finished uint16 label map (or uint8 second labels) on the 1.5 mm grid, with its geometry (only the body
        box: 0 outside it)."""
        labels = _to_image(self.model_second, sitk.sitkUInt8) if second else _to_image(self.model_labels)
        # The 1.5 mm grid's geometry, from its affine back to SimpleITK's LPS spacing / direction / origin.
        lps = orientation_ras_lps(self.affine.numpy())
        spacing = np.linalg.norm(lps[:3, :3], axis=0)
        labels.SetSpacing(spacing.tolist())
        labels.SetDirection((lps[:3, :3] / spacing).flatten().tolist())
        labels.SetOrigin(lps[:3, 3].tolist())
        return labels


def _to_image(labels: torch.Tensor, pixel: int = sitk.sitkUInt16) -> sitk.Image:
    """[X, Y, Z] uint8 labels → a uint16 (or uint8) SimpleITK image (geometry not set). Reordered to [Z, Y, X] where
    the labels are (on a GPU: 10x faster than numpy's strided copy, 5 s for 200 M voxels)."""
    array = labels.permute(2, 1, 0).contiguous().cpu().numpy()
    return sitk.GetImageFromArray(array.astype(np.uint16) if pixel == sitk.sitkUInt16 else array)


def _interpolate(block: torch.Tensor, xyz: torch.Tensor) -> torch.Tensor:
    """Trilinear scores [118, N] of `block` [118, X, Y, Z] at positions [N, 3] in its voxel indices (border-clamped)."""
    size = torch.tensor(block.shape[1:], dtype=torch.float32, device=xyz.device)
    grid = (2 * xyz + 1) / size - 1  # grid_sample's coordinates, align_corners=False
    grid = grid.flip(-1).view(1, 1, 1, -1, 3)  # grid_sample lists the last axis first
    return F.grid_sample(block[None], grid, mode="bilinear", padding_mode="border", align_corners=False)[0, :, 0, 0]
