import nibabel as nib
import numpy as np
import trimesh
from nibabel.affines import apply_affine
from nibabel.spatialimages import SpatialImage
from scipy import ndimage
from skimage.measure import marching_cubes

SMOOTH_SIGMA = 1.0  # voxels: removes the staircase without eating small structures
THICK_SIGMA = 1.5  # voxels, along a thick-slice axis (over 1.5x the finest spacing), whose steps show the most
PAD = 4  # voxels around a label's crop: room for the blur to fall to 0


def meshing(image: SpatialImage) -> trimesh.Trimesh | None:
    # image is a 3d grid of numbers, one per voxel
    # 0 being background, this mask filters bg out
    mask = np.asarray(image.dataobj) > 0

    if not mask.any():
        return None

    # padding to close off surfaces that are close to endges (wide enough for the blur below)
    padded = np.pad(mask, pad_width=PAD, constant_values=False).astype(np.float32)

    # blurring the mask by about a voxel removes the staircase that thick CT slices leave on
    # the surface; the 0.5 level stays on the original boundary for anything thicker than that.
    # Something only a voxel or two thick can fade below 0.5: then it's meshed unblurred
    spacing = np.linalg.norm(image.affine[:3, :3], axis=0)
    sigma = [THICK_SIGMA if mm > 1.5 * spacing.min() else SMOOTH_SIGMA for mm in spacing]
    smoothed = ndimage.gaussian_filter(padded, sigma=sigma)
    field = smoothed if smoothed.max() > 0.5 else padded

    # adding triangles based on the cube
    vertices, faces, _, _ = marching_cubes(field, level=0.5, allow_degenerate=False)
    vertices -= PAD

    # voxel -> RAS millimetres; niivue renders meshes in this same space,
    # so they line up with the source NIfTI without any further transform
    vertices_mm = apply_affine(image.affine, vertices)

    mesh = trimesh.Trimesh(vertices=vertices_mm, faces=faces, process=True)
    mesh.fix_normals(multibody=True)
    _ = trimesh.smoothing.filter_taubin(mesh, lamb=0.5, nu=0.53, iterations=20)
    return mesh


def mesh_labels(image: SpatialImage) -> dict[int, trimesh.Trimesh]:
    """Mesh each label value in a segmentation separately.

    Returns a mesh per non-zero label, keyed by label value, so each structure can
    get its own colour or texture. Labels with no voxels are left out.
    """
    data = np.asarray(image.dataobj)
    meshes: dict[int, trimesh.Trimesh] = {}
    # find_objects gives each label's bounding box, so each label is meshed on its own small crop
    for index, box in enumerate(ndimage.find_objects(data.astype(np.int32))):
        if box is None:
            continue
        label = index + 1
        affine = image.affine.copy()
        affine[:3, 3] = apply_affine(image.affine, [axis.start for axis in box])  # the crop's first voxel
        mesh = meshing(nib.Nifti1Image((data[box] == label).astype(np.uint8), affine))
        if mesh is not None:
            meshes[label] = mesh
    return meshes
