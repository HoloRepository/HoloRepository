# Step 7: wire into `POST /new-job`

Part of the [segmentation plan](../segmentation-plan.md) (sections 2, 3, 8, 11; section 13, step 7).

| | |
|---|---|
| Depends on | steps 1, 2, 3, 5, 6 merged |
| Branch / PR base | from `main` once the others are merged |
| Unblocks | step 8 (benchmark through `pipeline.py`); meshing can start consuming `labels.nii` |
| Shipped code | ~250 lines: `src/segmentation/pipeline.py`, `src/segmentation/runner.py`, changes in `src/main.py` and `src/models.py` |
| Runs on your machines | no; tests use a stand-in engine. One manual end-to-end upload on the Mac at the end |

## Goal

A client can upload a CT to `POST /new-job` with the add-on toggles, get a job id straight away (or a 400 for a bad
upload), poll the job's status, and find `labels.nii` + `labels.json` on disk for meshing when it is done.

## Decisions that apply (from the plan)

**API (section 2):**
- `model` names the base model only: `nv-segment-ct`. The `ts-specialist-*` values are removed here, together with
  the add-on form fields (decided 2026-11-27, step 2 open question 4); drop step 2's lookup-test exception for them.
- New boolean form fields **`kidney_addon`** and **`liver_addon`**, default `false`.
- Bad uploads return **400 from the request itself**: the CT is unzipped and read before the job id is returned. A
  scan over the voxel limit returns **413** (plan section 9, "Limits").
- Regenerate `API contract.md` and `openapi.json` (`uv run python scripts/generate_contract.py`); tell the client
  team.

**Pipeline (section 3):** upload → standard CT (also written as `ct.nii`) → NV-Segment-CT → add-ons if toggled →
post-processing → `labels.nii` (uint16, CT grid) + `labels.json` → handed to meshing.

**Handover to meshing (section 8, agreed with the meshing teammate):**
- `labels.nii` (or `.nii.gz` at level 1): uint16 label map, 0 = background, on exactly the grid of the job's
  `ct.nii`. Written with SimpleITK; nibabel's `image.affine` gives RAS millimetres directly (what `meshing.py`
  already uses).
- `labels.json`: `{"<id>": {"name": "...", "parent": <id or null>}}` for every id present.
- Ids come from the shared list and don't change between models. Colours, display names, grouping belong to meshing.

**Runtime (section 11):**
- Engines loaded **once at startup**, single server process, warmed up, **in the background**: requests are answered
  and jobs queued while the engine loads (decided 2026-11-29).
- **Temporary runner:** one worker thread, a queue, job status in memory. Jobs are lost on restart. Documented as
  "replace with a real queue and storage".
- Job status `in_queue` → `in_progress` → `done` / `error` with a message.
- Each job logs the time of every stage (upload reading, preprocessing, inference, mapping back, add-ons,
  post-processing, writing) and a run record (package versions, model revision, device, precision, settings),
  written next to the outputs as **`run.json`**.

**Memory guard (plan section 9, "Limits"):** `HOLO_MAX_VOXELS`, default 200,000,000 (just above the largest scan
tested, 192.4 M); over it → 413 with the scan's voxel count and the limit.

**Documented gap:** `/new-job` is `async def`, so reading the upload blocks the event loop; not fixed here.

## Work, in stages

### 7.1 Startup

- FastAPI lifespan: start the runner's worker thread and return at once, so the server answers requests while it
  loads.
