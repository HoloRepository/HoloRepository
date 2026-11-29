# Step 6: TotalSegmentator add-ons

Part of the [segmentation plan](../segmentation-plan.md) (section 7; section 13, step 6).

| | |
|---|---|
| Depends on | step 2 (shared names, add-on lookup table), step 3 (the base label map the crop comes from) |
| Branch / PR base | from step 3's branch (or `main` once it is merged) |
| Unblocks | step 7 |
| Shipped code | ~180 lines, `src/segmentation/addons.py` (+ ~50-line RAM script in `tools/`, not shipped) |
| Runs on your machines | yes: RAM check on the Mac and the 32 GB laptops; a few scans on cream |

## Goal

Two optional add-ons, switched on per job: **kidney** (TotalSegmentator `kidney_cysts`) and **liver**
(TotalSegmentator `liver_vessels`). Each runs only around the organs NV-Segment-CT already found, and merges its
result into the base label map by a fixed rule. A failing add-on never fails the job.

## Decisions that apply (from the plan)

- **Always installed:** **TotalSegmentator 2.18.0** pinned as a normal dependency (moved out of the `addons`
  extra). Licences of `liver_vessels` and `kidney_cysts` checked by hand once (neither is marked commercial in
  2.18.0); no run-time check.
- **Weights downloaded at startup; models loaded on each call.**
- **Skipped when the organ is under 2 mL** (as the demo): liver for the liver add-on; either kidney for the kidney
  add-on.
