"""Recover organ ranges from a saved mesh and label map."""

import gzip
import struct
from itertools import pairwise
from pathlib import Path

import nibabel as nib
import numpy as np
from nibabel.affines import apply_affine

from holo.processing.export import MZ3_FACES, MZ3_MAGIC, MZ3_RGBA, MZ3_VERTICES


def recover_mesh_parts(mesh_path: Path, labels_path: Path, expected: list[int]) -> list[dict[str, int]]:
    """Read the organ ranges of a legacy coloured MZ3. Its textured counterpart uses the same geometry."""
    with gzip.open(mesh_path, "rb") as mesh:
        header = mesh.read(16)
        if len(header) != 16:
            return []
        magic, flags, face_count, vertex_count, skip = struct.unpack("<HHIII", header)
        if magic != MZ3_MAGIC or flags != (MZ3_FACES | MZ3_VERTICES | MZ3_RGBA) or skip or not face_count:
            return []
        face_bytes, vertex_bytes = face_count * 12, vertex_count * 12
        size = face_bytes + vertex_bytes + vertex_count * 4
        data = mesh.read(size + 1)
    if len(data) != size:
        return []
    faces = np.frombuffer(data, dtype="<u4", count=face_count * 3).reshape(-1, 3)
    vertices = np.frombuffer(data, dtype="<f4", count=vertex_count * 3, offset=face_bytes).reshape(-1, 3)
    colours = np.frombuffer(data, dtype="<u4", offset=face_bytes + vertex_bytes)

    # The exporter appended each organ's faces and vertices in ascending label order. At every
    # possible boundary the prefix and suffix reference consecutive, disjoint vertex ranges.
    left = np.maximum.accumulate(faces.max(axis=1))
    right = np.minimum.accumulate(faces.min(axis=1)[::-1])[::-1]
    if right[0] != 0 or int(left[-1]) + 1 != vertex_count:
        return []
    cuts = np.flatnonzero(left[:-1] + 1 == right[1:]) + 1
    face_bounds = np.r_[0, cuts, face_count].tolist()
    vertex_bounds = np.r_[0, right[cuts], vertex_count].tolist()
    if len(face_bounds) - 1 < len(expected):
        return []

    image = nib.load(labels_path)
    labels = np.asarray(image.dataobj)
    if labels.ndim != 3:
        return []
    ras_to_voxel = np.linalg.inv(image.affine)
    shape = np.array(labels.shape)
    parts: list[dict[str, int]] = []
    last_colour = None
    for i, (start, end) in enumerate(pairwise(vertex_bounds)):
        # An organ can contain several of these blocks. Sample the saved label map to name them.
        colour = colours[start]
        if np.any(colours[start:end] != colour):
            return []
        step = max(1, (end - start) // 4096)
        coords = np.rint(apply_affine(ras_to_voxel, vertices[start:end:step]))
        inside = ((coords >= 0) & (coords < shape)).all(axis=1)
        samples = labels[tuple(coords[inside].astype(np.intp).T)]
        ids, counts = np.unique(samples[samples > 0], return_counts=True)
        if not counts.size or np.count_nonzero(counts == counts.max()) != 1:
            return []
        label = int(ids[counts.argmax()])
        num_faces = face_bounds[i + 1] - face_bounds[i]
        if parts and parts[-1]["label"] == label:
            if colour != last_colour:
                return []
            parts[-1]["vertex_count"] += end - start
            parts[-1]["face_count"] += num_faces
        else:
            parts.append(
                {
                    "label": label,
                    "first_vertex": start,
                    "vertex_count": end - start,
                    "first_face": face_bounds[i],
                    "face_count": num_faces,
                }
            )
        last_colour = colour
    return parts if [part["label"] for part in parts] == expected else []
