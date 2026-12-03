"""Slab scores → labels on the CT's grid."""

from typing import Literal

import numpy as np
import SimpleITK as sitk
import torch
import torch.nn.functional as F
from monai.data.utils import orientation_ras_lps

from holo.devices import Device
from holo.segmentation.engines.nv_segment_ct.inference import Slab
from holo.segmentation.engines.nv_segment_ct.model import EVERYTHING
from holo.segmentation.engines.nv_segment_ct.preprocess import Prepared, ct_affine

Choice = Literal["original", "nvidia"]
CHUNK = 250_000  # CT voxels interpolated at once: 117 float32 scores each, about 0.1 GB


def choose(scores: torch.Tensor) -> torch.Tensor:
    """The release's label rule on [117, ...] scores: the best channel's shared id, 0 where every score is ≤ 0."""
    ids = torch.tensor(EVERYTHING, dtype=torch.uint8, device=scores.device)
    best, channel = scores.max(dim=0)
    labels = ids[channel]
    labels[best <= 0] = 0
    return labels


class LabelMap:
    """The label map on the CT's grid, filled slab by slab as `stream` yields them, and on the 1.5 mm grid (for
    meshing: thick-slice CT leaves 3-5 mm steps on the CT grid that the model's own grid doesn't have)."""

    def __init__(self, ct: sitk.Image, prepared: Prepared, device: Device, choice: Choice) -> None:
        self.ct = ct
        self.affine = prepared.affine  # model grid voxel → RAS world
        self.choice = choice
        self.grid_sample = device.grid_sample  # False: interpolate on the CPU, as preprocessing does
        self.model_shape = tuple(prepared.image.shape[2:])  # X, Y, Z of the 1.5 mm grid
        self.model_labels = torch.zeros(self.model_shape, dtype=torch.uint8, device=device.device)
        if choice == "original":
            self.labels = torch.zeros(ct.GetSize(), dtype=torch.uint8, device=device.device)  # [X, Y, Z] of the CT
            self.ct_to_model = torch.linalg.solve(self.affine, ct_affine(ct))  # CT voxel → model grid voxel
            self.previous: torch.Tensor | None = None  # last slice of the previous slab, [117, X, Y, 1]
        else:
            self.labels = self.model_labels  # chosen on the 1.5 mm grid

    def add(self, slab: Slab) -> None:
        """original: label the CT voxels that fall in this slab, from interpolated scores (keep the slab's last
        slice: the next slab's first CT voxels interpolate across it). Both: label the slab on the 1.5 mm grid."""
        self.model_labels[:, :, slab.z] = choose(slab.scores)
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
            self.labels[i, j, k] = choose(scores).to(self.labels.device)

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

    def image(self) -> sitk.Image:
        """The finished uint16 label map with the CT's exact geometry (nvidia: nearest-neighbour onto the CT grid)."""
        if self.choice == "original":
            labels = _to_image(self.labels)
            labels.CopyInformation(self.ct)
            return labels
        return sitk.Resample(
            self.model_grid_image(), self.ct, sitk.Transform(), sitk.sitkNearestNeighbor, 0, sitk.sitkUInt16
        )

    def model_grid_image(self) -> sitk.Image:
        """The finished uint16 label map on the 1.5 mm grid, with its geometry (only the body box: 0 outside it)."""
        labels = _to_image(self.model_labels)
        # The 1.5 mm grid's geometry, from its affine back to SimpleITK's LPS spacing / direction / origin.
        lps = orientation_ras_lps(self.affine.numpy())
        spacing = np.linalg.norm(lps[:3, :3], axis=0)
        labels.SetSpacing(spacing.tolist())
        labels.SetDirection((lps[:3, :3] / spacing).flatten().tolist())
        labels.SetOrigin(lps[:3, 3].tolist())
        return labels


def _to_image(labels: torch.Tensor) -> sitk.Image:
    """[X, Y, Z] uint8 labels → a uint16 SimpleITK image (geometry not set)."""
    return sitk.GetImageFromArray(labels.cpu().numpy().transpose(2, 1, 0).astype(np.uint16))  # [Z, Y, X]


def _interpolate(block: torch.Tensor, xyz: torch.Tensor) -> torch.Tensor:
    """Trilinear scores [117, N] of `block` [117, X, Y, Z] at positions [N, 3] in its voxel indices (border-clamped)."""
    size = torch.tensor(block.shape[1:], dtype=torch.float32, device=xyz.device)
    grid = (2 * xyz + 1) / size - 1  # grid_sample's coordinates, align_corners=False
    grid = grid.flip(-1).view(1, 1, 1, -1, 3)  # grid_sample lists the last axis first
    return F.grid_sample(block[None], grid, mode="bilinear", padding_mode="border", align_corners=False)[0, :, 0, 0]
