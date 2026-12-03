"""Standard CT → model input, as the release: resample to 1.5 mm → crop to the body → scale → orient to RAS.

MONAI's transforms where possible. Own code: `to_tensor` (the CT is in memory; LoadImage reads files) and
`resample_on_device` (float32 grid_sample on the device, faster). The image is a MetaTensor [1, X, Y, Z] carrying
its voxel → RAS world affine.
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

from holo.devices import Device

SPACING = (1.5, 1.5, 1.5)  # mm
CROP_MARGIN = 10  # voxels
HU_RANGE = (-963.8247715525971, 1053.678477684517)  # → [0, 1], the release's values

# The release's transforms and settings.
RESAMPLE_WITH_MONAI = Spacing(pixdim=SPACING, mode="bilinear")  # CPU fallback
CROP_SCALE_ORIENT = Compose([
    CropForeground(margin=CROP_MARGIN, allow_smaller=True),  # keeps voxels > 0, so before scaling
    ScaleIntensityRange(a_min=HU_RANGE[0], a_max=HU_RANGE[1], b_min=0.0, b_max=1.0, clip=True),
    Orientation(axcodes="RAS", labels=(("L", "R"), ("P", "A"), ("I", "S"))),  # today's default
])  # fmt: skip


class NoBodyError(ValueError):
    """No voxel above 0 HU: nothing to segment."""


@dataclass(frozen=True)
class Prepared:
    """The model's input and where it sits in the world."""

    image: torch.Tensor  # [1, 1, X, Y, Z] float32 on the device
    affine: torch.Tensor  # 4 × 4 float64 on the CPU: voxel → RAS world, crop and orientation included


def preprocess(ct: sitk.Image, device: Device) -> Prepared:
    """The CT as the model's input, on the device. Raises NoBodyError for a scan with nothing above 0 HU."""
    image = to_tensor(ct)
    if device.grid_sample:
        resampled = resample_on_device(image, device)
    else:
        resampled = RESAMPLE_WITH_MONAI(image).to(device.device)
    require_foreground(resampled)
    ready: MetaTensor = CROP_SCALE_ORIENT(resampled)  # type: ignore[assignment]
    return Prepared(
        image=ready.as_tensor()[None],  # plain tensor: keeps MONAI metadata out of the model
        affine=ready.affine.detach().cpu().to(torch.float64),
    )


def to_tensor(ct: sitk.Image) -> MetaTensor:
    """The CT as a [1, X, Y, Z] float32 MetaTensor with its RAS affine, as LoadImage would read it."""
    array = sitk.GetArrayFromImage(ct)  # [Z, Y, X]
    image = torch.from_numpy(array.transpose(2, 1, 0).astype("float32"))[None]  # [1, X, Y, Z]
    return MetaTensor(image, affine=ct_affine(ct))


def ct_affine(ct: sitk.Image) -> torch.Tensor:
    """The CT's voxel → RAS world affine (4 × 4 float64), as MONAI's ITKReader._get_affine builds it."""
    lps = np.eye(4)
    lps[:3, :3] = np.reshape(ct.GetDirection(), (3, 3)) @ np.diag(ct.GetSpacing())
    lps[:3, 3] = ct.GetOrigin()
    return torch.from_numpy(orientation_ras_lps(lps))


def require_foreground(image: torch.Tensor) -> None:
    """Raise NoBodyError when the crop would be empty (CropForeground would return it silently)."""
    if not bool((image > 0).any()):
        raise NoBodyError("The scan has no voxel above 0 HU, so no body was found to segment. Check it is a CT in HU.")


def resample_on_device(image: MetaTensor, device: Device) -> MetaTensor:
    """Resample to SPACING like MONAI's Spacing (same grid and affine), interpolating in float32 on the device."""
    affine = image.affine.numpy()
    shape = tuple(image.shape[1:])
    new_shape, new_affine = output_grid(shape, affine)

    out_to_in = np.linalg.solve(affine, new_affine)  # output voxel → input voxel
    if np.allclose(out_to_in, np.eye(4), atol=AFFINE_TOL) and new_shape == shape:  # already 1.5 mm, as Spacing
        return MetaTensor(image.as_tensor().to(device.device), affine=image.affine)

    # In grid_sample's coordinates, which list the last axis first.
    theta = _to_grid_coords(shape) @ out_to_in @ np.linalg.inv(_to_grid_coords(new_shape))
    reverse = np.eye(4)[[2, 1, 0, 3]]
    theta = reverse @ theta @ reverse
    theta32 = torch.tensor(theta[:3], dtype=torch.float32, device=device.device)[None]  # [1, 3, 4]
    grid = F.affine_grid(theta32, [1, 1, *new_shape], align_corners=False)  # [1, X', Y', Z', 3]
    voxels = image.as_tensor().to(device.device, torch.float32)[None]  # [1, 1, X, Y, Z]
    resampled = F.grid_sample(voxels, grid, mode="bilinear", padding_mode="border", align_corners=False)
    return MetaTensor(resampled[0], affine=torch.from_numpy(new_affine))


def output_grid(shape: tuple[int, ...], affine: np.ndarray) -> tuple[tuple[int, ...], np.ndarray]:
    """The 1.5 mm grid's shape and affine for an image of `shape` and voxel → world `affine`: Spacing.__call__'s own
    computation (an oblique scan's grid covers its rotated corners)."""
    new_affine = zoom_affine(affine, SPACING, diagonal=False)
    new_shape, offset = compute_shape_offset(shape, affine, new_affine, scale_extent=False)
    new_affine[:3, 3] = offset[:3]
    return tuple(int(n) for n in new_shape), new_affine


def _to_grid_coords(shape: tuple[int, ...]) -> np.ndarray:
    """Voxel index → grid_sample coordinate (align_corners=False): (2 i + 1) / n − 1."""
    size = np.asarray(shape, dtype=np.float64)
    matrix = np.eye(4)
    matrix[:3, :3] = np.diag(2 / size)
    matrix[:3, 3] = 1 / size - 1
    return matrix
