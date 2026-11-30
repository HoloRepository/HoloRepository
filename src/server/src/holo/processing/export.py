"""Write coloured and textured mesh variants for a segmentation."""

import gzip
import struct
from pathlib import Path

import numpy as np
import numpy.typing as npt
import trimesh

from holo.jobs import store
from holo.models import MeshStyle
from holo.processing.meshing import mesh_labels
from holo.processing.texturing import LABELS, TISSUES, Tissue, VertexColours, colour_flat

MZ3_MAGIC = 0x5A4D  # "MZ"
MZ3_FACES, MZ3_VERTICES, MZ3_RGBA = 1, 2, 4  # header attribute bits


def combine(
    meshes: dict[int, trimesh.Trimesh], colours: dict[int, VertexColours]
) -> tuple[trimesh.Trimesh, VertexColours]:
    """Merge per-label meshes and their vertex colours into one mesh."""
    ids = list(meshes)
    offsets = np.cumsum([0] + [len(meshes[i].vertices) for i in ids[:-1]])
    vertices = np.concatenate([meshes[i].vertices for i in ids])
    faces = np.concatenate([meshes[i].faces + offset for i, offset in zip(ids, offsets, strict=True)])
    return trimesh.Trimesh(vertices=vertices, faces=faces, process=False), np.concatenate([colours[i] for i in ids])


def write_mz3(mesh: trimesh.Trimesh, colours: VertexColours, path: Path) -> None:
    """Write `mesh` with per-vertex RGBA colours as an MZ3 file."""
    faces, vertices = np.asarray(mesh.faces), np.asarray(mesh.vertices)
    header = struct.pack("<HHIII", MZ3_MAGIC, MZ3_FACES | MZ3_VERTICES | MZ3_RGBA, len(faces), len(vertices), 0)
    with gzip.open(path, "wb") as f:
        f.write(header)
        f.write(faces.astype("<i4").tobytes())
        f.write(vertices.astype("<f4").tobytes())
        f.write(np.ascontiguousarray(colours, dtype=np.uint8).tobytes())


def export_mesh_variants(
    labels: npt.NDArray[np.integer], affine: npt.NDArray[np.float64], out_dir: Path
) -> dict[MeshStyle, Path]:
    """Mesh each label once, then write one MZ3 per style.

    `labels` is the label map as [X, Y, Z] and `affine` maps its voxel index → RAS mm. Both files share the same
    geometry so a viewer can switch between them without the camera moving. Only the coloured style is written until
    `bake_triplanar` is in; nothing is written for a segmentation with no labels.
    """
    meshes = mesh_labels(labels, affine)
    if not meshes:
        return {}
    colours = {i: colour_flat(mesh, TISSUES[LABELS.get(i, Tissue.other)].colour) for i, mesh in meshes.items()}
    path = out_dir / store.FILES["mesh-coloured"][0]
    write_mz3(*combine(meshes, colours), path)
    return {MeshStyle.coloured: path}
