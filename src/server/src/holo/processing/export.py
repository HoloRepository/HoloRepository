"""Write coloured and textured mesh variants for a segmentation."""

import gzip
import struct
from pathlib import Path

import numpy as np
import trimesh

from holo.jobs import store
from holo.models import MeshStyle
from holo.processing.occlusion import Occlusion
from holo.processing.texturing import LABELS, TISSUES, Tissue, VertexColours, colour_flat, textured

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
    meshes: dict[int, trimesh.Trimesh], out_dir: Path, occlusion: Occlusion | None = None
) -> dict[MeshStyle, Path]:
    """Write one MZ3 per style of `meshes` (one per label id, in RAS mm, from `mesh_labels`).

    `occlusion` (from the label map) shades the textured style where tissue encloses the surface. Both files share the
    same geometry so a viewer can switch between them without the camera moving; nothing is
    written for a segmentation with no labels.
    """
    if not meshes:
        return {}
    looks = {i: TISSUES[LABELS.get(i, Tissue.other)] for i in meshes}
    styles = {
        MeshStyle.coloured: {i: colour_flat(mesh, looks[i].colour) for i, mesh in meshes.items()},
        MeshStyle.textured: {
            i: textured(
                mesh, LABELS.get(i, Tissue.other), occlusion(mesh.vertices, mesh.vertex_normals) if occlusion else None
            )
            for i, mesh in meshes.items()
        },
    }
    written = {}
    for style, colours in styles.items():
        path = out_dir / store.FILES[f"mesh-{style}"][0]
        write_mz3(*combine(meshes, colours), path)
        written[style] = path
    return written
