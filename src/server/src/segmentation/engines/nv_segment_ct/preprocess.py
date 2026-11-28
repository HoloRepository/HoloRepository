"""Standard CT → the model's input, as the release's vista3d_pipeline.py (step 3.3). SKELETON: partly written.

Order (release): resample to 1.5 mm on raw HU → crop to the body → scale HU to [0, 1] → orient to RAS → float32.
MONAI's own transforms with the release's settings wherever possible (decided 2026-11-28). Own code only where
there is a reason: `to_tensor` (the CT arrives in memory as SimpleITK; LoadImage only reads files) and
`resample_on_device` (grid_sample in float32 on the device: same labels, faster; MONAI's Spacing is the fallback).

The image travels as a MONAI MetaTensor: channel-first [1, X, Y, Z] in MONAI's axis order, carrying its affine
(voxel index → RAS world, MONAI's convention). MONAI's transforms update that affine themselves.
"""

from dataclasses import dataclass

import numpy as np
import SimpleITK as sitk
import torch
import torch.nn.functional as F
from monai.data.meta_tensor import MetaTensor
from monai.data.utils import (
    AFFINE_TOL,
    compute_shape_offset,
    orientation_ras_lps,
    zoom_affine,
)
from monai.transforms.compose import Compose
from monai.transforms.croppad.array import CropForeground
from monai.transforms.intensity.array import ScaleIntensityRange
from monai.transforms.spatial.array import Orientation, Spacing

from segmentation.devices import Device

SPACING = (1.5, 1.5, 1.5)  # mm, the model's grid
CROP_MARGIN = 10  # voxels at 1.5 mm, each side, around voxels > 0 HU
HU_RANGE = (-963.8247715525971, 1053.678477684517)  # scaled to [0, 1] and clipped; the release's exact values

# The release's MONAI transforms with its settings. Its other Spacing defaults (border padding, align_corners=False,
# float64 computation) are the release's too.
RESAMPLE_WITH_MONAI = Spacing(pixdim=SPACING, mode="bilinear")  # fallback on the CPU when grid_sample can't run
CROP_SCALE_ORIENT = Compose([
    CropForeground(margin=CROP_MARGIN, allow_smaller=True),  # default select_fn: voxels > 0, so on raw HU
    ScaleIntensityRange(a_min=HU_RANGE[0], a_max=HU_RANGE[1], b_min=0.0, b_max=1.0, clip=True),
    Orientation(axcodes="RAS", labels=(("L", "R"), ("P", "A"), ("I", "S"))),  # today's default
])  # fmt: skip


class NoBodyError(ValueError):
    """The scan has nothing for the crop to keep; the job fails with this message."""


@dataclass(frozen=True)
class Prepared:
    """The model's input and where it sits in the world; all that inference (3.5) and mapping back (3.6) need."""

    image: torch.Tensor  # [1, 1, X, Y, Z] float32 on the device, a plain tensor (not a MetaTensor) for the model
    affine: torch.Tensor  # 4 × 4 float64, CPU: voxel of `image` → RAS world. The crop and orientation are in it,
    # so a CT voxel maps back through it alone; positions that land outside `image` are outside the body box → 0.


def preprocess(ct: sitk.Image, device: Device) -> Prepared:
    """`to_tensor` → resample (`resample_on_device` if `device.grid_sample`, else RESAMPLE_WITH_MONAI on the CPU
    then move to the device) → CROP_SCALE_ORIENT → Prepared (batch axis added, MetaTensor → plain tensor via
    `as_tensor()`, affine to the CPU in float64).

    Call `require_foreground` on the resampled image, before CROP_SCALE_ORIENT.

    `segment` times the whole call as one stage (`with timer("preprocessing")`).
    """
    image = to_tensor(ct)
    if device.grid_sample:
        resampled = resample_on_device(image, device)
    else:
        resampled = RESAMPLE_WITH_MONAI(image).to(device.device)  # a MetaTensor keeps its affine when moved
    require_foreground(resampled)
    ready: MetaTensor = CROP_SCALE_ORIENT(resampled)  # type: ignore[assignment] (Compose returns Any)
    return Prepared(
        image=ready.as_tensor()[None],  # [1, 1, X, Y, Z]; plain tensor, so MONAI's metadata stays out of the model
        affine=ready.affine.detach().cpu().to(torch.float64),
    )


