"""Does remove_stray_pieces reproduce the demo's clean-up? Cleans every reference `raw` map and compares it with its
`clean` map, voxel for voxel (not shipped; CPU only).

Run from src/server:
    uv run python tools/benchmark/cleanup_check.py --manifest <eval4_labels/manifest.csv> [--workers 16]
"""

import argparse
import csv
import sys
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import SimpleITK as sitk

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "src"))

from segmentation.postprocess import remove_stray_pieces  # pyright: ignore[reportMissingImports]

PAIRS = {"nvidia": ("nvidia_raw", "nvidia_clean"), "original": ("original_raw", "original_clean")}


def check(job: tuple[str, str, Path, Path]) -> dict:
    scan, choice, raw_path, clean_path = job
    raw = sitk.Cast(sitk.ReadImage(str(raw_path)), sitk.sitkUInt16)
    ours = sitk.GetArrayFromImage(remove_stray_pieces(raw))
    clean = sitk.GetArrayFromImage(sitk.ReadImage(str(clean_path)))
    differ = ours != clean
    ids = Counter(np.concatenate([ours[differ], clean[differ]]).tolist())
    changed = int((sitk.GetArrayViewFromImage(raw) != ours).sum())
    return {
        "scan": scan,
        "choice": choice,
        "differ": int(differ.sum()),
        "ids": dict(ids.most_common(3)),
        "removed": changed,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--workers", type=int, default=8)
    args = parser.parse_args()
    root = args.manifest.parent
    jobs = [
        (row["scan"], choice, root / row[raw], root / row[clean])
        for row in csv.DictReader(args.manifest.open(encoding="utf-8"))
        for choice, (raw, clean) in PAIRS.items()
    ]
    with ProcessPoolExecutor(args.workers) as pool:
        results = list(pool.map(check, jobs, chunksize=4))
    for choice in PAIRS:
        rows = [r for r in results if r["choice"] == choice]
        bad = [r for r in rows if r["differ"]]
        removed = sum(r["removed"] for r in rows)
        print(f"{choice}: {len(rows)} maps, {len(rows) - len(bad)} identical, {removed} stray voxels removed in all")
        for r in sorted(bad, key=lambda r: -r["differ"])[:15]:
            print(f"    {r['scan']}: {r['differ']} voxels differ, ids {r['ids']}")


if __name__ == "__main__":
    main()
