"""Write src/holo/segmentation/heights.json: each structure's height range in vertebra levels (not shipped).

Run from src/server: uv run python tools/learn_heights.py <folder> [--workers N]

<folder> holds CTs with whole-body reference labels declared in its library.json (the TotalSegmentator test split:
"ground_truth": file, organs → reference labels and name patterns). Per scan: CT and references on a 1.5 mm grid,
levels from the reference vertebrae, and per structure the 1st-99th percentile of the levels of its voxels inside
the trunk (the body part holding the spine, eroded 3 mm so arms resting on it come apart: references label some hand
bones as skull). A structure's range spans its scans, less the few cut off from the rest (`_edge`); structures in
fewer than MIN_SCANS scans are left out. The bones that move with the arms (raised, they reach the skull) are bounded
below only (OPEN_ABOVE); the femurs' lower end is left open (OPEN_BELOW).
"""

import argparse
import json
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
from typing import cast

import numpy as np
import SimpleITK as sitk
from scipy import ndimage

from holo.segmentation import labels
from holo.segmentation.engines.nv_segment_ct.model import EVERYTHING
from holo.segmentation.postprocess import CONNECTIVITY, HEIGHTS_FILE, SPINE, height_axes, spine_scale, to_level

SPACING = 1.5  # mm: NV-Segment-CT's grid
BODY_HU = -300
ERODE = 2  # voxels
MIN_VOXELS = 20  # per structure and scan, inside the trunk
MIN_SCANS = 3
OUTLIER_SHARE = 0.1  # of a structure's scans, at most
OUTLIER_GAP = 3.0  # levels
OPEN_ABOVE = {labels.id_of(n) for n in ("left humerus", "right humerus", "left scapula", "right scapula")}  # arms
OPEN_BELOW = {labels.id_of(n) for n in ("left femur", "right femur")}  # the references rarely reach the knee


def matches(name: str, patterns: list[str]) -> bool:
    """library.json's name patterns: "+" joins words that must all appear, "!word" must not, "=words" is exact."""
    name = name.lower()

    def words(text: str) -> frozenset[str]:
        return frozenset(w for w in text.replace("_", " ").split() if w not in {"urinary", "and", "or"})

    for pattern in (p.lower() for p in patterns):
        if pattern.startswith("="):
            if words(name) == words(pattern[1:]):
                return True
        elif all((w[1:] not in name) if w.startswith("!") else (w in name) for w in pattern.split("+")):
            return True
    return False


def references(ct_path: Path, spec: dict, grid: sitk.Image) -> np.ndarray:
    """The reference labels on `grid` in our ids; organs matching more or less than one of our structures skipped."""
    image = sitk.ReadImage(str(ct_path.parent / spec["file"]))
    ref = sitk.GetArrayFromImage(sitk.Resample(image, grid, sitk.Transform(), sitk.sitkNearestNeighbor, 0))
    ours = np.zeros(ref.shape, np.uint8)
    for organ in spec["organs"].values():
        ids = [i for i in EVERYTHING if matches(labels.name_of(i), organ["match"])]
        if len(ids) == 1:
            ours[np.isin(ref, organ["labels"])] = ids[0]
    return ours


def trunk(ct: np.ndarray, spine: np.ndarray) -> np.ndarray:
    """The trunk mask: body (holes filled per slice), eroded, the 3D component holding the most spine."""
    body = ct > BODY_HU
    for z in range(body.shape[0]):
        body[z] = ndimage.binary_fill_holes(body[z])
    body = ndimage.binary_erosion(body, iterations=ERODE)
    parts, _ = cast(tuple[np.ndarray, int], ndimage.label(body, structure=CONNECTIVITY))
    counts = np.bincount(parts[spine & (parts > 0)])
    return parts == counts.argmax() if counts.size > 1 else np.zeros_like(body)


def one_scan(job: tuple[Path, dict]) -> dict[int, tuple[float, float]]:
    """Per structure: the 1st and 99th percentile level of its voxels inside the trunk."""
    ct_path, spec = job
    ct = sitk.ReadImage(str(ct_path))
    size = [round(n * s / SPACING) for n, s in zip(ct.GetSize(), ct.GetSpacing(), strict=True)]
    grid = sitk.Image(size, sitk.sitkUInt8)
    grid.SetSpacing([SPACING] * 3)
    grid.SetOrigin(ct.GetOrigin())
    grid.SetDirection(ct.GetDirection())
    hu = sitk.GetArrayFromImage(sitk.Resample(ct, grid, sitk.Transform(), sitk.sitkLinear, -1024, sitk.sitkInt16))
    ours = references(ct_path, spec, grid)
    labelled = sitk.GetImageFromArray(ours)
    labelled.CopyInformation(grid)
    scale = spine_scale(labelled)
    if isinstance(scale, str):
        return {}
    inside = trunk(hu, np.isin(ours, SPINE))
    axes, offset = height_axes(grid)
    result = {}
    for label_id in (int(i) for i in np.unique(ours[inside]) if i):
        index = np.argwhere((ours == label_id) & inside)
        if len(index) >= MIN_VOXELS:
            levels = to_level(scale, index @ axes + offset)
            result[label_id] = (float(np.percentile(levels, 1)), float(np.percentile(levels, 99)))
    return result


def _edge(values: list[float]) -> float:
    """The largest value, after setting aside the few scans (≤ OUTLIER_SHARE) cut off from the rest by more than
    OUTLIER_GAP levels: reference mistakes, e.g. a hand by the thigh labelled skull."""
    ordered = sorted(values, reverse=True)
    most = int(OUTLIER_SHARE * len(ordered))
    cut = max((k for k in range(1, most + 1) if ordered[k - 1] - ordered[k] > OUTLIER_GAP), default=0)
    return round(ordered[cut], 1)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("folder", type=Path)
    parser.add_argument("--workers", type=int, default=4)
    args = parser.parse_args()
    library = json.loads((args.folder / "library.json").read_text(encoding="utf-8"))
    jobs = [(args.folder / name, entry["ground_truth"]) for name, entry in library.items() if entry.get("ground_truth")]
    ranges: dict[int, list[tuple[float, float]]] = {}
    with ProcessPoolExecutor(args.workers) as pool:
        for scan in pool.map(one_scan, jobs):
            for label_id, pair in scan.items():
                ranges.setdefault(label_id, []).append(pair)
    table = {
        str(i): {
            "name": labels.name_of(i),
            "levels": [
                None if i in OPEN_ABOVE else -_edge([-p[0] for p in v]),
                None if i in OPEN_BELOW else _edge([p[1] for p in v]),
            ],
        }
        for i, v in sorted(ranges.items())
        if len(v) >= MIN_SCANS
    }
    lines = ",\n".join(f"  {json.dumps(i)}: {json.dumps(entry)}" for i, entry in table.items())
    HEIGHTS_FILE.write_text("{\n" + lines + "\n}\n", encoding="utf-8")  # one structure per line
    print(f"{len(table)} structures from {len(jobs)} scans → {HEIGHTS_FILE}")


if __name__ == "__main__":
    main()