def to_tensor(ct: sitk.Image) -> MetaTensor:
    """The CT as a [1, X, Y, Z] float32 HU MetaTensor on the CPU, with its RAS affine.

    Must equal what MONAI's LoadImage gives for the same ct.nii (that is what the release read). Test against it.
    """
    array = sitk.GetArrayFromImage(ct)  # [Z, Y, X]
    image = torch.from_numpy(array.transpose(2, 1, 0).astype("float32"))[None]  # [1, X, Y, Z], copied, contiguous

    # As MONAI's ITKReader._get_affine: voxel axis i steps direction column i × spacing i, starting at the origin.
    lps = np.eye(4)
    lps[:3, :3] = np.reshape(ct.GetDirection(), (3, 3)) @ np.diag(ct.GetSpacing())
    lps[:3, 3] = ct.GetOrigin()
    return MetaTensor(image, affine=torch.from_numpy(orientation_ras_lps(lps)))  # flips x and y: LPS → RAS


def require_foreground(image: torch.Tensor) -> None:
    """Raise NoBodyError when no voxel is above 0 HU: CropForeground would silently return an empty image and
    inference would crash later with an unclear error. Same test as CropForeground's (voxels > 0), on the same
    resampled image, so it raises exactly when the crop would be empty."""
    if not bool((image > 0).any()):
        raise NoBodyError("The scan has no voxel above 0 HU, so no body was found to segment. Check it is a CT in HU.")


def resample_on_device(image: MetaTensor, device: Device) -> MetaTensor:
    """`image` resampled to SPACING with grid_sample on the device in float32 → MetaTensor with the new affine.

    Output shape and affine exactly as MONAI's Spacing computes them, in float64 on the CPU: Spacing.__call__ uses
    `zoom_affine(affine, SPACING, diagonal=False)` then `compute_shape_offset(shape, affine, new_affine,
    scale_extent=False)` and puts the offset in the new affine's translation. Reuse those helpers.

    Then for each output voxel: new affine → world → inverse of the input affine → input voxel index →
    grid_sample's [-1, 1] coordinates (align_corners=False), axis order reversed (grid_sample wants last axis first).
    Bilinear, border padding, align_corners=False, as Spacing. The index → index matrix in float64 on the CPU, the
    grid in float32 on the device. Test: same shape and affine as RESAMPLE_WITH_MONAI, values within float32 noise.
    """
    affine = image.affine.numpy()
    shape = tuple(image.shape[1:])

    # Output grid exactly as Spacing.__call__ computes it.
    new_affine = zoom_affine(affine, SPACING, diagonal=False)
    new_shape, offset = compute_shape_offset(shape, affine, new_affine, scale_extent=False)
    new_affine[:3, 3] = offset[:3]
    new_shape = tuple(int(n) for n in new_shape)

    out_to_in = np.linalg.solve(affine, new_affine)  # output voxel index → input voxel index (MONAI's xform)
    if np.allclose(out_to_in, np.eye(4), atol=AFFINE_TOL) and new_shape == shape:  # Spacing skips this case too
        return MetaTensor(image.as_tensor().to(device.device), affine=image.affine)

    # grid_sample's coordinates: -1 / +1 are the outer edges of the first / last voxel (align_corners=False),
    # listed last axis first.
    theta = _to_grid_coords(shape) @ out_to_in @ np.linalg.inv(_to_grid_coords(new_shape))
    reverse = np.eye(4)[[2, 1, 0, 3]]
    theta = reverse @ theta @ reverse
    theta32 = torch.tensor(theta[:3], dtype=torch.float32, device=device.device)[None]  # [1, 3, 4]
    grid = F.affine_grid(theta32, [1, 1, *new_shape], align_corners=False)  # [1, X', Y', Z', 3]
    voxels = image.as_tensor().to(device.device, torch.float32)[None]  # [1, 1, X, Y, Z]
    resampled = F.grid_sample(voxels, grid, mode="bilinear", padding_mode="border", align_corners=False)
    return MetaTensor(resampled[0], affine=torch.from_numpy(new_affine))


def _to_grid_coords(shape: tuple[int, ...]) -> np.ndarray:
    """Voxel index → grid_sample's [-1, 1] coordinate per axis, align_corners=False: (2 i + 1) / n − 1."""
    size = np.asarray(shape, dtype=np.float64)
    matrix = np.eye(4)
    matrix[:3, :3] = np.diag(2 / size)
    matrix[:3, 3] = 1 / size - 1
    return matrix
