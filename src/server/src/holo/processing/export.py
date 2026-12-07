"""Write coloured and textured mesh variants for a segmentation."""

import gzip
import json
import struct
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
import trimesh

from holo.jobs import store
from holo.models import MeshStyle
from holo.processing.occlusion import Occlusion
from holo.processing.texturing import LABELS, TISSUES, Tissue, VertexColours, colour_flat, textured

MZ3_MAGIC = 0x5A4D  # "MZ"
MZ3_FACES, MZ3_VERTICES, MZ3_RGBA = 1, 2, 4  # header attribute bits
GZIP_LEVEL = 1  # ~15x faster than the default 9 on these files, and no bigger: float vertices barely compress
WORKERS = 8  # labels shaded and files written at once (numpy, scipy and zlib release the GIL)


def combine(meshes: dict[int, trimesh.Trimesh]) -> tuple[trimesh.Trimesh, list[dict[str, int]]]:
    """Merge per-label geometry and record the vertex and face ranges in mesh order."""
    vertices, faces, parts = [], [], []
    first_vertex = first_face = 0
    for label, mesh in meshes.items():
        vertex_count, face_count = len(mesh.vertices), len(mesh.faces)
        parts.append(
            {
                "label": int(label),
                "first_vertex": first_vertex,
                "vertex_count": vertex_count,
                "first_face": first_face,
                "face_count": face_count,
            }
        )
        vertices.append(mesh.vertices)
        faces.append(mesh.faces + first_vertex)
        first_vertex += vertex_count
        first_face += face_count
    return trimesh.Trimesh(vertices=np.concatenate(vertices), faces=np.concatenate(faces), process=False), parts


def mz3_geometry(mesh: trimesh.Trimesh) -> bytes:
    """The MZ3 header, faces and vertices of `mesh`: the part every style of it shares."""
    faces, vertices = np.asarray(mesh.faces), np.asarray(mesh.vertices)
    header = struct.pack("<HHIII", MZ3_MAGIC, MZ3_FACES | MZ3_VERTICES | MZ3_RGBA, len(faces), len(vertices), 0)
    return header + faces.astype("<i4").tobytes() + vertices.astype("<f4").tobytes()


def write_mz3(geometry: bytes, colours: VertexColours, path: Path) -> None:
    """Write `geometry` (from mz3_geometry) with per-vertex RGBA colours as an MZ3 file."""
    with gzip.open(path, "wb", compresslevel=GZIP_LEVEL) as f:
        f.write(geometry)
        f.write(np.ascontiguousarray(colours, dtype=np.uint8).tobytes())


def export_mesh_variants(
    meshes: dict[int, trimesh.Trimesh], out_dir: Path, occlusion: Occlusion | None = None
) -> dict[MeshStyle, Path]:
    """Write one MZ3 per style and a shared table of per-label ranges.

    `occlusion` (from the label map) shades the textured style where tissue encloses the surface. Both files share the
    same geometry so a viewer can switch between them without the camera moving; nothing is
    written for a segmentation with no labels.
    """
    if not meshes:
        return {}
    geometry, parts = combine(meshes)
    packed = mz3_geometry(geometry)
    paths = {style: out_dir / store.FILES[f"mesh-{style}"][0] for style in MeshStyle}
    order = [part["label"] for part in parts]

    def shade(label: int) -> VertexColours:
        mesh, tissue = meshes[label], LABELS.get(label, Tissue.other)
        return textured(mesh, tissue, occlusion(mesh.vertices, mesh.vertex_normals) if occlusion else None)

    with ThreadPoolExecutor(WORKERS) as pool:
        # the coloured file is written first, while the other threads shade the textured style
        coloured = np.concatenate([colour_flat(meshes[i], TISSUES[LABELS.get(i, Tissue.other)].colour) for i in order])
        writes = [pool.submit(write_mz3, packed, coloured, paths[MeshStyle.coloured])]
        shaded = {i: pool.submit(shade, i) for i in order}
        rgba = np.concatenate([shaded[i].result() for i in order])
        writes.append(pool.submit(write_mz3, packed, rgba, paths[MeshStyle.textured]))
        for write in writes:
            write.result()
    (out_dir / store.MESH_PARTS).write_text(json.dumps(parts, indent=2), encoding="utf-8")
    return paths
