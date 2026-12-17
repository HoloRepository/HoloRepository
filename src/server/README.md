# HoloRepository server

FastAPI server that takes a DICOM (zipped) or NIfTI upload, segments it with a selected model, and returns downloadable results, including an `.mz3` mesh for viewing in NiiVue.

- [Setup](#setup)
  - [Licensed add-ons (optional)](#licensed-add-ons-optional)
- [Run](#run)
- [Jobs](#jobs)
- [Settings and limits](#settings-and-limits)
- [Tests](#tests)
- [Label clean-up](#label-clean-up)
- [Mesh textures](#mesh-textures)
- [API contract](#api-contract)

## Setup

Requires [uv](https://docs.astral.sh/uv/) (Python 3.14 is installed automatically). Pick the command for your machine:

| Machine | Command |
|---|---|
| Mac (Apple silicon, macOS 15+) | `uv sync` |
| NVIDIA GPU (driver 580+) | `uv sync --extra cuda` |
| Intel Arc GPU | `uv sync --extra xpu` |

Always repeat the same extra, or uv swaps torch back to the CPU build.

Disk: about 2 GB for `.venv` on a Mac (more with `cuda` / `xpu`), plus 2 GB of model files downloaded on first start (NV-Segment-CT and the free TotalSegmentator add-ons, 237 MB each; each licensed add-on adds its own once a licence is set).

### Licensed add-ons (optional)

Five add-ons (`coronary_arteries`, `abdominal_arteries`, `venous_sinuses`, `heart_chambers`, `brain_regions`; see [Jobs](#jobs)) use TotalSegmentator models that need a licence number. Everything else works without one. Without a licence these five are left out of every result: `run.json` lists them under `addons.unavailable`, and nothing is downloaded for them.

1. Get your own licence: TotalSegmentator's is [free for non-commercial use](https://backend.totalsegmentator.com/license-academic/); commercial use needs the author's permission. The number looks like `aca_` followed by 14 characters. It is personal and for your own internal use: don't commit it, paste it into an issue or share it, and don't set it on someone else's machine. Someone you share this code with needs their own.
2. Set `HOLO_TOTALSEG_LICENSE` in the same terminal, then start the server ([Run](#run)):

   ```sh
   export HOLO_TOTALSEG_LICENSE=aca_XXXXXXXXXXXXXX     # macOS, Linux
   ```

   ```powershell
   $env:HOLO_TOTALSEG_LICENSE = "aca_XXXXXXXXXXXXXX"  # Windows PowerShell
   ```

   When the Windows app starts the server (**Start server** on its Server page), the server gets the app's environment, not a terminal's: set the variable for your Windows user (**Edit environment variables for your account**, or `setx HOLO_TOTALSEG_LICENSE aca_XXXXXXXXXXXXXX` in a terminal), then open the app again.
3. At startup the server saves the number in `totalsegmentator/config.json` in the data folder (readable by you only) and downloads the five add-ons' models: four of about 240 MB, since `venous_sinuses` and `brain_regions` share one.

You only need the variable once. The saved number stays after you unset it, and a model that has been downloaded isn't checked against the licence again.

**Check it worked:** in `logs/server.log`, the `Ready in … s` line at startup lists the add-ons the server loaded; the five should be among them. If they aren't:
- The number isn't in the right form: the log says `HOLO_TOTALSEG_LICENSE ignored: not a TotalSegmentator licence number`, and nothing is saved.
- The licence server rejected the number, or the download failed: the log says `add-on unavailable: weights download failed`, with the error. Jobs list these add-ons under `addons.unavailable` in `run.json`.

**Remove it:** unset the variable and delete `totalsegmentator/config.json` in the data folder. Models already downloaded stay in `totalsegmentator/nnunet/` and keep working until you delete them too.

## Run

```sh
MALLOC_ARENA_MAX=2 uv run fastapi run src/holo/main.py     # `fastapi dev` restarts on every code change (and reloads the model)
```

`MALLOC_ARENA_MAX=2` keeps a Linux server's RAM from growing job after job (see [Settings and limits](#settings-and-limits)). macOS ignores it, so the same command works there. On Windows, leave it out: PowerShell doesn't take this form, and Windows doesn't need it.

Then open <http://127.0.0.1:8000/docs> to browse every endpoint and model, or <http://127.0.0.1:8000/> for a viewer: upload a scan (a NIfTI's slices show from the browser's copy while it uploads and segments), wait for the job, then look at the mesh in 3D or the label map over the CT's slices (NiiVue, loaded from a CDN). The Organs sidebar finds organs by name and hides or fades them, one at a time or by group. While it is open, clicking an organ in 3D selects it there. Finished jobs from earlier runs are listed there too; ✎ renames one and 🗑 deletes it (after asking).

The server answers requests straight away and loads the model in the background: the log says `Ready in … s` when it can run jobs (about 10 s on an M4; the first start also downloads 1.3 GB of model files). Uploads sent meanwhile wait in the queue. If loading fails (e.g. no internet for the first download), the jobs waiting fail with the reason and the next upload tries again.

Data (model files, logs, jobs) lives in `HOLO_DATA_DIR`, by default the per-user app-data folder (`~/Library/Application Support/HoloRepository` on macOS, `%LOCALAPPDATA%\HoloRepository` on Windows). The log is `logs/server.log` there.

## Jobs

`POST /new-job` reads and checks the CT before returning a job id, then segments it in the background, one job at a time:

```sh
curl -F file=@scan.nii.gz -F file_type=nifti -F addons=kidney -F addons=liver http://127.0.0.1:8000/new-job
```

- `file_type`: `nifti`, or `dicom` for a ZIP of a DICOM folder. A file that isn't a readable CT gets `400`; a scan over the voxel limit `413` (`scan_too_large`), and an upload over an upload limit below `413` (`upload_too_large`).
  A DICOM ZIP may hold a whole study: the server uses one series, ranked by its first file's tags. Localisers, non-CT series and series under 20 slices rank last; then original over derived (reformats, MIPs), axial over other planes, a soft-tissue kernel over a bone or lung one, slice thickness closest to 1.5 mm (the model's grid), the most files, the lowest series UID. A series that can't be used (over the voxel limit, more than 3 slices missing in a row, slices at the same position) gives way to the next; if none can, the reply gives the top series' reason. The series used (description, number, thickness, kernel) is kept in the job's `run.json`, as `series`.
  Slices are put on a regular grid: a gantry tilt, or any sideways offset between slices, is straightened (each slice shifted back in its own plane, as dcm2niix does, onto a grid grown to keep every slice's pixels) and up to 3 missing or unevenly spaced slices in a row are filled in by linear interpolation at the series' usual spacing; either is said in `run.json`'s `warnings`. Multi-frame (Enhanced CT) files, one file holding every slice, are read with each frame placed by its own position.
- `addons` (optional, repeat for each): TotalSegmentator models run after NV-Segment-CT, each adding structures to the label map. Skipped when its organ isn't in the scan (under 2 mL); a failed add-on doesn't fail the job.
- Swagger UI (`/docs`) sends several list items as one comma-separated value, which is rejected; use `curl` to request several add-ons.

| Add-on | Adds | Runs when the scan has | Licence |
|---|---|---|---|
| `kidney` | left and right kidney cysts | a kidney | free |
| `liver` | hepatic vessels | the liver | free |
| `lung_vessels` | lung arteries, lung veins | a lung lobe | free |
| `neck_vessels` | left and right internal carotid arteries and internal jugular veins | a cervical vertebra | free |
| `coronary_arteries` | coronary arteries | the heart | TotalSegmentator licence |
| `abdominal_arteries` | celiac trunk, superior mesenteric artery, renal arteries | a kidney | TotalSegmentator licence |
| `venous_sinuses` | the brain's venous sinuses | the brain | TotalSegmentator licence |
| `heart_chambers` | myocardium, left and right atria and ventricles (parts of the heart), pulmonary artery | the heart | TotalSegmentator licence |
| `brain_regions` | 15 brain regions: lobes, cerebellum, brainstem, ventricles, deep nuclei and others (parts of the brain) | the brain | TotalSegmentator licence |
| `larynx` | larynx air, thyroid and cricoid cartilage, hyoid; zygomatic arches and styloid processes (parts of the skull) | a cervical vertebra | free |
| `airway_wall` | the bronchi's wall (the trachea's stays trachea) | a lung lobe | free |
| `head_glands` | eyes and lenses, optic nerves, parotid and submandibular glands, pharynx, nasal cavities, auditory canals, soft and hard palate | the skull | free |

Each vessel add-on keeps only its model's vessels; the lung and neck models' other structures are the `airway_wall` and `larynx` add-ons, and the brain model's regions `brain_regions`. Add-ons of one model share its run: with both ticked, the second takes only its merge. Every add-on leaves out its pieces under 0.05 mL (specks, about 100 per scan from the lung model), except kidney cysts. The last five add-ons write only over their organ (the chambers inside the heart) and empty space, so no neighbouring organ loses voxels to them; the base heart beyond the chambers (where the two models' outlines differ) joins the nearest chamber or the pulmonary artery within 10 mm (further away, a stray scrap, it goes), so no plain heart is left. The brain beyond the `brain_regions` add-on's regions joins the nearest region the same way, unless the regions cover under half of the brain: then the brain is kept beside them; a structure that is part of an organ is listed with it as its `parent` in `labels.json`. In the viewer they are under **Circulatory system add-ons** (Cardiac anatomy, the heart chambers add-on, and every vessel add-on) and **Other structure add-ons**, two dropdowns: each one's box ticks all its add-ons, and opening it picks single ones. In the organ list, the heart's parts are one **Heart** group, like the lung lobes: its box shows or hides them all.

The add-ons marked *TotalSegmentator licence* need a licence number to download their models; see [Licensed add-ons](#licensed-add-ons-optional) to set one up. Without one they are reported as unavailable (`run.json`, `addons.unavailable`).

Each job writes to `jobs/<id>/` in the data folder:

| File | Contents |
|---|---|
| `ct.nii` | the CT as read (Int16 HU, original grid) |
| `labels.nii` | uint16 label map on exactly the CT's grid, 0 = background |
| `labels.nii.gz` | the same, gzipped (lossless): sent instead to clients that accept gzip, about 50 times smaller |
| `labels.json` | `{"<id>": {"name", "parent", "ml", "tissue"}}` for every id present (`parent`: e.g. a kidney cyst's kidney; `ml`: its volume in mL; `tissue`: what the viewer groups it by, e.g. `artery`, `bone`, `brain`, `other`); listed in `/records` as `label_table` |
| `mesh-textured.mz3` | every label resampled to a 1 mm grid, blurred (1.5 mm, more on thick slices) and meshed separately (marching cubes, Taubin smoothing), then merged, in RAS mm like the NIfTIs. Vessels and nerves are blurred 0.75 mm and keep every voxel, so thin branches stay joined. Not written when there are no labels. Each vertex carries its tissue (`src/holo/processing/texturing.py`) and its light, so a viewer draws both the textured and the coloured style from this one file. Results from before December 2026 also have `mesh-coloured.mz3` (the same geometry in flat colours), or only that |
| `mesh-parts.json` | which label each range of the mesh's vertices and faces belongs to, so a viewer can show or hide single structures; listed in `/records` as `mesh_parts` |
| `run.json` | status, versions, model settings, add-on outcomes, label clean-up, `warnings` (a result that may be incomplete: the height check skipped, a major organ missing though the scan covers it), time and memory per stage (an add-on whose model ran beside others also has `alone_seconds`: what it takes alone, which the time estimates learn); on failure the error and traceback |

Job statuses are stored in `run.json`. On startup, the server marks any previously queued or running jobs as failed.

While a job waits or runs, `GET /job-status` also gives `queue_position` and `eta_seconds` (`src/holo/jobs/eta.py`). The estimate scales the scan's size in model windows by per-device rates. These start from defaults for the device type and are updated from every job that finishes on this machine. While inference runs, the time left comes from the job's own pace. The learned rates are kept in `learned.json` in the data folder, per device, so estimates carry over restarts; delete it to start from the defaults again.

## Settings and limits

| Variable | Default | Meaning |
|---|---|---|
| `HOLO_DATA_DIR` | per-user app-data folder | models, logs, jobs |
| `HOLO_LOG_LEVEL` | `INFO` | `debug` for more detail |
| `HOLO_MAX_VOXELS` | `200000000` | largest scan a job takes; larger uploads get `413` |
| `HOLO_MAX_UPLOAD_MB` | `8192` | largest upload as sent; refused while it arrives, before it fills the disk |
| `HOLO_MAX_EXTRACTED_MB` | `16384` | largest a ZIP's contents, or a `.nii.gz` image, may be once unpacked |
| `HOLO_MAX_ZIP_FILES` | `50000` | most files a DICOM ZIP may hold |
| `HOLO_JOB_LIMIT_WITHOUT_ESTIMATE_MIN` | `120` | time limit for a job with no estimate (see below) |
| `HOLO_TOTALSEG_LICENSE` | unset | your TotalSegmentator licence number, for the licensed add-ons (see [Licensed add-ons](#licensed-add-ons-optional)) |

The voxel limit is a memory guard: 200 M is just above the largest scan tested (512 × 512 × 734 = 192.4 M voxels, which ran within 8 GB of GPU memory). Raise or lower it per machine with the variable; to change the default, edit `MAX_VOXELS` in `src/holo/settings.py` and this table. Every `HOLO_` variable is read in that file. The upload limits are disk guards: one series is under 0.5 GB unpacked (200 M voxels of 2-byte pixels), but a whole study exported in one ZIP (several contrast phases at 0.6 mm, reformats) can pass 2 GB and 10,000 files, and the server picks one series from it. They stop a runaway upload or a ZIP bomb, which unpacks to terabytes, without refusing real studies. A new limit should follow the same pattern (a `HOLO_` variable, a default with its reason here, and `413`).

Each job has a time limit: 3 × its own estimate (from this machine's learned speeds), at least 10 minutes. A job with no estimate yet (a device type with no measured speeds before its first job, or a scan whose size couldn't be worked out) gets `HOLO_JOB_LIMIT_WITHOUT_ESTIMATE_MIN`, long enough for a large scan on a slow CPU. A job past its limit is marked failed (`error`, saying so) and the next job starts. Python can't stop the stuck job's thread: it stops itself at its next stage and writes nothing more, but until then it may hold device memory, so the next job can run short of it; restart the server if jobs keep failing this way.

On Linux the server keeps RAM from growing job after job: glibc's malloc gives each thread that allocates at once its own memory pool and keeps what is freed in it, so a server with several threads per job (add-ons run at once, meshing) held 28.6 GB after 50 jobs on cream. The server caps the pools at 2 when it starts (`src/holo/memory.py`): 16–18 GB after the same 50 jobs (two runs), at the same speed. Setting `MALLOC_ARENA_MAX=2` where the server starts does better still (12.9 GB), since it applies before Python starts; the server then leaves it as set. macOS and Windows have their own allocators and are left alone.

## Tests

Run them through `uv run`, which uses this folder's `.venv` whatever environment is activated.

```sh
uv run pytest            # fast tests
uv run pytest -m slow    # slow tests only: use the real model files; the add-on ones also need HOLO_TEST_SCANS
uv run python tools/smoke.py   # GPU check for this machine, writes smoke-report.json
```

The add-on slow tests run on two public CTs, kept out of the repo for size: set `HOLO_TEST_SCANS` to a folder holding `kits23_case_00082.nii.gz` (KiTS23) and `msd_hepatic_hepaticvessel_010.nii.gz` (MSD Task08). They're skipped without it.

## Label clean-up

NV-Segment-CT labels the release's 117 structures and, in the same pass, the airway: the bronchi, laid over background and lung voxels. Before saving, `src/holo/segmentation/postprocess.py` cleans the label map in five steps:

1. Pieces lying more than 2 vertebrae above or below where their structure belongs (6 for a structure's largest piece, so a real organ out of place stays), e.g. "skull" on a hand by the thigh, take the model's second-best label there when it scores it as present (a "femur" piece at the shoulder becomes the humerus), else background.
2. Stray pieces of single-piece organs are dropped.
3. Pieces of the limb-girdle bones and glutei whose centre lies more than 40 mm on the other side of the spine take the other side's label, unless both arms (or legs) lie on one side.
4. A lung lobe's piece (not its largest) lying inside another lobe, which is at least half of all that touches it, takes that lobe's label: where the model is unsure at a fissure, a stretch of one lobe would otherwise float inside the next.
5. Pieces more than 100 mm from the rest of their structure are dropped (not single-piece organs, costal cartilages, colon, airway or add-on labels, which really come in pieces).

Heights and the midline are measured from the scan's own vertebrae, once per job, so the slices and the mesh agree; a vertebra label out of order (a stray "C5" in an abdomen scan) is left out. The height check is skipped when fewer than 3 vertebrae in order are visible. `run.json` records what was dropped (`height_check`) and adds a warning when the check was skipped. The ranges in `heights.json` are learned from whole-body reference labels; the humeri and scapulae, which move with the arms, are bounded below only, and the femurs' lower end is open. To rebuild them, point the tool at a folder whose `library.json` declares them (the TotalSegmentator test split):

```sh
uv run python tools/learn_heights.py <folder> --workers 8
```

## Mesh textures

The textured mesh style draws a colour, normal and surface (wetness, cavity, height) map per tissue from `src/holo/viewer_textures/`. They are procedural materials in `tools/bake_textures.py`; to change a look, edit its recipe and rebuild them all (or name tissues) with [Blender](https://www.blender.org/download/) 4.2+ on the `PATH` or in `$BLENDER`:

```sh
uv run python tools/make_textures.py --sheet textures.png   # about 30 s; the sheet previews every colour map
```

## API contract

`API contract.md` and `openapi.json` are generated from the code. Don't edit them by hand: change the endpoints in `src/holo/main.py` or the models in `src/holo/models.py` (docstrings and `Field(description=...)` become the contract text), then regenerate:

```sh
uv run python scripts/generate_contract.py
```

`openapi.json` can be fed to an OpenAPI client generator to produce typed client code for each platform.
