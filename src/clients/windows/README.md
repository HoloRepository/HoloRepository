# HoloRepository for Windows

Prototype of the **HoloRepository 2027** Windows client: a native WinUI 3 application, packaged as MSIX, for examining volumetric imaging and finding organs with the HoloRepository server's segmentation models.

> **Research prototype.** Not a medical device and not for diagnostic use. The repository contains no patient data; the app ships with a synthetic chest CT.

![Viewer with organs found, MPR and 3D](docs/images/viewer.png)

## What the prototype does

| Area | In the app | Brief |
|---|---|---|
| Native Windows client | WinUI 3 (Windows App SDK 1.7), Mica, dark "reading room" and light themes, full-screen viewports, MSIX packaging | FR-01 |
| Study ingestion | Opens DICOM from folders (including DICOMDIR layouts), individual files, `.zip` archives, drag and drop, or the command line. See [DICOM support](#dicom-support). Also opens NIfTI scans (`.nii`, `.nii.gz`), re-oriented for viewing, and includes a synthetic chest CT | FR-03 |
| Viewing | Axial / coronal / sagittal MPR and a 3D view rendered on the GPU by the bundled [NiiVue](https://github.com/niivue/niivue) viewer (organ surfaces, shown and hidden one by one), with CPU volume compositing and MIP as alternatives. Any of the four views can be made full screen | FR-02, FR-04 |
| Finding organs | *Find organs* sends the scan to the HoloRepository server with the `nv-segment-ct` model and any optional add-ons (kidney cysts, the heart chambers and blood vessels, and other structures such as brain regions and the larynx; each group all at once or one by one), then shows the returned segmentation as colour on every slice and as 3D surfaces. While the server works, a progress bar shows how far along the scan is, the time left and the scans ahead of it, from the server's estimate. An offline demo is used until you connect to the server | FR-10 |
| Organ list | Grouped as in the server's own viewer (Internal Organs, Blood Vessels, Bones, Muscles, Nervous System, Other Structures), with Vertebrae, Ribs, Lung Lobes and a Heart split into chambers as groups of their own inside those, and each organ's volume as the server measured it. A group's checkbox shows or hides all of it; expand it for its subgroups and single organs. Each organ and each group has an opacity slider for 3D (a group reads *Mixed* once its organs differ). In 3D, hovering over an organ shows its name and clicking it finds it in the list | FR-10 |
| Server page | The scans already on the server, opened in the Viewer with their organs without running the model again, renamed or deleted from their ⋯ menu, plus the connection and a *Start server* / *Stop server* for a server on this computer | FR-10 |
| Compute daemon | All imaging work goes through `IComputeDaemonClient`. The prototype runs it in-process, detects CUDA / Intel GPU / ARM64 hardware, and renders on the CPU | FR-03, FR-04, FR-08 |

The interface is written for clinicians. Engineering details (compute status, server address, HU and window readouts) are hidden until **Settings › Advanced › Show technical details** is turned on.

Not yet implemented: GPU kernels (CUDA, OpenVINO/oneAPI), translations, and the macOS and mobile clients. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for where each of these plugs in.

![Studies](docs/images/studies.png)

## DICOM support

| | Supported |
|---|---|
| Sources | Folders (searched recursively, so DICOMDIR layouts work), one or more files, `.zip` archives, drag and drop onto the Studies page, and `HoloRepository.exe <folder or files>` |
| Series | Every series found is listed; when there are several, the user chooses one. Slices are ordered along the slice normal using ImagePositionPatient / ImageOrientationPatient |
| Transfer syntaxes | Uncompressed (implicit/explicit VR), RLE, JPEG baseline/extended/lossless, JPEG-LS and JPEG 2000, through the native `fo-dicom.Codecs` package (Windows x64 and ARM64) |
| Pixel data | 8/16/32-bit, signed or unsigned, any BitsStored (unused bits are masked), RescaleSlope/Intercept, and MONOCHROME1 (inverted for display) |
| Multi-frame | Enhanced CT/MR (per-frame position, orientation, pixel measures and rescale from the functional groups) and legacy multi-frame |
| Clean-up | Scout or localiser images of a different size or orientation are left out, and repeated positions (for example other phases) are reduced to the first, each with a message to the user. Non-image objects (DICOMDIR, structured reports) are skipped |
| Display | Opens with the window stored in the header; CT without one uses a lung window, and other modalities (MR, X-ray) get a window computed from the image |
| Not yet | Colour images (ultrasound, photographs) are listed but cannot be opened |

## HoloRepository server integration

The client talks to the HoloRepository FastAPI server in [`src/server`](../../server) using its API contract v0.1.0 (`src/server/API contract.md`):

1. **Server › HoloRepository server › Connect**: checks that a HoloRepository server answers at the configured address (`GET /openapi.json`). The server has no accounts, so there is nothing to sign in to.
2. **Viewer › Find organs**: a NIfTI scan is sent as its own file (`file_type` `nifti`); any other series is zipped as DICOM (the original files when there are some). It is uploaded with the model and any ticked add-ons, one `addons` field each (`POST /new-job`). The heart chambers, coronary and abdominal arteries, venous sinuses and brain regions need a TotalSegmentator licence on the server; without one it leaves them out of the result, and the API doesn't say so. For a server the app starts (**Start server**), set `HOLO_TOTALSEG_LICENSE` for your Windows user, not in a terminal, then open the app again: see [Licensed add-ons](../../server/README.md#licensed-add-ons-optional) in the server README. The dialog reads which add-ons the server accepts from `GET /openapi.json` and greys out the rest, since an older server refuses the whole scan (422) if it is asked for one it doesn't know. A series over the server's usual upload limits (50,000 files, 16 GB unpacked, 8 GB to send) is refused before it is zipped or sent. A file the server can't read (400), or a scan or upload too large for it (413), is reported in plain words.
3. The app polls `GET /job-status` until the job is `done`, filling the progress bar from the job's `eta_seconds` (the time waited against the time left; it never goes back when the estimate grows) and showing `queue_position` while the scan waits behind others.
4. It finds the job's record with `GET /records` and downloads its files with `GET /files/{id}`. File types the app does not know are ignored, as the contract asks.
   - `nifti_segmented`: the label map, coloured onto the slices. It is downloaded gzipped, about 50 times smaller.
   - `mz3`, the `textured` mesh: the organ surfaces in 3D. The server puts every organ in one file; the app splits it back into one surface per organ (`ServerMeshSplitter`), so organs can be shown and hidden one by one without meshing the scan again here. The older `coloured` mesh is ignored.
   - `mesh_parts`: which part of the mesh is which organ. An organ the mesh has no part for, and every organ of a record without this file, is meshed here.
   - `label_table`: each structure's name, volume in mL and tissue. The tissue gives its colour and its group in the organ list (`ServerTissues`, `StructureGroups`). Each volume's tooltip says whether it came from the server or was counted here. Records from before December 2026 may not say the tissue: it is then read from the mesh, and without that the organs take the app's own colours and are listed under Other Structures.
5. The label map is resampled onto the open series through patient coordinates, and the `.mz3` mesh is converted from RAS (NiiVue convention) into the series' space.
6. The **Server** page lists the server's records that hold a scan (`GET /records`, files of type `nifti`). Opening one downloads the scan and its results (`GET /files/{id}`) and shows them in the Viewer, without running the model again. A scan's ⋯ menu renames it (`PATCH /records/{id}`, 1 to 100 characters; the list shows the name in place of "Scan 77e7605e") or deletes it with everything found on it, after asking (`DELETE /records/{id}`). Both change the server for everyone who uses it. The server refuses to delete a scan while its job is running or a file of it is open (409), and the app says to try again; a server from before these routes answers 404 "Not Found" (told apart by the error's `code`: the server's own is `record_not_found` for a scan that's gone), and the app says it needs updating.

![Server page with the scans on the server](docs/images/server.png)

The server address is on the **Server** page, shown with **Settings › Advanced › Show technical details** (default `http://127.0.0.1:8000/`). Until you connect, *Find organs* uses an offline demo based on simple CT thresholds. It is clearly labelled as a demo and is not a trained model.

**Server on this computer:** choose the server under **Server › Server on this computer › Server folder**: the app finds HoloRepository server folders under your user folders and selects the first one when none is set, and **Browse…** picks one elsewhere (a checkout's root works too). The folder is (`src/server` in a HoloRepository checkout, set up once with `uv sync`, plus `--extra cuda` or `--extra xpu` for a GPU). **Start server** then starts it in the background (no terminal or window) and connects to it; **Stop server** stops it, and so does closing the app. It is never started automatically. It runs `uv run --no-sync fastapi run src/holo/main.py`, so the installed packages (including a GPU build of PyTorch) are used as they are; the server's console output goes to `%LOCALAPPDATA%\HoloRepository\logs\server-console.log`. A server started some other way is used and left running.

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

The core library has 189 unit tests, with over 90% line coverage. They cover:

- DICOM reading (compressed syntaxes, Enhanced multi-frame, ZIP archives, scouts), NIfTI reading and opening, MPR geometry and rendering
- one- and two-finger touch gestures
- grouping the server's structures for the organ list, and each structure's tissue colour
- MZ3 meshes, surface extraction, and splitting the server's mesh per organ by its table of parts
- the server API client, run against an in-memory fake of the contract: uploads (DICOM and NIfTI), the job progress estimate, listing, opening, renaming and deleting the server's scans, the label table's names, volumes and tissues, the gzipped label map, error codes, upload limits, and ignoring unknown file types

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

1. **Studies**: choose *Open sample chest CT*, *Open scan folder…* or *Open scan files…* (DICOM files, `.zip` archives, or a NIfTI `.nii` / `.nii.gz` file), or drag a scan onto the page. If several series are found, pick the one to open.
2. **Server**: connect to the server, or start one on this computer. The *Scans* list shows the scans already on it, newest first; click one to open it in the Viewer with the organs found on it. Its ⋯ menu renames or deletes it on the server.
3. **Viewer**: use the mouse wheel to change slice and right-drag for brightness and contrast. Drag the 3D view to rotate it. By touch (a touch screen, or hand tracking such as MotionInput set to send Windows touch points), drag one finger to rotate the 3D view or change slice, pinch to zoom in 3D, drag two fingers on a slice for brightness and contrast, and tap an organ in 3D to find it in the list. Use the corner button on any view (or double-click the 3D view) for full screen, and press Esc to return.
4. **Find organs**: optionally tick extra detail (kidney cysts, liver vessels; server only), then *Start*. With the server, a progress bar shows how far along the scan is and the time left. Structures appear in colour on the slices and in 3D, and the side panel lists them in body groups. Untick a group (for example *Ribcage*) to hide all of it, or expand it to show and hide single organs; each shows its volume. Hover over an organ in 3D to see its name, click it to find it in the list, and use the sliders to make single organs or whole groups see-through.

![3D view in full screen](docs/images/fullscreen-3d.png)

## Repository layout

```
src/HoloRepository.Core/        UI-independent library (net8.0)
  Imaging/                      Volume, patient frame, DICOM/NIfTI/MZ3, phantom, MPR, ray caster, mesh renderer
  Daemon/                       IComputeDaemonClient, in-process implementation, hardware probe
  Segmentation/                 HoloRepository API client, server and offline-demo segmentation, job progress,
                                organ groups, mesh splitting, server tissues
src/HoloRepository.App/         WinUI 3 client (single-project MSIX)
  Pages/                        Studies, Viewer, Server, Settings
  Controls/                     SliceViewport, VolumeViewport
  Services/                     Composition root, settings, the local server, NiiVue host, window helpers
  NiiVue/                       Bundled NiiVue, the page that drives it (holo-niivue.js) and tissue textures
tests/HoloRepository.Core.Tests xUnit tests
scripts/                        MSIX packaging and test certificate
docs/                           Architecture notes and screenshots
```

## NiiVue

The Viewer's 3D view uses [NiiVue](https://github.com/niivue/niivue) 0.69.0 by default (**3D · detailed (NiiVue)**). It runs inside the app in WebView2 (WebGL 2), so rendering happens on the GPU. NiiVue is bundled in `src/HoloRepository.App/NiiVue/` (BSD-2-Clause, see `LICENSE-niivue.txt`), so it works offline and fetches nothing from the internet. If NiiVue cannot start on a computer, the view switches to the built-in CPU renderer.

The Viewer follows the server's own viewer (`src/server/src/holo/viewer.py`):

- **Layout:** **3D** (the default) fills the Viewer with the 3D view; **Slices** splits it into axial, coronal, sagittal and 3D views.
- **What is shown in 3D:** the scan (in the bone window) until organs are found; then the organ surfaces only, which include the bones. NiiVue ray-casts a loaded scan on every frame even when it is transparent, so that pass is skipped while surfaces are shown. Hiding every organ shows the scan again.
- **View panel:** **Labels** sets how strongly organs are coloured on the slices (0.5 to start) and **Mesh** how solid the surfaces are in 3D (1 to start), as the server viewer's sliders do. Each organ's and group's own slider in the organ list applies on top of **Mesh** (`holo.setOrganOpacity`).
- **Textures / Colours:** with a server that sends the textured mesh, organs are drawn with the server viewer's tissue textures (bundled in `NiiVue/textures`, made by the team in Blender); **Colours** shows the flat organ colours instead.
- **If the 3D view stops** (for example when the graphics card runs out of shared memory), it reloads itself; after a second stop within two minutes the built-in 3D view is used instead.
- **Colours and lighting:** each organ takes the tissue colour from the server's mesh, so the organ list, the slices and 3D match the server's viewer, and surfaces use its soft lighting shader.
- **Organ under the cursor:** moving over a slice shows the organ there (with position and HU when technical details are on). In 3D the organ's name shows in the top-right corner: as in the server's viewer, the page draws the visible organs into an off-screen 1×1 picture at the cursor, and an organ below 50% opacity is looked through to a more solid one behind it. A click (not a drag) does the same and the app highlights that organ's row, opens its group and scrolls to it.
- **Showing and hiding organs** changes visibility on the GPU (`holo.setHidden`); nothing is written or loaded again. Each scan and result is loaded into NiiVue once.
- **Files:** the app writes the scan as NIfTI and each organ surface as `.mz3` (RAS millimetres, NiiVue's world space) to a scene folder under `%LOCALAPPDATA%\HoloRepository\niivue`, answers NiiVue's requests for `https://holo.niivue/` from that folder only, and deletes each scene as soon as a newer one replaces it. A label map is only sent when a result has no surfaces: NiiVue 0.69 draws a label overlay as a solid block over a mostly transparent scan.
- **Known NiiVue behaviour:** NiiVue re-uploads the loaded scan for every mesh it adds, so the page loads the meshes before the scan (about 5 s instead of over a minute for 70 organs).

On the KiTS23 test scan (512 × 512 × 129, 72 organ surfaces, 3.4 M triangles) on an Intel Arc 140V, the 3D view turns at about 60 frames per second.

## Privacy

- Scans are processed on this computer. A scan leaves the machine only when you choose *Find organs*; it is then sent to the HoloRepository server you connected to. Opening a scan from the **Server** page downloads it from that server.
- The app has no telemetry. Settings live in `%LOCALAPPDATA%\HoloRepository\settings.json`, and unexpected errors are logged to `%LOCALAPPDATA%\HoloRepository\logs\app.log`.