- The worker first chooses the device, downloads missing weights (step 0), loads every engine in `ENGINES` and warms
  it up, and prepares the add-ons (step 6's startup); then it takes jobs. Jobs queued meanwhile wait `in_queue`.
- If loading fails (decided 2026-11-29): the reason is logged and the jobs waiting end `error` with it. The next
  job makes the worker try loading again before running it; no restart, no retry loop.
- Log the startup time (load and warm-up), to check the 10–20 s estimate.

### 7.2 `POST /new-job`

1. Form fields: `file`, `file_type`, `model` (default `nv-segment-ct`), `kidney_addon`, `liver_addon`.
2. `read_upload` (step 1). `UploadError` → **400** with its message.
3. Voxel count over `HOLO_MAX_VOXELS` → **413** with the voxel count and the limit in the message.
4. Add-on requested but unavailable → as step 6 question 4 decided.
5. New job id; create the job's folder; status `in_queue`; put the job (CT in memory, model, add-on flags) on
   the queue.
6. Return `Job(id)`.

### 7.3 `runner.py`

- One worker thread taking jobs from a queue, one at a time (the GPU runs one job).
- In-memory `job id → JobStatus`; status `in_progress` when picked up, `done` or `error` at the end.
- Any exception in a job → `error` with a short message for the client; full traceback in the log and `run.json`.
- Lost on restart (documented).

### 7.4 `pipeline.py`: one job end to end

1. Write `ct.nii` (step 1's `write_ct`).
2. `segment(ct, timer)` with the engine from `ENGINES[model]` (the job's shared stage timer).
3. Add-ons from `ADDONS` for each toggle (step 6); a failed add-on is recorded, the job continues.
4. `remove_stray_pieces` (step 5).
5. Write `labels.nii` on the CT grid and `labels.json` (`table_for` the ids present, step 2).
6. Run meshing on `labels.nii` (the meshing teammate's entry point); a meshing failure fails the job.
7. Write `run.json`: versions (Python, torch, MONAI, SimpleITK, TotalSegmentator if used), model revision, device,
   precision, overlap, label choice, resampling dtype, streaming, add-ons requested / run / skipped / failed,
   stage times (meshing included), peak GPU memory and RAM, voxel count.
8. Return; the runner sets `done`.

`pipeline.py` is also what step 8 calls directly (without HTTP).

### 7.5 API contract

- Update `models.py` / `main.py` docstrings and field descriptions (the contract is generated from them), regenerate
  `API contract.md` and `openapi.json`, and send the client team the change: two new form fields, `model` values
  reduced, 400 and 413 responses documented.

## Tests (`tests/segmentation/test_new_job.py`, fast)

FastAPI's test client, a stand-in engine (returns a fixed label map), stand-in add-ons, a temporary jobs folder. No
auth (removed for good, 2026-11-29).

| Case | Expected |
|---|---|
| Valid NIfTI upload | 200 with a job id; runner status goes `in_queue` → `in_progress` → `done` (after a stand-in meshing step); `ct.nii`, `labels.nii`, `labels.json`, `run.json` exist |
| Valid DICOM ZIP | Same |
| Each bad upload from step 1 (corrupt ZIP, MR modality, 2D NIfTI, path escape, `mz3` as `file_type`, …) | 400 with the message; no job created |
| Over the voxel limit (limit lowered in the test) | 413 with the count and the limit; no job created |
| Engine raises | Status `error` with a short message; `run.json` records the error |
| Add-on toggles | Reach the pipeline; a failing stand-in add-on still ends `done`, recorded in `run.json` |
| `labels.nii` | Same size, spacing, origin, direction as `ct.nii`; uint16 |
| `labels.json` | Exactly the ids present in `labels.nii`, with names and parents |
| `run.json` | Has every field listed in 7.4 |
| Meshing raises | Status `error`; `labels.nii` still written |
| Two jobs queued | Run one after the other; both `done` |
| Job sent while the engine loads (stand-in engine that waits) | 200 at once; stays `in_queue` until loaded, then `done` |
| Engine fails to load, then loads | Queued jobs end `error` with the reason; the server still answers; the next job loads it and ends `done` |
| Contract | `API contract.md` and `openapi.json` regenerated and committed |

## Manual check

On the Mac, with the real engine: start the server, upload one real CT through `/docs` with both add-ons on, poll
until `done`, open `labels.nii` over `ct.nii` in a viewer (e.g. NiiVue) and check they line up.

## Out of scope

- Meshing and MZ3 (teammate); `/records` and `/files/{file_id}` (whoever owns storage).
- Real queue and persistent storage, out-of-memory handling beyond the voxel limit, moving the upload read off the
  event loop (documented gaps).

## Open questions (settle in the issue)

1. ~~Where job folders live~~ Settled 2026-11-27: `$HOLO_DATA_DIR/jobs/<job id>/` (one data root, step 0). Tell
   whoever builds `/records` and `/files`, since they read from there.
2. **When a job is `done`:** settled 2026-11-29: only after meshing has also finished; `pipeline.py` calls meshing.
3. **Who owns `/job-status`:** settled 2026-11-29: not wired here (whoever owns the rest of the job endpoints); the
   tests read the runner's status directly.
4. **Voxel limit default:** settled 2026-11-29: from step 3's measurements: 200,000,000, just above the largest scan
   tested (192.4 M voxels, within the 8 GB cap). Revisit with step 8.
5. **400 vs 413:** settled 2026-11-29: 413 for anything over a limit, 400 for other bad uploads. Limits documented
   in plan section 9, "Limits".

## Done when

- Tests pass; manual check done.
- Contract regenerated; client team told.
- PR merged; step 8 can run through `pipeline.py`.
