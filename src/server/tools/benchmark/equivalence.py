"""Step 4: does the new engine reproduce the demo's label maps? (not shipped)

Run from src/server, in three steps:
    uv run python tools/benchmark/equivalence.py run --manifest <eval4_labels/manifest.csv> --out <dir> [--extra ct...]
    uv run python tools/benchmark/equivalence.py score --out <dir>
    uv run python tools/benchmark/equivalence.py summary --out <dir> [--docs docs/benchmarks/step-4]

run: one inference pass per scan giving both label choices (raw, before post-processing), compared voxel for voxel
with the demo's reference maps (SHA-256 checked first). The model stays loaded in a worker process; a scan over the
RAM cap or the time limit kills the worker, is recorded, and the worker restarts. Resumable.
score: Dice / NSD of ours and the references against the expert labels, and nvidia agreement off nearest-neighbour
ties (CPU, in parallel).
summary: per-scan CSV and the pass conditions as markdown.
"""

import argparse
import csv
import dataclasses
import hashlib
import io
import json
import queue
import subprocess
import sys
import threading
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import psutil
import SimpleITK as sitk

SERVER = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(SERVER / "src"))

import scoring  # pyright: ignore[reportMissingImports]  (same folder as this script)

RESULT = "RESULT "  # marks the worker's result lines on stdout
CHOICES = ("nvidia", "original")
REFERENCE = {"nvidia": "nvidia_raw", "original": "original_raw"}
DEMO_GAIN = (0.0074, 0.0070, 0.0078)  # demo: original − nvidia, AMOS Dice, mean and 95% CI


# ---------------------------------------------------------------- scans


def scans(args: argparse.Namespace) -> list[dict]:
    """Manifest rows (paths resolved), plus --extra CTs with no reference; --scans narrows by name."""
    root = args.manifest.parent
    rows = list(csv.DictReader(args.manifest.open(encoding="utf-8")))
    for row in rows:
        ct = Path(row["ct_path"])
        row["ct_path"] = str(ct if ct.exists() or not args.ct_dir else args.ct_dir / ct.name)
        for key in REFERENCE.values():
            row[key] = str(root / row[key])
    rows += [{"scan": Path(p).name.removesuffix(".nii.gz"), "dataset": "extra", "ct_path": p} for p in args.extra]
    if args.scans:
        rows = [r for r in rows if r["scan"] in args.scans]
    return rows


def check_references(rows: list[dict]) -> None:
    bad = [
        row[key] for row in rows for key in REFERENCE.values()
        if key in row and hashlib.sha256(Path(row[key]).read_bytes()).hexdigest() != row[f"{key}_sha256"]
    ]  # fmt: skip
    if bad:
        sys.exit(f"Reference maps changed since the manifest was written: {bad[:5]}")


def read_ct(path: str) -> sitk.Image:
    """Int16 HU, normalised as uploads are (the scans are standard NIfTI CTs, so the upload checks aren't needed)."""
    from segmentation.ct_input import standardise  # pyright: ignore[reportMissingImports]

    return standardise(sitk.ReadImage(path))


def same_grid(a: sitk.Image, b: sitk.Image) -> None:
    """Voxel-by-voxel comparisons need one grid: size, spacing, origin and direction (to float32 rounding)."""
    if a.GetSize() != b.GetSize() or not all(
        np.allclose(get(a), get(b), atol=1e-4)
        for get in (sitk.Image.GetSpacing, sitk.Image.GetOrigin, sitk.Image.GetDirection)
    ):
        raise ValueError(f"Not on the same grid: {a.GetSize()} vs {b.GetSize()} (check --ct-dir)")


def read_results(out: Path, name: str) -> dict[str, dict]:
    path = out / name
    return (
        {r["scan"]: r for r in map(json.loads, path.read_text(encoding="utf-8").splitlines())} if path.exists() else {}
    )


# ---------------------------------------------------------------- run: driver and worker


