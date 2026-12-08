"""Ambient occlusion from the label map: how enclosed each surface point is by tissue, any organ's.

A point in a gap between organs, deep in a fold or on the inside of a curve gets less ambient light than one on an
exposed bulge. Rather than cast rays, it samples a blurred tissue-occupancy volume just outside the surface (volumetric
AO): at two scales, so both narrow creases and broad hollows between organs darken.
"""

import numpy as np
import numpy.typing as npt
from nibabel.affines import apply_affine
from scipy import ndimage

GRID_MM = 2.0  # occupancy is resampled to this before blurring: fine enough for creases, cheap for a whole body
SCALES = ((3.0, 4.0, 0.55), (10.0, 12.0, 0.45))  # (blur sigma mm, sample offset along the normal mm, weight)
FLAT = 0.3  # blurred occupancy just outside a flat open surface: no occlusion below this
STRENGTH = 1.0  # occupancy above FLAT → darkening (1 = up to fully dark in a closed pocket)


class Occlusion:
    """Built once per label map (`labels` [X, Y, Z], 0 = background; `affine` voxel index → RAS mm)."""

    def __init__(self, labels: npt.NDArray[np.integer], affine: npt.NDArray[np.float64]) -> None:
        spacing = np.linalg.norm(affine[:3, :3], axis=0)
        zoom = spacing / GRID_MM
        # interpolated straight from the 1-byte mask into float32: a float32 copy of a 0.5 mm map first took 910 MB at
        # its peak, this 196 MB, for the same values
        occupied = ndimage.zoom((labels > 0).view(np.uint8), zoom, output=np.float32, order=1, grid_mode=True,
                                mode="grid-constant")  # fmt: skip
        self.fields = [ndimage.gaussian_filter(occupied, sigma / GRID_MM, mode="constant") for sigma, _, _ in SCALES]
        # RAS mm → index in the zoomed grid (grid_mode: its voxel centres sit at (i + 0.5) / zoom - 0.5 in the original)
        self.to_grid = np.linalg.inv(affine)
        self.zoom = zoom

    def __call__(self, vertices: npt.NDArray[np.float64], normals: npt.NDArray[np.float64]) -> npt.NDArray[np.float64]:
        """Per vertex (RAS mm, outward unit normals), the ambient light that reaches it: 1 open, towards 0 enclosed."""
        enclosed = np.zeros(len(vertices))
        for field, (_, offset, weight) in zip(self.fields, SCALES, strict=True):
            index = (apply_affine(self.to_grid, vertices + offset * normals) + 0.5) * self.zoom - 0.5
            sampled = ndimage.map_coordinates(field, index.T, order=1, mode="constant")
            enclosed += weight * np.clip((sampled - FLAT) / (1.0 - FLAT), 0.0, 1.0)
        return np.clip(1.0 - STRENGTH * enclosed, 0.0, 1.0)