- Run through `totalsegmentator.nnunet.nnUNet_predict_image` with **NV-Segment-CT's organs as the crop mask** and
  TotalSegmentator's own task settings. TotalSegmentator crops, runs and pastes back itself. No whole-body model,
  no patching.

  | Add-on | Task | Crop organs (TotalSegmentator names) | Margin | Other settings (from TotalSegmentator's task config) |
  |---|---|---|---|---|
  | liver | `liver_vessels`, task 8 | `liver` | 20 voxels | trainer `nnUNetTrainer`, no resampling, `3d_fullres`, fold 0 |
  | kidney | `kidney_cysts`, task 789 | `kidney_left`, `kidney_right`, `liver`, `spleen`, `colon` | 10 voxels | resample 1.5 mm, trainer `nnUNetTrainer_DASegOrd0_NoMirroring`, `3d_fullres`, fold 0 |

- The CT is converted from SimpleITK (LPS) to an **in-memory nibabel image (RAS)**; so is the crop mask.
- **Merge:** add-on voxels overwrite NV-Segment-CT only where the add-on finds a structure.
  - **Liver vessels → id 25** (`hepatic vessel`). NV-Segment-CT never outputs 25 in automatic mode, so this is the
    add-on alone. Reference (MSD hepatic vessel, 28 scans): Dice 0.664, NSD 0.812.
  - **Kidney cysts: add-on cysts only.** When the kidney add-on runs, NV-Segment-CT's cysts are first turned back
    into their kidney (116 → 14, 117 → 5); then the add-on's left cyst → 116, right cyst → 117. Demo eval: Dice
    0.513 vs 0.295 for the prototype's per-side rule.
  - When the kidney add-on is **off**, NV-Segment-CT's own cysts stay as they are.
- **Few worker processes** (TotalSegmentator's resampling and saving threads kept at 1) to keep RAM down on 16–32 GB
  machines. The prototype's add-on reported 23–27 GB median (an over-count summed across workers).
- **Device:** the same GPU as NV-Segment-CT; a failure on any GPU is retried once on the CPU (decided 2026-11-29:
  rescues CUDA out-of-memory and operations MPS / XPU lack; was XPU only).
- **A failing add-on never fails the job:** it is logged and the job returns NV-Segment-CT's result.

## Work, in stages

Each add-on is an `AddOn` class (step 2, settled 2026-11-27): `prepare(device)` at startup (6.1), `run(ct,
label_map)` returns the merged map or `None` when skipped (6.3–6.6), `describe()` for `run.json`. `run` raises on
failure; the pipeline catches it, logs it and marks the add-on failed (6.5), and times each add-on (6.7).

### 6.1 Startup

- Move `totalsegmentator==2.18.0` from the `addons` extra to the main dependencies (`pyproject.toml`, `uv.lock`,
  README install note). `torchvision` (pulled in by TotalSegmentator) is mapped to the same CUDA / XPU index as
  `torch`. On the Mac `.venv` grows to 2.0 GB; the two add-ons' weights are 473 MB.
- Set TotalSegmentator's home folder (open question 1) and download the weights for tasks 8 and 789 if missing
  (`download_pretrained_weights`). If the download fails (e.g. offline), `prepare` returns False and a job that asks
  for that add-on runs without it, recorded like a failed add-on.

### 6.2 Name mapping

- TotalSegmentator → shared names, used for the crop and the merge:
  `kidney_left` → `left kidney`, `kidney_right` → `right kidney`, `liver` → `liver`, `spleen` → `spleen`,
  `colon` → `colon`; `kidney_cyst_left` → `left kidney cyst`, `kidney_cyst_right` → `right kidney cyst`,
  `liver_vessels` → `hepatic vessel`.
- Crop organ lists and margins read from TotalSegmentator's own task config (`map_tasks_config.py`) where possible,
  so a TotalSegmentator upgrade can't silently diverge from it; resolved through the mapping above.

### 6.3 Crop mask and skip rule

- Binary mask of the crop organs from the base label map (by shared id).
- Skip the add-on when its main organ is under 2 mL in the base map (voxel count × voxel volume): the liver for the
  liver add-on; the kidney add-on runs when either kidney reaches 2 mL.

### 6.4 LPS → RAS, in memory

- Build a nibabel image for the CT and one for the mask from the SimpleITK arrays and geometry (axis order and the
  LPS → RAS sign flip of the first two axes).
- Convert the add-on's output back onto the SimpleITK grid the same way.

### 6.5 Run

- Call `nnUNet_predict_image` with: the CT image, the task id, trainer, model, fold, resampling from the table, the
  mask as `crop`, the margin as `crop_addon`, `nr_threads_resampling=1`, `nr_threads_saving=1`, the device, quiet.
  It returns the add-on's labels on the CT grid (it undoes its own crop).
- Any exception propagates out of `run`; the pipeline logs it, marks the add-on as failed in the job's record and
  continues with the base map.
- On a GPU (CUDA, XPU, MPS): on an exception, free the GPU cache and retry once on the CPU before giving up.

### 6.6 Merge

- Kidney: 116 → 14 and 117 → 5 in the base map; then add-on left cyst → 116, right cyst → 117 where the add-on > 0.
- Liver: add-on vessels → 25 where the add-on > 0; its tumour label (2) is dropped.
- If both add-ons run: kidney first, then liver (they touch different organs; a fixed order keeps results
  reproducible).

### 6.7 Timing and RAM

- Each add-on's time recorded as its own stage by the pipeline (`addon kidney`, `addon liver`).
- RAM script (`tools/addon_ram.py`): runs one add-on on one scan (after NV-Segment-CT in the same process, or alone
  from a saved label map) in a child process and records the **real** peak RAM of the whole process tree (shared
  memory counted once), the GPU peak and the fall in the system's available memory; samples written as they come,
  and the run stopped at a memory cap, so it is safe on a small machine.
- Before each add-on, the device's cached memory is freed (`Device.empty_cache`): NV-Segment-CT leaves ~11 GB
  cached, which the add-on doesn't need (on a Mac that is system RAM).

## Tests (`tests/segmentation/test_addons.py`)

**Fast (no TotalSegmentator weights; the predict call replaced by a stand-in):**

| Case | Expected |
|---|---|
| Crop mask | Exactly the crop organs' voxels, by shared id |
| LPS/RAS round trip | An asymmetric synthetic volume (different values in each corner, oblique direction) goes SimpleITK → nibabel → SimpleITK unchanged, voxel for voxel and in world position |
| Kidney merge | NV cysts 116 / 117 become 14 / 5; add-on cysts become 116 / 117; voxels the add-on doesn't mark are unchanged |
| Liver merge | Add-on vessels become 25; everything else unchanged |
| Both add-ons | Kidney then liver; result independent of the order the job lists them |
| Organ under 2 mL (or missing); one kidney at 2 mL | Add-on skipped, base map returned unchanged, skip recorded; runs with one kidney |
| Stand-in raises | Base map returned; failure recorded; no exception escapes |
| GPU failure | Retried on the CPU once (with a stand-in that fails on the first device); a CPU failure isn't retried |
| Name mapping | Every TotalSegmentator name used resolves to a shared id |

**Slow (opt-in, TotalSegmentator weights, a GPU):** a few scans on cream (e.g. 3 KiTS23, 3 MSD hepatic vessel):
compare with the references in `engine_evals/addon_labels/` (kidney: `kidney_cysts/addon_only/`; liver:
`liver_vessels/final/`, id 25 only) and report Dice and voxel agreement. An early warning, not a pass/fail gate
(the crop comes from NV-Segment-CT's masks, not the prototype's box, so small differences are expected; step 8 has
the real pass condition).

Result 2026-11-29 (cream, after NV-Segment-CT on the same scan): `kits23_case_00082` kidney Dice 0.747 vs the demo
(voxel agreement 99.9996%), `msd_hepatic_hepaticvessel_010` liver Dice 0.870 (99.980%).

## RAM check (on your machines)

Real peak RAM on the largest KiTS23 and MSD scans (by voxel count), each add-on, with workers kept at 1:

| Machine | Memory |
|---|---|
| Mac (M4) | 16 GB |
| Arc 140V | 32 GB |
| RTX 5060 laptop | 32 GB |

If a scan doesn't fit, stop and decide in the issue (e.g. CPU resampling settings, or a per-machine voxel limit for
add-ons).

**Reference on cream (2026-11-29, uncapped, RTX 6000):** the add-on's own peaks, with workers at 1:

| Scan (voxels) | Add-on | RAM, process tree | GPU peak | Add-on time |
|---|---|---|---|---|
| `kits23_case_00165` (192 M, largest KiTS) | kidney | 8.3–9.7 GB | 3.9 GB | 38–41 s |
| `kits23_case_00544` (142 M) | kidney | 6.9 GB | — | 32 s |
| `msd_hepatic_hepaticvessel_150` (46 M, largest MSD) | liver | 4.8–5.3 GB | 3.9 GB | 32–33 s |
| `kits23_case_00082` (34 M) | kidney | 4.0 GB | — | 19 s |
| `msd_hepatic_hepaticvessel_010` (13 M) | liver | 3.7 GB | — | 20 s |

Without freeing the cache, NV-Segment-CT's ~11 GB stayed held through the add-on; with it, ~1 GB (the model).
**Mac (M4, 16 GB, 2026-11-29, capped at 11 GB / 1 GB free, other apps open):**

| Run | Result | System memory used | Add-on time |
|---|---|---|---|
| liver, `msd_hepatic_hepaticvessel_010`, add-on alone | ok | 3.7 GB | 27 s |
| liver, `msd_hepatic_hepaticvessel_150` (largest MSD), alone | ok | 6.3 GB | 39 s |
| kidney, `kits23_case_00082`, alone | ok | 5.8 GB | 17 s |
| kidney, `kits23_case_00165` (largest KiTS23), alone | ok | 7.5 GB | 60 s |
| kidney, `kits23_case_00082`, engine then add-on in one process | ok (engine 87 s) | 8.4 GB | 23 s |
| liver, `msd_hepatic_hepaticvessel_010`, engine then add-on | stopped in NV-Segment-CT (9.1 GB MPS, 1 GB left of 9.0) | — | — |

The add-ons fit. The first run (engine then kidney add-on, before freeing the cache and before sizing MPS from the
system's free RAM) ran the machine out of memory. What's left is NV-Segment-CT's own ~9 GB on a busy 16 GB Mac
(mostly the float32 score buffer: 117 classes × one row of windows); it is step 8's to measure and reduce, not the
add-ons'. Arc 140V and RTX 5060 laptop (32 GB): not run yet.

## Out of scope

- Head and neck (dropped), lesion clicks and NV-Segment-CT's own tumour classes (future add-on).
- The form fields that switch the add-ons on (step 7).
- Scoring against the full datasets (step 8).

## Open questions (settle in the issue)

1. ~~Where TotalSegmentator's weights live~~ Settled 2026-11-27: the server sets `TOTALSEG_HOME_DIR` to
   `$HOLO_DATA_DIR/totalsegmentator` (one data root, step 0).
2. ~~"Tiny" threshold~~ Settled 2026-11-29: 2 mL, as the demo (`MIN_ML`): liver ≥ 2 mL for the liver add-on, either
   kidney ≥ 2 mL for the kidney add-on. Same scans run as in the demo, so step 8 compares like for like.
3. ~~Liver tumours from the liver add-on~~ Settled 2026-11-29: `liver_vessels`' tumour label (2) is dropped;
   vessels only. Same as the demo, which dropped it too and scored vessels only.
4. ~~Add-on requested but the extra isn't installed~~ Settled 2026-11-29: TotalSegmentator is always installed (a
   normal dependency, ~65 packages), so the case doesn't arise. Installing on request was rejected (minutes of
   downloads inside a request; changes the running server's environment).

## Done when

- Fast tests pass; slow test run on cream with results in the issue.
- RAM check done on the three machines.
- Open questions 1–4 settled and recorded in the plan (section 7).
- PR merged.
