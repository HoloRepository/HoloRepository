"""Accuracy against expert labels, copied from the prototype's scoring (holo/segmentation/scoring.py, fusion.tokens,
labels.pretty, engine_eval_report.boot) so numbers compare like for like. Reused by the full benchmark.

Expert labels are declared next to each CT in its folder's library.json ("ground_truth": file, organs → expert labels
and name patterns). A pattern matches structure names case-insensitively: words joined by "+" must all appear, "!word"
must not, "=words" matches exactly those words. Structures whose parent is a matched organ count as part of it.
"""

import json
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import SimpleITK as sitk
from scipy import ndimage

NSD_TOL_MM = 2.0
_DROP = {"urinary", "and", "or"}  # "urinary_bladder" ~ "bladder"


def dice(p: np.ndarray, g: np.ndarray) -> float:
    n = int(p.sum()) + int(g.sum())
    return 2.0 * int(np.logical_and(p, g).sum()) / n if n else 1.0


def _surface(m: np.ndarray) -> np.ndarray:
    return m & ~ndimage.binary_erosion(m)


def nsd(p: np.ndarray, g: np.ndarray, spacing_zyx, tol_mm: float = NSD_TOL_MM) -> float | None:
    """Fraction of both outlines' surface voxels within tol_mm of the other outline; None when g is empty."""
    if not g.any():
        return None
    if not p.any():
        return 0.0
    sp = np.asarray(spacing_zyx, float)
    pad = np.ceil(tol_mm / sp).astype(int) + 1
    p_box, g_box = ndimage.find_objects(p.astype(np.uint8))[0], ndimage.find_objects(g.astype(np.uint8))[0]
    assert p_box is not None and g_box is not None  # both masks are non-empty here
    box = tuple(
        slice(max(0, min(a.start, b.start) - k), min(n, max(a.stop, b.stop) + k))
        for a, b, k, n in zip(p_box, g_box, pad, p.shape, strict=True)
    )
    p, g = p[box], g[box]
    sp_, sg = _surface(p), _surface(g)
    dp = ndimage.distance_transform_edt(~sp_, sampling=sp)
    dg = ndimage.distance_transform_edt(~sg, sampling=sp)
    assert dp is not None and dg is not None  # returned when no output array is passed
    n = int(sp_.sum()) + int(sg.sum())
    return float(((dg[sp_] <= tol_mm).sum() + (dp[sg] <= tol_mm).sum()) / n) if n else 1.0


def tokens(name: str) -> frozenset[str]:
    return frozenset(w for w in name.lower().replace("_", " ").split() if w not in _DROP)


def pretty(name: str) -> str:
    return name.replace("_", " ").strip().capitalize()


def matches(name: str, patterns: list[str]) -> bool:
    name = name.lower()
    if any(m.startswith("=") and tokens(name) == tokens(m[1:]) for m in patterns):
        return True
    return any(
        not m.startswith("=") and all((w[1:] not in name) if w.startswith("!") else (w in name) for w in m.split("+"))
        for m in patterns
    )


class GroundTruth:
    """An expert label map on the CT grid and the organs it scores."""

    def __init__(self, labelmap: np.ndarray, spec: dict, spacing_zyx, source: str) -> None:
        self.labelmap, self.spacing_zyx, self.source = labelmap, spacing_zyx, source
        self.organs = {
            name: {
                "labels": o["labels"],
                "match": [m.lower() for m in o["match"]],
                "specialist": bool(o.get("specialist")),
            }
            for name, o in spec.get("organs", {}).items()
        }

    def score_organs(self, labelmap: np.ndarray, structures: dict) -> list[dict]:
        """Dice and NSD per expert organ; "absent" when the expert map doesn't contain it."""
        out = []
        for name, o in self.organs.items():
            ids = [
                s.id
                for s in structures.values()
                if (s.kind == "organ" or o["specialist"]) and matches(s.name, o["match"])
            ]
            g = np.isin(self.labelmap, o["labels"])
            if not g.any():
                out.append({"name": name, "dice": None, "absent": True, "structures": ids})
                continue
            parts = [] if o["specialist"] else [
                s.id for s in structures.values() if getattr(s, "parent", None) in ids and s.id not in ids
            ]  # fmt: skip
            p = np.isin(labelmap, ids + parts) if ids else np.zeros_like(g)
            sd = nsd(p, g, self.spacing_zyx)
            out.append({
                "name": name, "dice": round(dice(p, g), 3), "nsd": None if sd is None else round(sd, 3),
                "structures": ids, "parts": parts,
            })  # fmt: skip
        return out


def load_ground_truth(ct_path: Path, ct: sitk.Image) -> GroundTruth | None:
    """The expert labels declared for this CT in its folder's library.json, resampled to the CT grid if needed."""
    try:
        spec = (
            json.loads((ct_path.parent / "library.json").read_text(encoding="utf-8"))
            .get(ct_path.name, {})
            .get("ground_truth")
        )
    except (OSError, ValueError):  # fmt: skip
        return None
    if not spec:
        return None
    path = ct_path.parent / spec["file"]
    img = sitk.ReadImage(str(path))
    if (
        img.GetSize() != ct.GetSize()
        or not np.allclose(img.GetSpacing(), ct.GetSpacing())
        or not np.allclose(img.GetOrigin(), ct.GetOrigin(), atol=1e-3)
        or not np.allclose(img.GetDirection(), ct.GetDirection(), atol=1e-4)
    ):
        img = sitk.Resample(img, ct, sitk.Transform(), sitk.sitkNearestNeighbor, 0, sitk.sitkUInt8)
    return GroundTruth(sitk.GetArrayFromImage(img).astype(np.uint8), spec, tuple(ct.GetSpacing()[::-1]), str(path))


def structures(labelmap: np.ndarray, names: dict[int, str], parents: dict[int, int | None]) -> dict:
    """The structures present in a label map, as the prototype's scoring expects them."""
    present = [int(i) for i in np.unique(labelmap) if i]
    return {
        i: SimpleNamespace(id=i, name=pretty(names.get(i, str(i))), kind="organ", parent=parents.get(i))
        for i in present
    }


def scan_mean(organs: list[dict], key: str = "dice") -> float | None:
    """A scan's mean over its scored organs (the prototype report's per-scan figure)."""
    values = [o[key] for o in organs if o.get(key) is not None]
    return float(np.mean(values)) if values else None


def boot(values, n: int = 10000, seed: int = 0) -> tuple[float | None, float | None, float | None]:
    """Mean and bootstrap 95% CI."""
    d = np.asarray(values, float)
    if len(d) == 0:
        return None, None, None
    means = d[np.random.default_rng(seed).integers(0, len(d), (n, len(d)))].mean(1)
    return float(d.mean()), float(np.percentile(means, 2.5)), float(np.percentile(means, 97.5))
