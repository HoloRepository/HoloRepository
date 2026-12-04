import gzip
import json
import struct
from pathlib import Path

import numpy as np
from nibabel.affines import apply_affine

from holo.models import MeshStyle
from holo.processing.export import export_mesh_variants
from holo.processing.meshing import mesh_labels
from holo.processing.texturing import TISSUE_INDEX, TISSUES, Tissue
from holo.segmentation import labels

LIVER, BLADDER = labels.id_of("liver"), labels.id_of("bladder")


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


def test_mz3_styles_colour_each_label_by_its_tissue_on_the_same_geometry_in_world_mm(tmp_path):
    array = np.zeros((30, 30, 30), np.uint16)
    array[2:8, 2:8, 2:8] = LIVER
    array[15:25, 15:25, 15:25] = BLADDER
    affine = np.diag([2.0, 1.0, 0.5, 1.0])
    affine[:3, 3] = [-30, 10, 0]

    meshes = mesh_labels(array, affine)
    meshes = {BLADDER: meshes[BLADDER], LIVER: meshes[LIVER]}
    written = export_mesh_variants(meshes, tmp_path)

    assert list(written) == [MeshStyle.coloured, MeshStyle.textured]
    faces, vertices, rgba = read_mz3(written[MeshStyle.coloured])
    assert faces.max() == len(vertices) - 1
    liver_colour, bladder_colour = TISSUES[Tissue.liver].colour, TISSUES[Tissue.bladder].colour
    assert {tuple(c[:3]) for c in rgba} == {liver_colour, bladder_colour}
    # the bladder block spans voxels 15..24 (± the half-voxel surface) along x: (14.5 .. 24.5) * 2 mm - 30
    is_bladder = (rgba[:, :3] == bladder_colour).all(axis=1)
    assert np.allclose([vertices[is_bladder, 0].min(), vertices[is_bladder, 0].max()], [-1, 19], atol=1)

    parts = json.loads((tmp_path / "mesh-parts.json").read_text(encoding="utf-8"))
    first_vertex = first_face = 0
    for part, (label, mesh) in zip(parts, meshes.items(), strict=True):
        assert part == {
            "label": label,
            "first_vertex": first_vertex,
            "vertex_count": len(mesh.vertices),
            "first_face": first_face,
            "face_count": len(mesh.faces),
        }
        next_vertex = first_vertex + len(mesh.vertices)
        next_face = first_face + len(mesh.faces)
        np.testing.assert_allclose(vertices[first_vertex:next_vertex], mesh.vertices)
        np.testing.assert_array_equal(faces[first_face:next_face], mesh.faces + first_vertex)
        first_vertex, first_face = next_vertex, next_face
    assert (first_vertex, first_face) == (len(vertices), len(faces))

    # Textured: the same mesh (a viewer switches styles without the camera moving), each vertex carrying its tissue's
    # texture layer in green and its light in red (full, or darker in creases).
    t_faces, t_vertices, t_rgba = read_mz3(written[MeshStyle.textured])
    assert np.array_equal(t_faces, faces) and np.array_equal(t_vertices, vertices)
    assert set(t_rgba[~is_bladder, 1]) == {TISSUE_INDEX[Tissue.liver]}
    assert set(t_rgba[is_bladder, 1]) == {TISSUE_INDEX[Tissue.bladder]}
    assert t_rgba[:, 0].max() == 255 and t_rgba[:, 0].min() >= 0.65 * 255


def test_every_tissue_texture_the_shader_indexes_is_served():
    """The shader indexes a colour, normal and surface texture per Tissue; a missing file leaves the viewer's textures
    unloaded."""
    from fastapi.testclient import TestClient

    from holo.main import app

    client = TestClient(app)
    for tissue in Tissue:
        for name in (f"{tissue}.jpg", f"{tissue}_normal.jpg", f"{tissue}_surface.jpg"):
            r = client.get(f"/viewer/textures/{name}")
            assert r.status_code == 200 and r.content.startswith(b"\xff\xd8"), name
    assert client.get("/viewer/textures/missing.jpg").status_code == 404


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