def run(args: argparse.Namespace) -> None:
    rows = scans(args)
    check_references([r for r in rows if r["dataset"] != "extra"])
    args.out.mkdir(parents=True, exist_ok=True)
    done = read_results(args.out, "results.jsonl")
    todo = [r for r in rows if r["scan"] not in done]
    print(f"{len(rows)} scans, {len(todo)} to run → {args.out}", flush=True)

    worker = None
    for i, row in enumerate(todo, 1):
        worker = worker or Worker(args)
        print(f"[{i}/{len(todo)}] {row['scan']}", flush=True)
        result = worker.run(row, args.timeout_min * 60, args.max_ram_gb)
        if result["status"] in ("timeout", "out_of_memory_ram", "worker_died"):
            worker.stop()
            worker = None
        with (args.out / "results.jsonl").open("a", encoding="utf-8") as f:
            f.write(json.dumps(result) + "\n")
        agree = ", ".join(f"{c} {result.get(f'agreement_{c}')}" for c in CHOICES)
        print(
            f"    {result['status']}, {result.get('seconds')} s, GPU {result.get('peak_device_gb')} GB, {agree}",
            flush=True,
        )
    if worker:
        worker.stop()


class Worker:
    """The model loaded once in a child process; one scan at a time over stdin / stdout."""

    def __init__(self, args: argparse.Namespace) -> None:
        cmd = [sys.executable, __file__, "worker", "--out", str(args.out), "--precision", args.precision]
        cmd += ["--device", args.device] if args.device else []
        self.process = subprocess.Popen(
            cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, encoding="utf-8", cwd=SERVER
        )
        self.lines: queue.Queue[str] = queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()
        self.ps = psutil.Process(self.process.pid)

    def _read(self) -> None:
        assert self.process.stdout
        for line in self.process.stdout:
            if line.startswith(RESULT):
                self.lines.put(line.removeprefix(RESULT))
            else:
                print("    " + line, end="", flush=True)
        self.lines.put("")  # the worker exited

    def run(self, row: dict, timeout_s: float, max_ram_gb: float) -> dict:
        assert self.process.stdin
        self.process.stdin.write(json.dumps(row) + "\n")
        self.process.stdin.flush()
        start, peak_ram = time.time(), 0.0
        while True:
            try:
                line = self.lines.get(timeout=0.5)
                if not line:
                    return {"scan": row["scan"], "dataset": row["dataset"], "status": "worker_died"}
                return {**json.loads(line), "process_peak_ram_gb": round(peak_ram, 2)}
            except queue.Empty:
                peak_ram = max(peak_ram, self._ram_gb())
                why = (
                    "out_of_memory_ram"
                    if peak_ram > max_ram_gb
                    else "timeout"
                    if time.time() - start > timeout_s
                    else None
                )
                if why:
                    return {
                        "scan": row["scan"],
                        "dataset": row["dataset"],
                        "status": why,
                        "process_peak_ram_gb": round(peak_ram, 2),
                    }

    def _ram_gb(self) -> float:
        try:
            return sum(p.memory_info().rss for p in [self.ps, *self.ps.children(recursive=True)]) / 1024**3
        except psutil.Error:
            return 0.0

    def stop(self) -> None:
        self.process.kill()
        self.process.wait()


def worker(args: argparse.Namespace) -> None:
    import torch

    from log import setup_logging  # pyright: ignore[reportMissingImports]
    from segmentation import devices  # pyright: ignore[reportMissingImports]
    from segmentation.engines.nv_segment_ct import NVSegmentCT  # pyright: ignore[reportMissingImports]

    setup_logging()
    device = devices.setup(args.device)
    if args.precision != "auto":
        precision = {"fp32": None, "fp16": torch.float16, "bf16": torch.bfloat16}[args.precision]
        device = dataclasses.replace(device, precision=precision)
    engine = NVSegmentCT()
    engine.load(device)
    for line in sys.stdin:
        row = json.loads(line)
        try:
            result = one_scan(engine, device, row, args.out)
        except torch.OutOfMemoryError as error:
            result = {
                "scan": row["scan"],
                "dataset": row["dataset"],
                "status": "out_of_memory_gpu",
                "error": str(error)[:300],
            }
            if device.type in ("cuda", "xpu"):
                getattr(torch, device.type).empty_cache()
        except Exception as error:  # a broken scan must not stop the others  # noqa: BLE001
            result = {"scan": row["scan"], "dataset": row["dataset"], "status": "error", "error": repr(error)[:300]}
        print(RESULT + json.dumps(result), flush=True)


