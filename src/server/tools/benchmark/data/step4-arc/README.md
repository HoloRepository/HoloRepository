# Step 4 device check scans

Five scans for checking a device or precision against the demo's reference maps without cream: 3 AMOS (`amos_0001`
is a wide 768 × 768 scan), 1 KiTS23, 1 MSD hepatic vessel.

- `cts/`: the CTs (public datasets: AMOS, KiTS23, MSD Task08).
- `refs/`: the demo's raw reference maps (`baseline/raw/` = `nvidia`, `E4_original/raw/` = `original`) and
  `manifest.csv` (a subset of cream's `eval4_labels/manifest.csv`, with SHA-256).

Run from `src/server`:

```bash
D=tools/benchmark/data/step4-arc
uv run python tools/benchmark/equivalence.py run --manifest $D/refs/manifest.csv --ct-dir $D/cts --out <out> --precision fp32
uv run python tools/benchmark/equivalence.py summary --out <out>
```
