"""Step 3.8: run the NV-Segment-CT engine on the demo's > 8 GB scans with the GPU capped at 8 GB (not shipped).

Run from src/server on cream (capped) or the RTX 5060 laptop (a real 8 GB card):
    uv run python tools/cap_test.py /path/to/amos_0052.nii.gz /path/to/kits23_case_00165.nii.gz ... [--cap-gb 8]

Each scan reports pass / out-of-memory with seconds, device memory and RAM per stage; all of it goes to
cap-test-report.json to paste into the issue. An out-of-memory scan doesn't stop the others.
"""

import argparse
import json
import sys
import time
from pathlib import Path

import SimpleITK as sitk
import torch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))

# src/ is added to sys.path above, which pyright can't see.
from log import setup_logging  # pyright: ignore[reportMissingImports]
from segmentation import devices  # pyright: ignore[reportMissingImports]
from segmentation.ct_input import standardise  # pyright: ignore[reportMissingImports]
from segmentation.engines.nv_segment_ct import NVSegmentCT  # pyright: ignore[reportMissingImports]
from segmentation.timing import StageTimer  # pyright: ignore[reportMissingImports]

GB = 1024**3


def read_ct(path: Path) -> sitk.Image:
    """The scan as Int16 HU, normalised as uploads are (standard NIfTI CTs: the upload checks aren't needed)."""
    return standardise(sitk.ReadImage(str(path)))


def cap(device: devices.Device, cap_gb: float) -> None:
    """Limit the allocator to cap_gb, and make free_gb report what's left under the cap (it reads the whole card)."""
    if device.type not in ("cuda", "xpu"):
        print(f"No memory cap on {device.type}: results are uncapped")
        return
    backend = getattr(torch, device.type)
    total = backend.get_device_properties(device.device).total_memory
    index = device.device.index if device.device.index is not None else backend.current_device()  # needs one
    backend.set_per_process_memory_fraction(min(cap_gb * GB / total, 1.0), index)

    def free_under_cap(self: devices.Device) -> float:
        real = backend.mem_get_info(self.device)[0] / GB
        return round(min(real, cap_gb - backend.memory_reserved(self.device) / GB), 2)

    devices.Device.free_gb = free_under_cap  # type: ignore[method-assign]
    print(f"{device.name}: capped at {cap_gb} GB of {total / GB:.1f} GB")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("scans", nargs="+", type=Path)
    parser.add_argument("--cap-gb", type=float, default=8.0)
    parser.add_argument("--device", help="cuda, xpu, mps or cpu (default: detected)")
    parser.add_argument("--out", type=Path, default=Path("cap-test-report.json"))
    args = parser.parse_args()

    setup_logging()
    device = devices.setup(args.device)
    cap(device, args.cap_gb)
    engine = NVSegmentCT()
    engine.load(device)

    results = []
    for path in args.scans:
        ct = read_ct(path)
        timer = StageTimer(device)
        start = time.perf_counter()
        try:
            engine.segment(ct, timer)
            status = "pass"
        except torch.OutOfMemoryError as error:
            status = f"out of memory: {str(error).splitlines()[0]}"
        result = {
            "scan": path.name,
            "size": list(ct.GetSize()),
            "spacing": [round(s, 3) for s in ct.GetSpacing()],
            "status": status,
            "seconds": round(time.perf_counter() - start, 1),
            **timer.report(),
        }
        results.append(result)
        print(f"{path.name}: {status}, {result['seconds']} s, peak device {result['peak_device_gb']} GB")
        for stage, figures in result["stages"].items():
            print(
                f"    {stage:14} {figures['seconds']:7.1f} s  device {figures['device_gb']} GB  RAM {figures['ram_gb']} GB"
            )
        if device.type in ("cuda", "xpu"):
            getattr(torch, device.type).empty_cache()

    report = {"device": device.describe(), "cap_gb": args.cap_gb, "window_gb": engine.window_gb, "scans": results}
    args.out.write_text(json.dumps(report, indent=2), encoding="utf-8")
    failed = [r["scan"] for r in results if r["status"] != "pass"]
    print(
        f"\n{len(results) - len(failed)} / {len(results)} passed" + (f"; failed: {', '.join(failed)}" if failed else "")
    )
    print(f"Report: {args.out}")


if __name__ == "__main__":
    main()