def one_scan(engine, device, row: dict, out: Path) -> dict:
    """One inference pass, both label choices (as NVSegmentCT.segment, with two label maps), compared and saved."""
    from segmentation.engines.nv_segment_ct.inference import pad, plan_rows, stream  # pyright: ignore[reportMissingImports]
    from segmentation.engines.nv_segment_ct.mapping import LabelMap  # pyright: ignore[reportMissingImports]
    from segmentation.engines.nv_segment_ct.preprocess import preprocess  # pyright: ignore[reportMissingImports]
    from segmentation.timing import StageTimer  # pyright: ignore[reportMissingImports]

    start = time.perf_counter()
    timer = StageTimer(device)
    with timer("ct load"):
        ct = read_ct(row["ct_path"])
    with timer("preprocessing"):
        prepared = preprocess(ct, device)
    padded, padding = pad(prepared.image)
    x, y, z = padded.shape[2:]
    label_maps = {c: LabelMap(ct, prepared, device, c) for c in CHOICES}
    for slab in stream(engine.model, padded, padding, plan_rows((x, y, z)), device, engine.window_gb, timer):
        for choice, label_map in label_maps.items():
            with timer(f"mapping back {choice}"):
                label_map.add(slab)
    result = {"scan": row["scan"], "dataset": row["dataset"], "status": "ok", "size": list(ct.GetSize())}
    for choice, label_map in label_maps.items():
        with timer(f"mapping back {choice}"):
            image = label_map.image()
        path = out / "labels" / choice / f"{row['scan']}.nii.gz"
        path.parent.mkdir(parents=True, exist_ok=True)
        sitk.WriteImage(sitk.Cast(image, sitk.sitkUInt8), str(path), useCompression=True)
        if REFERENCE[choice] in row:
            reference = sitk.ReadImage(row[REFERENCE[choice]])
            same_grid(image, reference)
            ours = sitk.GetArrayFromImage(image)
            ref = sitk.GetArrayFromImage(reference)
            differ = ours != ref
            result[f"agreement_{choice}"] = round(100 * (1 - float(differ.mean())), 4)
            counts = np.bincount(ref[differ].ravel(), minlength=256)
            result[f"differ_{choice}"] = {int(i): int(counts[i]) for i in np.argsort(counts)[::-1][:3] if counts[i]}
    report = timer.report()
    return {
        **result,
        "seconds": round(time.perf_counter() - start, 2),
        "stages_s": {s: v["seconds"] for s, v in report["stages"].items()},
        "peak_device_gb": report["peak_device_gb"],
        "peak_ram_gb": report["peak_ram_gb"],
    }


# ---------------------------------------------------------------- score


def score(args: argparse.Namespace) -> None:
    results = read_results(args.out, "results.jsonl")
    rows = {r["scan"]: r for r in scans(args)}
    done = read_results(args.out, "scores.jsonl")
    todo = [rows[s] for s, r in results.items() if r["status"] == "ok" and s not in done and s in rows]
    print(f"Scoring {len(todo)} scans on {args.workers} processes", flush=True)
    with ProcessPoolExecutor(args.workers) as pool, (args.out / "scores.jsonl").open("a", encoding="utf-8") as f:
        for record in pool.map(score_scan, todo, [args.out] * len(todo)):
            f.write(json.dumps(record) + "\n")
            f.flush()


