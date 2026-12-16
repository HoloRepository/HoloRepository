"""Label map → one smoothed surface mesh per label, in RAS millimetres."""

import math
from collections.abc import Collection
from concurrent.futures import ThreadPoolExecutor

import numpy as np
import numpy.typing as npt
import trimesh
from nibabel.affines import apply_affine
from scipy import ndimage, sparse
from skimage.measure import marching_cubes

GRID_MM = 1.0  # each label is resampled to this isotropic grid before meshing
MIN_SIGMA_MM = 1.5  # then blurred by this much, or 0.4 of the coarsest spacing: 2 mm rounds off 5 mm slices' ramps
# Vessels (thin labels) are blurred less, and never inside their own voxels: 1.5 mm drops anything under ~3.5 mm across
# below the 0.5 level, which cut the lung vessels into 100-330 pieces and lost half their volume (TotalSegmentator scans,
# cream). Meshed as thin, s0470's lung arteries keep the label map's 11 pieces and 82% of its volume (was 330 and 29%).
THIN_SIGMA_MM = 0.75
KEPT = 0.55  # thin labels: the fine grid's inside voxels stay at least this, above the 0.5 level
# Slices further apart than this: thin labels' kept voxels are smoothed first (THIN_SIGMA_MM in-plane, 0.4 of each
# spacing across), else each slice's outline shows as a step. A 5 mm MSD liver: hepatic vessels without steps, in 29
# pieces and 39 mL against 16 and 44 mL kept exactly (the label map: 51 mL).
THICK_SLICE_MM = 3.0
PAD = 4  # voxels around a label's crop: room for the blur to fall to 0
TAUBIN_LAMB, TAUBIN_NU = 0.5, 0.51  # the smoothing passes' shrink and grow steps
TAUBIN_PASSES = 200
TAUBIN_DEGREE = 30  # of the polynomial standing in for those passes: within 4e-7 of them at every frequency
WORKERS = 8  # labels meshed at once: scipy, scikit-image and numpy release the GIL for most of the work


def meshing(mask: npt.NDArray[np.bool_], affine: npt.NDArray[np.float64], thin: bool = False) -> trimesh.Trimesh | None:
    """The surface of `mask` ([X, Y, Z], True inside) in RAS mm, `affine` mapping voxel index → RAS; None if empty.

    `thin` (vessels): pieces touching only at corners or edges are bridged first, the blur is THIN_SIGMA_MM (or what
    thick slices need), and it only rounds the outside: every voxel inside stays inside, so narrow branches stay joined
    and keep their width."""

    if not mask.any():
        return None
    if thin:
        mask = bridge_corners(mask)

    # padding to close off surfaces that are close to endges (wide enough for the blur below)
    padded = np.pad(mask, pad_width=PAD, constant_values=False).astype(np.float32)

    # CT slices are often 3-5 mm apart against <1 mm in-plane, which leaves a staircase on every
    # surface. Resampling to a 1 mm grid (trilinear) ramps the surface between slices instead,
    # and a blur rounds off what's left; the 0.5 level stays on the boundary of anything thicker. The blur also thins
    # vessels and ribs, so it is only as strong as the grid needs: 1.5 mm on the model's 1.5 mm grid, 2 mm for 5 mm slices.
    # Something too thin to survive that is meshed on its own grid, unblurred
    spacing = np.linalg.norm(affine[:3, :3], axis=0)
    fine = resample(padded, spacing / GRID_MM)
    sigma = max(THIN_SIGMA_MM if thin else MIN_SIGMA_MM, 0.4 * spacing.max())
    blurred = ndimage.gaussian_filter(fine, sigma=sigma / GRID_MM)
    if thin:  # every voxel inside stays inside: exactly, or smoothed first on thick slices
        if spacing.max() > THICK_SLICE_MM:
            smoothed = ndimage.gaussian_filter(fine, sigma=np.maximum(THIN_SIGMA_MM, 0.4 * spacing) / GRID_MM)
            kept = np.minimum(smoothed, KEPT)
        else:
            kept = np.where(fine >= 0.5, KEPT, 0).astype(np.float32)
        blurred = np.maximum(blurred, kept)
    fine = blurred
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

    # smoothed around the origin and moved back: scans sit hundreds of mm out, where 32-bit floats are coarser
    centre = vertices_mm.mean(axis=0)
    mesh = trimesh.Trimesh(vertices=vertices_mm - centre, faces=faces, process=True)
    # marching cubes winds every face the same way, so a mirroring affine turns all of them inside out or none. (The
    # wall of a cavity faces into the cavity: away from the tissue, like the rest of the surface.)
    if mesh.volume < 0:
        mesh.invert()
    mesh.vertices = smooth(mesh) + centre
    return mesh


