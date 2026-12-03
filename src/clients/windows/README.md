# HoloRepository for Windows

Prototype of the **HoloRepository 2027** Windows client: a native WinUI 3 application, packaged as MSIX, for examining volumetric imaging, finding organs with the HoloRepository server's segmentation models, running multidisciplinary team (MDT) consultations with shared spatial markup, and producing clinical and patient-facing notes.

> **Research prototype.** Not a medical device and not for diagnostic use. The repository contains no patient data; the app ships with a synthetic chest CT.

![Viewer with organs found, MPR, 3D and markup](docs/images/viewer.png)

## What the prototype does

| Area | In the app | Brief |
|---|---|---|
| Native Windows client | WinUI 3 (Windows App SDK 1.7), Mica, dark "reading room" and light themes, pop-out viewer windows, full-screen viewports, MSIX packaging | FR-01 |
| Study ingestion | Opens DICOM from folders (including DICOMDIR layouts), individual files, `.zip` archives, drag and drop, or the command line. See [DICOM support](#dicom-support). Also includes a synthetic chest CT, and NIfTI images can be read and re-oriented | FR-03 |
| Viewing | Axial / coronal / sagittal MPR with tissue presets, crosshair sync and a 3D view rendered on the GPU by the bundled [NiiVue](https://github.com/niivue/niivue) viewer (organ surfaces, shown and hidden one by one), with CPU volume compositing and MIP as alternatives. Any of the four views can be made full screen | FR-02, FR-04 |
| Finding organs | *Find organs* sends the scan to the HoloRepository server with the `nv-segment-ct` model and any optional add-ons (kidney cysts, liver vessels), then shows the returned segmentation as colour on every slice and as 3D surfaces, with per-structure volumes and show/hide. An offline demo is used until you connect to the server | FR-10 |
| Spatial markup | Pins, measurements (mm) and notes stored in patient coordinates, shown on every plane and in 3D | FR-06 |
| Consultation | Webex integration point with simulated participants, viewport and markup sync, and consultation capture (ClinicAVT stand-in) | FR-05, FR-06 |
| Clinical notes | Structured MDT note plus a plain-language patient summary with a measured reading age (target ≤ 9), SNOMED CT grounding, NICE guideline links, and Markdown export | FR-07, FR-09 |
| Compute daemon | All imaging work goes through `IComputeDaemonClient`. The prototype runs it in-process, detects CUDA / Intel GPU / ARM64 hardware, and renders on the CPU | FR-03, FR-04, FR-08 |

The interface is written for clinicians. Engineering details (compute status, server address, latency figures, simulation controls, HU and window readouts) are hidden until **Settings › Advanced › Show technical details** is turned on.

Simulated or not yet implemented: GPU kernels (CUDA, OpenVINO/oneAPI), the Webex SDK, Granite 4.1 and ClinicAVT models, the MCP server, translations, and the macOS and mobile clients. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for where each of these plugs in.

| Studies | Consultation | Clinical notes |
|---|---|---|
| ![Studies](docs/images/studies.png) | ![Consultation](docs/images/consultation.png) | ![Notes](docs/images/notes.png) |

## DICOM support

| | Supported |
|---|---|
| Sources | Folders (searched recursively, so DICOMDIR layouts work), one or more files, `.zip` archives, drag and drop onto the Studies page, and `HoloRepository.exe <folder or files>` |
| Series | Every series found is listed; when there are several, the user chooses one. Slices are ordered along the slice normal using ImagePositionPatient / ImageOrientationPatient |
| Transfer syntaxes | Uncompressed (implicit/explicit VR), RLE, JPEG baseline/extended/lossless, JPEG-LS and JPEG 2000, through the native `fo-dicom.Codecs` package (Windows x64 and ARM64) |
| Pixel data | 8/16/32-bit, signed or unsigned, any BitsStored (unused bits are masked), RescaleSlope/Intercept, and MONOCHROME1 (inverted for display) |
| Multi-frame | Enhanced CT/MR (per-frame position, orientation, pixel measures and rescale from the functional groups) and legacy multi-frame |
| Clean-up | Scout or localiser images of a different size or orientation are left out, and repeated positions (for example other phases) are reduced to the first, each with a message to the user. Non-image objects (DICOMDIR, structured reports) are skipped |
| Display | Opens with the window stored in the header; CT without one uses the lung preset, and other modalities (MR, X-ray) get a window computed from the image |
| Not yet | Colour images (ultrasound, photographs) are listed but cannot be opened |

## HoloRepository server integration

The client talks to the HoloRepository FastAPI server in [`src/server`](../../server) (developed on the `server-init` branch) using its API contract v0.1.0:

1. **Settings › HoloRepository server › Connect**: checks that a HoloRepository server answers at the configured address (`GET /openapi.json`). The server has no accounts, so there is nothing to sign in to.
2. **Viewer › Find organs**: the series is zipped as DICOM (the original folder when there is one) and uploaded with the model and any ticked add-ons, one `addons` field each (`POST /new-job`). A file the server can't read (400) or a scan too large for it (413) is reported in plain words.
3. The app polls `GET /job-status` until the job is `done`, finds the new record with `GET /records`, and downloads its `nifti_segmented` file and the `coloured` `mz3` mesh (`GET /files/{id}`). Organ names come from the server's label table, bundled in the app as `ServerLabels.json`. The server's mesh holds every organ in one file; the app splits it back into one surface per organ (`ServerMeshSplitter`), so organs can be shown and hidden one by one without meshing the scan again on this computer.
4. The label map is resampled onto the open series through patient coordinates, and the `.mz3` mesh is converted from RAS (NiiVue convention) into the series' space.

The server address is under **Settings › Advanced** (default `http://127.0.0.1:8000/`). Until you connect, *Find organs* uses an offline demo based on simple CT thresholds. It is clearly labelled as a demo and is not a trained model.

**Server on this computer:** choose the server under **Settings › Server on this computer › Server folder**: the app finds HoloRepository server folders under your user folders and selects the first one when none is set, and **Browse…** picks one elsewhere (a checkout's root works too). The folder is (`src/server` in a HoloRepository checkout, set up once with `uv sync`, plus `--extra cuda` or `--extra xpu` for a GPU). **Settings › Start server** then starts it in the background (no terminal or window) and connects to it; **Stop server** stops it, and so does closing the app. It is never started automatically. It runs `uv run --no-sync fastapi run src/holo/main.py`, so the installed packages (including a GPU build of PyTorch) are used as they are; the server's console output goes to `%LOCALAPPDATA%\HoloRepository\logs\server-console.log`. A server started some other way is used and left running.

## Getting started

### Prerequisites

- Windows 10 1809 (build 17763) or later, x64 or ARM64
- [.NET 8 SDK](https://dotnet.microsoft.com/download/dotnet/8.0)
- Optional: Visual Studio 2022 with the *WinUI application development* workload, for XAML tooling and debugging

### Build and run

The Windows client lives in `src/clients/windows` of the HoloRepository repository; run these commands from that folder.

```powershell
dotnet build HoloRepository.Windows.sln
dotnet run --project src/HoloRepository.App -p:Platform=x64
```

Day-to-day builds run **unpackaged**, so no certificate or Developer Mode is needed. In Visual Studio, pick the `HoloRepository (Unpackaged)` launch profile.

> The app uses Windows App SDK 1.7. Version 1.6 could crash at startup when run from a very deep folder (for example inside `OneDrive\Documents\...`).

### Test

```powershell
dotnet test tests/HoloRepository.Core.Tests --collect:"XPlat Code Coverage"
```

The core library has 109 unit tests, with over 90% line coverage. They cover:

- DICOM reading (compressed syntaxes, Enhanced multi-frame, ZIP archives, scouts), NIfTI reading, MPR geometry and rendering
- MZ3 meshes and surface extraction
- the server API client, run against an in-memory fake of the contract
- markup sync, terminology and readability

CI fails if coverage drops below 80%.

### Package as MSIX

```powershell
# Unsigned package
./scripts/Build-Msix.ps1

# Signed with a throwaway development certificate (writes files only; nothing is added to a certificate store)
./scripts/New-TestSigningCertificate.ps1 -OutDir artifacts/signing -Password dev
./scripts/Build-Msix.ps1 -CertificatePath artifacts/signing/HoloRepository-test.pfx -CertificatePassword dev
```

To install a test-signed package on a machine, trust the certificate once from an elevated PowerShell, then install:

```powershell
Import-Certificate -FilePath artifacts/signing/HoloRepository-test.cer -CertStoreLocation Cert:\LocalMachine\TrustedPeople
Add-AppxPackage artifacts/msix/HoloRepository.App_0.1.0.0_x64.msix
```

Pushes and pull requests that touch `src/clients/windows/` run the [Windows client workflow](../../../.github/workflows/windows-client.yml), which tests, enforces coverage and uploads a signed x64 MSIX together with its `.cer` as a build artifact.

## Trying it out

1. **Studies**: choose *Open sample chest CT*, *Open scan folder…* or *Open DICOM files…* (which also accepts `.zip` archives), or drag a scan onto the page. If several series are found, pick the one to open.
2. **Viewer**: use the mouse wheel to change slice and right-drag for brightness and contrast. Pick **Pin**, **Measure** or **Note** and click a slice. Drag the 3D view to rotate it. Use the corner button on any view (or double-click the 3D view) for full screen, and press Esc to return. *New window* opens a second viewer that shares the same markup.
3. **Find organs**: optionally tick extra detail (kidney cysts, liver vessels; server only), then *Start*. Structures appear in colour on the slices and in 3D, and the side panel lists each one with its volume and a show/hide checkbox.
4. **Consultation**: *Start consultation*, then press **Capture** to replay a sample MDT discussion. With technical details on, *Simulate colleague pin* and *Simulate colleague viewport* show remote markup and viewport sync.
5. **Clinical notes**: generates the MDT note and the patient summary from the transcript and the markup. Use *Export Markdown…* to save them.

![3D view in full screen](docs/images/fullscreen-3d.png)

## Repository layout

```
src/HoloRepository.Core/        UI-independent library (net8.0)
  Imaging/                      Volume, patient frame, DICOM/NIfTI/MZ3, phantom, MPR, ray caster, mesh renderer
  Daemon/                       IComputeDaemonClient, in-process implementation, hardware probe
  Segmentation/                 HoloRepository API client, server and offline-demo segmentation
  Markup/                       Annotations, annotation store, collaboration hub
  Notes/                        Transcript, terminology grounding, readability, note generation
src/HoloRepository.App/         WinUI 3 client (single-project MSIX)
  Pages/                        Studies, Viewer, Consultation, Notes, Settings
  Controls/                     SliceViewport, VolumeViewport
  Services/                     Composition root, settings, window helpers
tests/HoloRepository.Core.Tests xUnit tests
scripts/                        MSIX packaging and test certificate
docs/                           Architecture notes and screenshots
```

## NiiVue

The Viewer's 3D view uses [NiiVue](https://github.com/niivue/niivue) 0.69.0 by default (**3D · detailed (NiiVue)**). It runs inside the app in WebView2 (WebGL 2), so rendering happens on the GPU. NiiVue is bundled in `src/HoloRepository.App/NiiVue/` (BSD-2-Clause, see `LICENSE-niivue.txt`), so it works offline and fetches nothing from the internet. If NiiVue cannot start on a computer, the view switches to the built-in CPU renderer.

The Viewer follows the server's own viewer (`src/server/src/holo/viewer.py`):

- **Layout:** **3D** (the default) fills the Viewer with the 3D view; **Slices** splits it into axial, coronal, sagittal and 3D views. Pin, Measure and Note draw on the slices, so choosing one switches to Slices.
- **What is shown in 3D:** the scan (in the bone window) until organs are found; then the organ surfaces only, which include the bones. NiiVue ray-casts a loaded scan on every frame even when it is transparent, so that pass is skipped while surfaces are shown. Turning **Show organs** off, or hiding every organ, shows the scan again.
- **View panel:** **Labels** sets how strongly organs are coloured on the slices (0.5 to start) and **Mesh** how solid the surfaces are in 3D (1 to start), as the server viewer's sliders do.
- **Textures / Colours:** with a server that sends the textured mesh, organs are drawn with the server viewer's tissue textures (bundled in `NiiVue/textures`, made by the team in Blender); **Colours** shows the flat organ colours instead.
- **If the 3D view stops** (for example when the graphics card runs out of shared memory), it reloads itself; after a second stop within two minutes the built-in 3D view is used instead.
- **Colours and lighting:** each organ takes the tissue colour from the server's mesh, so the organ list, the slices and 3D match the server's viewer, and surfaces use its soft lighting shader.
- **Organ under the cursor:** moving over a slice shows the organ there (with position and HU when technical details are on).
- **Showing and hiding organs** changes visibility on the GPU (`holo.setHidden`); nothing is written or loaded again. Each scan and result is loaded into NiiVue once.
- **Files:** the app writes the scan as NIfTI and each organ surface as `.mz3` (RAS millimetres, NiiVue's world space) to a scene folder under `%LOCALAPPDATA%\HoloRepository\niivue`, answers NiiVue's requests for `https://holo.niivue/` from that folder only, and deletes each scene as soon as a newer one replaces it. A label map is only sent when a result has no surfaces: NiiVue 0.69 draws a label overlay as a solid block over a mostly transparent scan.
- **Known NiiVue behaviour:** NiiVue re-uploads the loaded scan for every mesh it adds, so the page loads the meshes before the scan (about 5 s instead of over a minute for 70 organs).

On the KiTS23 test scan (512 × 512 × 129, 72 organ surfaces, 3.4 M triangles) on an Intel Arc 140V, the 3D view turns at about 60 frames per second.

## Privacy

- Scans and transcripts are processed on this computer. A scan leaves the machine only when a signed-in user chooses *Find organs*; it is then sent to the configured HoloRepository server.
- The app has no telemetry. Settings live in `%LOCALAPPDATA%\HoloRepository\settings.json`, and unexpected errors are logged to `%LOCALAPPDATA%\HoloRepository\logs\app.log`.
- The SNOMED CT table is a small illustrative subset. Verify codes in the [NHS SNOMED CT browser](https://termbrowser.nhs.uk/) before relying on them.