def score_scan(row: dict, out: Path) -> dict:
    import torch

    from segmentation import labels  # pyright: ignore[reportMissingImports]
    from segmentation.devices import Device  # pyright: ignore[reportMissingImports]
    from segmentation.engines.nv_segment_ct.preprocess import preprocess  # pyright: ignore[reportMissingImports]

    names = {i: label.name for i, label in labels.BY_ID.items()}
    parents = {i: label.parent for i, label in labels.BY_ID.items()}
    ct = read_ct(row["ct_path"])
    record: dict = {"scan": row["scan"], "dataset": row["dataset"]}
    if "nvidia_raw" in row:
        affine = preprocess(ct, Device(torch.device("cpu"), "cpu", None, None, True)).affine.numpy()
        tie = ties(ct, affine)
        ours_image = sitk.ReadImage(str(out / "labels" / "nvidia" / f"{row['scan']}.nii.gz"))
        reference = sitk.ReadImage(row["nvidia_raw"])
        same_grid(ours_image, reference)
        same_grid(ours_image, ct)  # the tie mask is on the CT's grid
        ours, ref = sitk.GetArrayFromImage(ours_image), sitk.GetArrayFromImage(reference)
        record["tie_voxels_pct"] = round(100 * float(tie.mean()), 2)
        record["agreement_nvidia_off_ties"] = round(100 * float((ours == ref)[~tie].mean()), 4)
    gt = scoring.load_ground_truth(Path(row["ct_path"]), ct)
    record["ground_truth"] = gt is not None
    if gt is None:
        return record
    record["specialist_only"] = all(o["specialist"] for o in gt.organs.values())
    maps = {f"ours_{c}": out / "labels" / c / f"{row['scan']}.nii.gz" for c in CHOICES}
    maps |= {f"ref_{c}": Path(row[REFERENCE[c]]) for c in CHOICES if REFERENCE[c] in row}
    for name, path in maps.items():
        labelmap = sitk.GetArrayFromImage(sitk.ReadImage(str(path)))
        record[name] = gt.score_organs(labelmap, scoring.structures(labelmap, names, parents))
    return record


def ties(ct: sitk.Image, affine: np.ndarray) -> np.ndarray:
    """CT voxels [Z, Y, X] lying halfway between two 1.5 mm voxels along some axis.

    Nearest neighbour has two equally right answers there: SimpleITK rounds up, the reference's Invertd went
    whichever way float noise took it. Axis-aligned grids only (an oblique one has no such planes: all False).
    """
    from segmentation.engines.nv_segment_ct.preprocess import ct_affine  # pyright: ignore[reportMissingImports]

    ct_to_model = np.linalg.solve(affine, ct_affine(ct).numpy())
    size = ct.GetSize()
    mask = np.zeros(size[::-1], bool)
    for axis, n in enumerate(size):
        column = np.abs(ct_to_model[:3, axis])
        model_axis = int(column.argmax())
        if (np.delete(column, model_axis) > 1e-6 * column[model_axis]).any():
            return np.zeros(size[::-1], bool)
        position = ct_to_model[model_axis, axis] * np.arange(n) + ct_to_model[model_axis, 3]
        half = np.abs(position % 1 - 0.5) < 1e-3
        mask |= half.reshape([n if numpy_axis == 2 - axis else 1 for numpy_axis in range(3)])
    return mask


# ---------------------------------------------------------------- summary


