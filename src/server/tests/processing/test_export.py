import gzip
import struct
from pathlib import Path

import numpy as np
from nibabel.affines import apply_affine

from holo.models import MeshStyle
from holo.processing.export import export_mesh_variants
from holo.processing.meshing import mesh_labels
from holo.processing.texturing import TISSUES, Tissue
from holo.segmentation import labels

LIVER, HEART = labels.id_of("liver"), labels.id_of("heart")


def read_mz3(path):
    raw = gzip.decompress(Path(path).read_bytes())
    magic, attr, n_faces, n_vertices, skip = struct.unpack("<HHIII", raw[:16])
    at = 16 + skip
    faces = np.frombuffer(raw, "<i4", n_faces * 3, at).reshape(-1, 3)
    at += faces.nbytes
    vertices = np.frombuffer(raw, "<f4", n_vertices * 3, at).reshape(-1, 3)
    at += vertices.nbytes
    rgba = np.frombuffer(raw, np.uint8, n_vertices * 4, at).reshape(-1, 4)
    assert (magic, attr, at + rgba.nbytes) == (0x5A4D, 7, len(raw))
    return faces, vertices, rgba


def test_coloured_mz3_has_each_label_in_its_tissue_colour_in_world_mm(tmp_path):
    array = np.zeros((30, 30, 30), np.uint16)
    array[2:8, 2:8, 2:8] = LIVER
    array[15:25, 15:25, 15:25] = HEART
    affine = np.diag([2.0, 1.0, 0.5, 1.0])
    affine[:3, 3] = [-30, 10, 0]

    written = export_mesh_variants(mesh_labels(array, affine), tmp_path)

    assert list(written) == [MeshStyle.coloured]
    faces, vertices, rgba = read_mz3(written[MeshStyle.coloured])
    assert faces.max() == len(vertices) - 1
    colours = {tuple(c[:3]) for c in rgba}
    assert colours == {TISSUES[Tissue.liver].colour, TISSUES[Tissue.other].colour}
    # the heart block spans voxels 15..24 (± the half-voxel surface) along x: (14.5 .. 24.5) * 2 mm - 30
    heart = vertices[(rgba[:, :3] == TISSUES[Tissue.other].colour).all(1)]
    assert np.allclose([heart[:, 0].min(), heart[:, 0].max()], [-1, 19], atol=1)


def test_no_labels_writes_nothing(tmp_path):
    assert export_mesh_variants(mesh_labels(np.zeros((5, 5, 5), np.uint16), np.eye(4)), tmp_path) == {}
    assert not list(tmp_path.iterdir())


def test_scattered_label_on_thick_slices_stays_within_its_voxels():
    """A label in many specks, too scattered to survive the blur, on 5 mm slices far from the origin (a stray
    "pulmonary vein" from amos_0004, z = 1187 mm): smoothing it on the original grid once stretched it 340 mm."""
    from holo.processing.meshing import meshing

    data = np.load(Path(__file__).parent / "data" / "scattered_label.npz")
    shape = tuple(data["shape"])
    mask = np.unpackbits(data["mask"])[: np.prod(shape)].reshape(shape).astype(bool)

    mesh = meshing(mask, data["affine"])
    assert mesh is not None

    ijk = np.argwhere(mask)
    corners = apply_affine(data["affine"], [ijk.min(0) - 0.5, ijk.max(0) + 0.5])
    low, high = corners.min(0), corners.max(0)
    assert (mesh.vertices.min(0) > low - 2).all() and (mesh.vertices.max(0) < high + 2).all()