def resample(volume: npt.NDArray[np.float32], zoom: npt.NDArray[np.float64]) -> npt.NDArray[np.float32]:
    """`ndimage.zoom(volume, zoom, order=1, grid_mode=True, mode="grid-constant")`, one axis at a time: the same values
    several times faster, as trilinear interpolation splits into a linear one per axis."""
    for axis in np.argsort(zoom):  # shrinking axes first, so the later ones have less to do
        size = volume.shape[axis]
        new_size = round(size * zoom[axis])
        position = (np.arange(new_size) + 0.5) * size / new_size - 0.5
        below = np.floor(position).astype(np.intp)
        fraction = position - below
        shape = [1, 1, 1]
        shape[axis] = new_size
        resampled = np.zeros((), np.float32)
        for index, weight in ((below, 1 - fraction), (below + 1, fraction)):
            weight = np.where((index >= 0) & (index < size), weight, 0).astype(np.float32)  # 0 outside the volume
            resampled = resampled + volume.take(index.clip(0, size - 1), axis) * weight.reshape(shape)
        volume = resampled
    return volume


def smooth(mesh: trimesh.Trimesh) -> npt.NDArray[np.float64]:
    """`mesh`'s vertices after TAUBIN_PASSES of Taubin smoothing, which keeps volume, unlike the blur.

    Its nu close to lamb lowers the pass band, so it also flattens the ~5 mm ridges thick slices leave (more volume blur
    would do that too, but thins ribs and cartilage). Every pass multiplies by the same neighbour-average matrix, so all
    of them together are one polynomial of it, evaluated here as a Chebyshev series: 30 multiplications, not 200."""
    vertices = np.asarray(mesh.vertices, np.float32)
    edges = np.asarray(mesh.edges_unique)
    rows, columns = np.concatenate([edges, edges[:, ::-1]]).T
    shape = (len(vertices), len(vertices))
    average = sparse.coo_matrix((np.ones(len(rows), np.float32), (rows, columns)), shape=shape).tocsr()
    neighbours = np.diff(average.indptr)
    average.data /= np.repeat(neighbours, neighbours).astype(np.float32)

    previous, current = vertices, average @ vertices
    smoothed = TAUBIN_SERIES[0] * previous + TAUBIN_SERIES[1] * current
    for coefficient in TAUBIN_SERIES[2:]:
        previous, current = current, 2 * (average @ current) - previous
        smoothed += coefficient * current
    return smoothed.astype(np.float64)


def _taubin(average: npt.NDArray[np.float64]) -> npt.NDArray[np.float64]:
    """What the passes scale a surface wave by, `average` (-1 to 1) being what one neighbour average scales it by."""
    return ((1 - TAUBIN_LAMB * (1 - average)) * (1 + TAUBIN_NU * (1 - average))) ** (TAUBIN_PASSES // 2)


TAUBIN_SERIES = np.polynomial.chebyshev.chebinterpolate(_taubin, TAUBIN_DEGREE).astype(np.float32)


def bridge_corners(mask: npt.NDArray[np.bool_]) -> npt.NDArray[np.bool_]:
    """`mask` plus the background voxels next to two of its face-connected pieces: where a thin vessel's voxels meet
    only at a corner or an edge (or one voxel apart), the surface at the 0.5 level would split there."""
    pieces, count = ndimage.label(mask)  # face connectivity, as marching cubes joins voxels
    highest = ndimage.maximum_filter(pieces, size=3)
    lowest = ndimage.minimum_filter(np.where(mask, pieces, count + 1), size=3)
    return mask | (~mask & (highest > 0) & (lowest <= count) & (highest != lowest))


def mesh_labels(
    data: npt.NDArray[np.integer],
    affine: npt.NDArray[np.float64],
    only: Collection[int] | None = None,
    thin: Collection[int] = (),
) -> dict[int, trimesh.Trimesh]:
    """Mesh each label value of `data` ([X, Y, Z], 0 = background) separately, `affine` mapping voxel index → RAS.
    Labels in `thin` (vessels) are meshed as `meshing(thin=True)`.

    Returns a mesh per non-zero label (or per label in `only`), keyed by label value, so each structure can
    get its own colour or texture. Labels with no voxels are left out.
    """
    # find_objects gives each label's bounding box, so each label is meshed on its own small crop (on the map as it is: a
    # 32-bit copy took 728 MB more on a 0.5 mm scan, for the same boxes)
    boxes = {
        index + 1: box
        for index, box in enumerate(ndimage.find_objects(data))
        if box is not None and (only is None or index + 1 in only)
    }

    def crop(label: int) -> trimesh.Trimesh | None:
        box = boxes[label]
        crop_affine = affine.copy()
        crop_affine[:3, 3] = apply_affine(affine, [axis.start for axis in box])  # the crop's first voxel
        return meshing(data[box] == label, crop_affine, thin=label in thin)

    # largest crops first, so a big organ doesn't start last and leave the other threads idle
    by_size = sorted(boxes, key=lambda label: -math.prod(axis.stop - axis.start for axis in boxes[label]))
    with ThreadPoolExecutor(WORKERS) as pool:
        futures = {label: pool.submit(crop, label) for label in by_size}
    meshes = {label: futures[label].result() for label in boxes}  # back in label order
    return {label: mesh for label, mesh in meshes.items() if mesh is not None}