def summary(args: argparse.Namespace) -> None:
    results = read_results(args.out, "results.jsonl")
    scores = read_results(args.out, "scores.jsonl")
    target = args.docs or args.out
    target.mkdir(parents=True, exist_ok=True)

    columns = ["scan", "dataset", "status", "size", "seconds", "peak_device_gb", "peak_ram_gb", "process_peak_ram_gb"]
    columns += [f"agreement_{c}" for c in CHOICES] + [f"differ_{c}" for c in CHOICES]
    tie_columns = ["agreement_nvidia_off_ties", "tie_voxels_pct"]
    maps = ("ours_nvidia", "ref_nvidia", "ours_original", "ref_original")
    stages = sorted({s for r in results.values() for s in r.get("stages_s", {})})
    with (target / "equivalence.csv").open("w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(
            columns
            + tie_columns
            + [f"dice_{m}" for m in maps]
            + [f"nsd_{m}" for m in maps]
            + [f"s_{s}" for s in stages]
        )
        for scan, r in sorted(results.items()):
            s = scores.get(scan, {})
            means = [_round(scoring.scan_mean(s[m], key)) if s.get(m) else "" for key in ("dice", "nsd") for m in maps]
            writer.writerow(
                [json.dumps(r.get(c)) if isinstance(r.get(c), dict | list) else r.get(c, "") for c in columns]
                + [s.get(c, "") for c in tie_columns] + means + [r.get("stages_s", {}).get(st, "") for st in stages]
            )  # fmt: skip
    (target / "summary.md").write_text(summary_markdown(results, scores, stages), encoding="utf-8")
    print((target / "summary.md").read_text(encoding="utf-8"))


def summary_markdown(results: dict, scores: dict, stages: list[str]) -> str:
    ok = [r for r in results.values() if r["status"] == "ok"]
    failed = [f"{r['scan']} ({r['status']})" for r in results.values() if r["status"] != "ok"]
    lines = [f"# Step 4: equivalence\n\n{len(results)} scans, {len(ok)} ran, failures: {', '.join(failed) or 'none'}\n"]

    lines += ["## Voxel agreement with the reference raw maps (pass: ≥ 99.9% on every scan)\n",
              "| Label choice | Scans | Mean % | Worst % (scan) | Below 99.9% |", "|---|---|---|---|---|"]  # fmt: skip
    off_ties = [{**r, "agreement_nvidia off ties": s["agreement_nvidia_off_ties"]}
                for r in ok if "agreement_nvidia_off_ties" in (s := scores.get(r["scan"], {}))]  # fmt: skip
    for c, rows in [(c, ok) for c in CHOICES] + [("nvidia off ties", off_ties)]:
        values = sorted((r[f"agreement_{c}"], r["scan"]) for r in rows if f"agreement_{c}" in r)
        if values:
            below = [s for v, s in values if v < 99.9]
            lines.append(
                f"| {c} | {len(values)} | {np.mean([v for v, _ in values]):.4f} | {values[0][0]:.4f} ({values[0][1]}) "
                f"| {len(below)}{': ' + ', '.join(below[:10]) if below else ''} |"
            )
    if off_ties:
        lines.append(
            "\nnvidia is judged off ties: CT voxels halfway between two 1.5 mm voxels (nearest neighbour has two equally "
            "right answers there; SimpleITK rounds up, the reference's Invertd followed float noise). `original` "
            "interpolates scores, so it has no ties."
        )

    for dataset in sorted({_dataset(s["scan"]) for s in scores.values()}):
        scored = [s for s in scores.values() if _dataset(s["scan"]) == dataset and s.get("ours_nvidia")]
        if not scored:
            continue
        if all(s.get("specialist_only") for s in scored):
            lines.append(
                f"\n## {dataset}: not scored\n\nIts expert labels are specialist structures (add-ons, step 6)."
            )
            continue
        lines += [f"\n## {dataset}: mean Dice / NSD over {len(scored)} scans (raw maps, before clean-up)\n",
                  "| Map | Dice | NSD |", "|---|---|---|"]  # fmt: skip
        for m in ("ours_nvidia", "ref_nvidia", "ours_original", "ref_original"):
            dice = [v for s in scored if s.get(m) and (v := scoring.scan_mean(s[m])) is not None]
            surface = [v for s in scored if s.get(m) and (v := scoring.scan_mean(s[m], "nsd")) is not None]
            if dice:
                lines.append(f"| {m} | {np.mean(dice):.4f} | {np.mean(surface):.4f} |")
        for c in CHOICES:
            pairs = [
                (scoring.scan_mean(s[f"ours_{c}"]), scoring.scan_mean(s[f"ref_{c}"]))
                for s in scored
                if s.get(f"ref_{c}")
            ]
            diff = np.mean([a - b for a, b in pairs if a is not None and b is not None]) if pairs else None
            if diff is not None:
                verdict = "pass" if abs(diff) <= 0.001 else "FAIL"
                lines.append(f"\nOurs − reference, {c}: {diff:+.5f} Dice (pass: within 0.001) → {verdict}")
        gain = [
            a - b for s in scored
            if (a := scoring.scan_mean(s["ours_original"])) is not None and (b := scoring.scan_mean(s["ours_nvidia"])) is not None
        ]  # fmt: skip
        mean, low, high = scoring.boot(gain)
        if mean is not None:
            line = f"\nGain original − nvidia (ours): {mean:+.4f} Dice (95% CI {low:+.4f} to {high:+.4f})"
            if dataset == "amos":  # the demo's figure is AMOS only
                inside = DEMO_GAIN[1] <= mean <= DEMO_GAIN[2]
                line += f"; demo {DEMO_GAIN[0]:+.4f} ({DEMO_GAIN[1]:+.4f} to {DEMO_GAIN[2]:+.4f}) → {'inside' if inside else 'OUTSIDE'}"
            lines.append(line)

    lines += ["\n## Time and memory (scans that ran)\n", "| | Median | 90th pct | Max |", "|---|---|---|---|"]
    for label, values in [
        ("Total s", [r["seconds"] for r in ok]),
        *[(f"{s} s", [r["stages_s"].get(s, 0) for r in ok]) for s in stages],
        ("Peak device GB", [r["peak_device_gb"] for r in ok if r.get("peak_device_gb") is not None]),
        ("Peak RAM GB (process)", [r["process_peak_ram_gb"] for r in ok if r.get("process_peak_ram_gb") is not None]),
    ]:
        if values:
            lines.append(f"| {label} | {np.median(values):.2f} | {np.percentile(values, 90):.2f} | {max(values):.2f} |")
    return "\n".join(lines) + "\n"


