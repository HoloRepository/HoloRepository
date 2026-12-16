import numpy as np
import pytest
import trimesh

from holo.processing import meshing as M


def diagonal_vessel(n: int = 24) -> np.ndarray:
    """A 1-voxel-thick vessel running diagonally, its voxels touching only at edges: one piece to the eye."""
    mask = np.zeros((n + 4, n + 4, 8), bool)
    for i in range(n):
        mask[i + 2, i + 2, 3:5] = True
    return mask


def test_bridge_corners_joins_pieces_touching_at_edges_and_leaves_the_rest():
    mask = diagonal_vessel()
    bridged = M.bridge_corners(mask)

    assert bridged[mask].all()
    assert M.ndimage.label(mask)[1] == 24  # face-connected: every voxel its own piece
    assert M.ndimage.label(bridged)[1] == 1
    solid = np.zeros((10, 10, 10), bool)
    solid[2:8, 2:8, 2:8] = True
    assert (M.bridge_corners(solid) == solid).all()  # one piece: nothing to join


def test_thin_vessels_stay_one_piece_where_the_default_meshing_breaks_them():
    mask = diagonal_vessel()
    affine = np.diag([1.5, 1.5, 1.5, 1.0])

    default = M.meshing(mask, affine)
    thin = M.meshing(mask, affine, thin=True)

    # the vessel runs 36 mm along x and y and is 3 mm deep: the thin mesh keeps it whole and about that deep, the
    # default blur leaves a sheet a fraction of a mm thick (the vessel falls just under the 0.5 level)
    assert len(thin.split(only_watertight=False)) == 1
    assert (thin.extents[:2] > 30).all() and thin.extents[2] > 3
    assert default.extents[2] < 1


def test_mesh_labels_meshes_only_the_thin_labels_as_thin(monkeypatch):
    seen = {}
    monkeypatch.setattr(M, "meshing", lambda mask, affine, thin=False: seen.setdefault(int(mask.sum()), thin))
    data = np.zeros((10, 10, 10), np.uint16)
    data[1:3, 1:3, 1:3] = 1  # 8 voxels
    data[5:8, 5:8, 5:8] = 2  # 27 voxels

    M.mesh_labels(data, np.eye(4), thin={2})

    assert seen == {8: False, 27: True}


def test_thick_slices_smooth_the_kept_voxels_but_keep_the_vessel():
    """5 mm slices: a vessel crossing them obliquely, 2 voxels wide in-plane, shifting 2 voxels per slice. The kept
    voxels are smoothed across slices (no outline step per slice) and the vessel stays one piece."""
    mask = np.zeros((40, 12, 14), bool)
    for z in range(2, 12):
        mask[2 * z : 2 * z + 2, 5:7, z] = True
    affine = np.diag([0.8, 0.8, 5.0, 1.0])

    mesh = M.meshing(mask, affine, thin=True)

    assert len(mesh.split(only_watertight=False)) == 1
    assert mesh.extents[2] > 40  # spans the 10 slices


def blob() -> np.ndarray:
    """An uneven solid, so the surface has both broad curves and voxel steps."""
    noise = M.ndimage.gaussian_filter(np.random.default_rng(0).random((30, 28, 20)), 3)
    mask = np.zeros(noise.shape, bool)
    mask[3:-3, 3:-3, 3:-3] = (noise > np.median(noise))[3:-3, 3:-3, 3:-3]
    return mask


def test_resample_gives_scipys_trilinear_zoom():
    volume = np.random.default_rng(0).random((17, 12, 9), np.float32)  # not 0 at the edges: they must match too
    zoom = np.array([0.57, 0.83, 5.0])

    expected = M.ndimage.zoom(volume, zoom, order=1, grid_mode=True, mode="grid-constant")

    np.testing.assert_allclose(M.resample(volume, zoom), expected, atol=1e-5)


def test_smooth_gives_the_taubin_passes_it_stands_in_for():
    vertices, faces, _, _ = M.marching_cubes(blob().astype(np.float32), level=0.5, allow_degenerate=False)
    mesh = trimesh.Trimesh(vertices - vertices.mean(axis=0), faces)
    assert mesh.is_watertight

    smoothed = M.smooth(mesh)
    moved = np.linalg.norm(smoothed - mesh.vertices, axis=1).max()
    trimesh.smoothing.filter_taubin(mesh, lamb=0.5, nu=0.51, iterations=200)

    assert moved > 0.1
    np.testing.assert_allclose(smoothed, mesh.vertices, atol=1e-3)


@pytest.mark.parametrize("x_mm", [1.5, -1.5])  # -1.5 mirrors the voxel grid, as many scans' affines do
def test_faces_point_away_from_the_tissue_also_around_a_cavity(x_mm):
    mask = np.zeros((24, 24, 24), bool)
    mask[2:22, 2:22, 2:22] = True
    mask[8:16, 8:16, 8:16] = False

    outer, cavity = sorted(M.meshing(mask, np.diag([x_mm, 1.5, 1.5, 1.0])).split(), key=lambda part: -part.extents[0])

    assert outer.volume > 0
    assert cavity.volume < 0  # faces into the cavity
