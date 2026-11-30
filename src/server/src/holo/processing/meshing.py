"""Label map → one smoothed surface mesh per label, in RAS millimetres."""

import numpy as np
import numpy.typing as npt
import trimesh
from nibabel.affines import apply_affine
from scipy import ndimage
from skimage.measure import marching_cubes

GRID_MM = 1.0  # each label is resampled to this isotropic grid before meshing
SIGMA_MM = 2.0  # then blurred by this much: enough to round off the ramps between 5 mm slices
PAD = 4  # voxels around a label's crop: room for the blur to fall to 0


def meshing(mask: npt.NDArray[np.bool_], affine: npt.NDArray[np.float64]) -> trimesh.Trimesh | None:
    """The surface of `mask` ([X, Y, Z], True inside) in RAS mm, `affine` mapping voxel index → RAS; None if empty."""

    if not mask.any():
        return None

    # padding to close off surfaces that are close to endges (wide enough for the blur below)
    padded = np.pad(mask, pad_width=PAD, constant_values=False).astype(np.float32)

    # CT slices are often 3-5 mm apart against <1 mm in-plane, which leaves a staircase on every
    # surface. Resampling to a 1 mm grid (trilinear) ramps the surface between slices instead,
    # and a 2 mm blur rounds off what's left; the 0.5 level stays on the boundary of anything thicker.
    # Something too thin to survive that is meshed on its own grid, unblurred
    spacing = np.linalg.norm(affine[:3, :3], axis=0)
    fine = ndimage.zoom(padded, spacing / GRID_MM, order=1, grid_mode=True, mode="grid-constant")
    fine = ndimage.gaussian_filter(fine, sigma=SIGMA_MM / GRID_MM)
    if fine.max() > 0.5:
        vertices, faces, _, _ = marching_cubes(fine, level=0.5, allow_degenerate=False)
        # grid_mode zoom: the fine grid's voxel centres sit at (i + 0.5) / zoom - 0.5 in the padded grid
        zoom = np.array(fine.shape) / np.array(padded.shape)
        vertices = (vertices + 0.5) / zoom - 0.5
    else:
        vertices, faces, _, _ = marching_cubes(padded, level=0.5, allow_degenerate=False)
    vertices -= PAD

    # voxel -> RAS millimetres; niivue renders meshes in this same space,
    # so they line up with the source NIfTI without any further transform
    vertices_mm = apply_affine(affine, vertices)

    # smoothed around the origin and moved back: far from it (scans sit hundreds of mm out) trimesh's
    # Taubin filter is unstable and can stretch a small piece tens or hundreds of mm out of place
    centre = vertices_mm.mean(axis=0)
    mesh = trimesh.Trimesh(vertices=vertices_mm - centre, faces=faces, process=True)
    mesh.fix_normals(multibody=True)
    _ = trimesh.smoothing.filter_taubin(mesh, lamb=0.5, nu=0.53, iterations=20)
    mesh.apply_translation(centre)
    return mesh


def mesh_labels(data: npt.NDArray[np.integer], affine: npt.NDArray[np.float64]) -> dict[int, trimesh.Trimesh]:
    """Mesh each label value of `data` ([X, Y, Z], 0 = background) separately, `affine` mapping voxel index → RAS.

    Returns a mesh per non-zero label, keyed by label value, so each structure can
    get its own colour or texture. Labels with no voxels are left out.
    """
    meshes: dict[int, trimesh.Trimesh] = {}
    # find_objects gives each label's bounding box, so each label is meshed on its own small crop
    for index, box in enumerate(ndimage.find_objects(data.astype(np.int32))):
        if box is None:
            continue
        label = index + 1
        crop_affine = affine.copy()
        crop_affine[:3, 3] = apply_affine(affine, [axis.start for axis in box])  # the crop's first voxel
        mesh = meshing(data[box] == label, crop_affine)
        if mesh is not None:
            meshes[label] = mesh
    return meshes