def _dataset(scan: str) -> str:
    return scan.split("_")[0]  # amos, kits23, msd


def _round(value: float | None) -> float | str:
    return "" if value is None else round(value, 4)


# ---------------------------------------------------------------- command line


def main() -> None:
    if isinstance(sys.stdout, io.TextIOWrapper):  # Windows writes a pipe in its code page (cp1252), which lacks "→"
        sys.stdout.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("run", "score", "summary", "worker"):
        sub = commands.add_parser(name)
        sub.add_argument("--out", type=Path, required=True)
        if name in ("run", "score"):
            sub.add_argument("--manifest", type=Path, required=True)
            sub.add_argument("--ct-dir", type=Path, help="where the CTs are, when not at the manifest's paths")
            sub.add_argument("--scans", nargs="*", help="only these scan names")
            sub.add_argument("--extra", nargs="*", default=[], help="CTs with no reference (time and memory only)")
        if name in ("run", "worker"):
            sub.add_argument("--device", help="cuda, xpu, mps or cpu (default: detected)")
            sub.add_argument("--precision", choices=("auto", "fp32", "fp16", "bf16"), default="auto")
        if name == "run":
            sub.add_argument("--max-ram-gb", type=float, default=48)
            sub.add_argument("--timeout-min", type=float, default=10)
        if name == "score":
            sub.add_argument("--workers", type=int, default=8)
        if name == "summary":
            sub.add_argument("--docs", type=Path, help="also write equivalence.csv and summary.md here")
    args = parser.parse_args()
    {"run": run, "score": score, "summary": summary, "worker": worker}[args.command](args)


if __name__ == "__main__":
    main()
