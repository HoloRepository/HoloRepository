"""Real peak memory of an add-on on one scan, safe to run on a small machine (not shipped).

Run from src/server:
    uv run python tools/addon_ram.py <ct.nii.gz> --addon kidney [--label-map map.nii.gz | --save-label-map map.nii.gz]
        [--cap-gb 11] [--min-free-gb 1] [--out addon-ram.jsonl]

The work runs in a child process; this parent stays light, samples it every 0.5 s and writes each sample to --out
straight away, so the numbers survive a crash. It stops the child before the machine runs out: when the child's
memory passes --cap-gb, or the system's available memory drops under --min-free-gb.

- Without --label-map: NV-Segment-CT, then the add-on, in one process (as the server runs them).
- With --label-map: the add-on alone, from a saved base label map (its own peak).

Memory per sample:
- tree: the child and its workers, shared memory counted once (Linux: PSS; macOS / Windows: unique memory of each
  process plus the largest shared part, an estimate);
- rss: the plain RSS sum (counts shared memory in every worker, as the prototype reported);
- device: the GPU memory in use, sampled (on a Mac this is system RAM too, and isn't in tree or rss). Sampling
  misses the add-on's short peaks: its exact peak is reported as device_peak_gb when it finishes (CUDA / XPU);
- system drop: fall in the system's available memory since the start (everything, other apps included). On a Mac,
  memory macOS compresses or swaps leaves tree and rss, so under pressure this is the figure to trust.
"""

import argparse
import io
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

import psutil

SERVER = Path(__file__).resolve().parents[1]
GB = 1024**3
STATUS = "STATUS "  # the child's phase and device-memory lines on stdout


# ---------------------------------------------------------------- parent: sample, record, cap


def tree_gb(root: psutil.Process) -> tuple[float, float]:
    """(shared memory counted once, plain RSS sum) of a process and its children, in GB."""
    unique = rss = largest_shared = 0
    for process in [root, *root.children(recursive=True)]:
        try:
            info = process.memory_full_info()
        except psutil.Error:  # exited between listing and reading
            continue
        rss += info.rss
        if (pss := getattr(info, "pss", None)) is not None:  # Linux
            unique += pss
        else:
            unique += info.uss
            largest_shared = max(largest_shared, info.rss - info.uss)
    return (unique + largest_shared) / GB, rss / GB


def parent(args: argparse.Namespace) -> None:
    cmd = [sys.executable, __file__, str(args.ct), "--addon", args.addon, "--child"]
    cmd += ["--label-map", str(args.label_map)] if args.label_map else []
    cmd += ["--save-label-map", str(args.save_label_map)] if args.save_label_map else []
    cmd += ["--device", args.device] if args.device else []
    child = subprocess.Popen(cmd, stdout=subprocess.PIPE, text=True, encoding="utf-8", cwd=SERVER)
    root = psutil.Process(child.pid)
    state = {"phase": "start", "device_gb": 0.0}
    events: list[dict] = []

    def read() -> None:
        assert child.stdout
        for line in child.stdout:
            if line.startswith(STATUS):
                event = json.loads(line.removeprefix(STATUS))
                state.update({k: v for k, v in event.items() if k in ("phase", "device_gb")})
                if "phase" in event or "seconds" in event:
                    events.append(event)
            else:
                print("    " + line, end="", flush=True)

    threading.Thread(target=read, daemon=True).start()
    start_available = psutil.virtual_memory().available / GB
    peaks: dict[str, dict[str, float]] = {}
    stopped = None
    with args.out.open("w", encoding="utf-8") as out:
        while child.poll() is None:
            tree, rss = tree_gb(root)
            available = psutil.virtual_memory().available / GB
            sample = {
                "t": round(time.time(), 1), "phase": state["phase"], "tree_gb": round(tree, 2), "rss_gb": round(rss, 2),
                "device_gb": state["device_gb"], "system_drop_gb": round(start_available - available, 2),
                "available_gb": round(available, 2),
            }  # fmt: skip
            out.write(json.dumps(sample) + "\n")
            out.flush()
            os.fsync(out.fileno())
            phase = peaks.setdefault(state["phase"], {})
            for key in ("tree_gb", "rss_gb", "device_gb", "system_drop_gb"):
                phase[key] = max(phase.get(key, 0.0), sample[key] or 0.0)
            if tree + (state["device_gb"] or 0) > args.cap_gb or available < args.min_free_gb:
                stopped = f"stopped in {state['phase']}: {tree:.1f} GB + device {state['device_gb']} GB, {available:.1f} GB free"
                for process in [*root.children(recursive=True), root]:
                    process.kill()
                break
            time.sleep(0.5)
    child.wait()
    status = stopped or ("ok" if child.returncode == 0 else f"failed (exit {child.returncode})")
    report = {"ct": args.ct.name, "available_at_start_gb": round(start_available, 1), "addon": args.addon, "mode": "addon only" if args.label_map else "engine + addon",
              "status": status, "events": events, "peaks_by_phase": peaks}  # fmt: skip
    print(json.dumps(report, indent=2))


# ---------------------------------------------------------------- child: the work


def child(args: argparse.Namespace) -> None:
    import numpy as np
    import SimpleITK as sitk

    sys.path.insert(0, str(SERVER / "src"))
    from segmentation import devices  # pyright: ignore[reportMissingImports]
    from segmentation.addons import ADDONS  # pyright: ignore[reportMissingImports]

    def status(**event) -> None:
        print(STATUS + json.dumps(event), flush=True)

    device = devices.setup(args.device)

    def report_device() -> None:  # the GPU memory isn't visible from the parent
        while True:
            status(device_gb=device.used_gb())
            time.sleep(0.5)

    threading.Thread(target=report_device, daemon=True).start()
    status(phase="read ct")
    image = sitk.ReadImage(str(args.ct))
    ct = sitk.Cast(
        sitk.Clamp(sitk.Round(sitk.Cast(image, sitk.sitkFloat32)), sitk.sitkFloat32, -32768, 32767), sitk.sitkInt16
    )
    del image

    if args.label_map:
        label_map = sitk.ReadImage(str(args.label_map))
    else:
        from segmentation.engines.nv_segment_ct import NVSegmentCT  # pyright: ignore[reportMissingImports]
        from segmentation.timing import StageTimer  # pyright: ignore[reportMissingImports]

        status(phase="engine")
        start = time.perf_counter()
        engine = NVSegmentCT()
        engine.load(device)
        label_map, _ = engine.segment(ct, StageTimer(device))
        status(phase="engine", seconds=round(time.perf_counter() - start, 1))
        if args.save_label_map:
            sitk.WriteImage(label_map, str(args.save_label_map), useCompression=True)

    addon = ADDONS[args.addon]()
    if not addon.prepare(device):
        sys.exit("add-on unavailable")
    status(phase="addon", main_organ_ml=round(addon.main_organ_ml(label_map), 1))
    device.empty_cache()  # as predict does, so the peak below is the add-on's own
    device.reset_peak()
    start = time.perf_counter()
    output = addon.predict(ct, label_map)  # the heavy part; merging is a few array operations
    values, voxels = np.unique(sitk.GetArrayViewFromImage(output), return_counts=True)
    counts = dict(zip(values.tolist(), voxels.tolist(), strict=True))
    peak, kind = device.peak_gb()
    status(
        phase="addon",
        seconds=round(time.perf_counter() - start, 1),
        device_peak_gb=peak,
        device_peak=kind,
        output_voxels=counts,
    )
    status(phase="done")


def main() -> None:
    if isinstance(sys.stdout, io.TextIOWrapper):  # parent and child: Windows writes a pipe in its code page (cp1252)
        sys.stdout.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("ct", type=Path)
    parser.add_argument("--addon", required=True, choices=("kidney", "liver"))
    parser.add_argument("--label-map", type=Path, help="run the add-on alone on this saved base label map")
    parser.add_argument("--save-label-map", type=Path, help="save NV-Segment-CT's label map here for later runs")
    parser.add_argument("--device", help="cuda, xpu, mps or cpu (default: detected)")
    parser.add_argument("--cap-gb", type=float, default=11.0, help="stop when the child uses more (tree + device)")
    parser.add_argument("--min-free-gb", type=float, default=1.0, help="stop when the system has less available")
    parser.add_argument("--out", type=Path, default=Path("addon-ram.jsonl"), help="samples, written as they come")
    parser.add_argument("--child", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    (child if args.child else parent)(args)


if __name__ == "__main__":
    main()
