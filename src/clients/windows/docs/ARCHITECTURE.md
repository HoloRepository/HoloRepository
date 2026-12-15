# Architecture

The brief describes three layers: native clients, a local compute daemon, and a clinical agent and integration hub. This repository contains the **Windows client**. What the client needs from the compute daemon sits behind an interface in `HoloRepository.Core`, with an in-process implementation standing in for it, and organs are found by the HoloRepository server.

```mermaid
flowchart LR
    subgraph App["HoloRepository.App (WinUI 3, MSIX)"]
        Studies[Studies page]
        Viewer[Viewer page<br/>SliceViewport / VolumeViewport]
        Services[AppServices<br/>composition root]
    end

    subgraph Core["HoloRepository.Core (net8.0)"]
        Daemon[IComputeDaemonClient]
        Seg[ISegmentationService]
        Imaging[Imaging<br/>DICOM · NIfTI · MZ3 · MPR · ray caster · mesh renderer]
    end

    subgraph Today["Prototype implementations"]
        InProc[InProcessDaemonClient]
        Demo[DemoSegmentationService<br/>offline]
    end

    subgraph Server["HoloRepository server (FastAPI)"]
        Remote[RemoteSegmentationService<br/>HoloRepositoryApiClient]
        Models[nv-segment-ct + add-ons<br/>NIfTI labels + MZ3 meshes]
    end

    subgraph Later["Production targets"]
        RealDaemon[On-prem daemon<br/>gRPC / REST / WebSocket<br/>CUDA · OpenVINO · RTX Spark]
    end

    Studies & Viewer --> Services
    Services --> Daemon & Seg
    Daemon -.implemented by.-> InProc --> Imaging
    Seg -.connected.-> Remote --> Models
    Seg -.offline.-> Demo --> Imaging
    Daemon -.future.-> RealDaemon
```

## Key decisions

**UI and compute are separated by an interface (FR-03, NFR "clean API boundaries").**
Pages never touch voxel data directly. They ask `IComputeDaemonClient` for slices (`GetSliceAsync`) and renders (`RenderVolumeAsync`) by series id. A gRPC/REST client for the standalone daemon can therefore replace `InProcessDaemonClient` in `AppServices` without UI changes. `GetGeometry` exposes only what the client needs for coordinate conversion.

**CPU reference renderer.**
`VolumeRenderer` is an orthographic ray caster that supports MIP and front-to-back compositing. It is deliberately simple, so it can serve as the reference that GPU backends are tested against. `HardwareProbe` reports which accelerators are present so the daemon can choose a backend (FR-04, FR-08).

**Segmentation comes from the HoloRepository server (FR-10).**
`ISegmentationService` has two implementations. `RemoteSegmentationService` follows the server's API contract (`HoloRepositoryApiClient`):

1. Prepare the upload: a NIfTI scan's own file (`file_type` `nifti`), otherwise the series zipped as DICOM.
2. `POST /new-job` with the chosen `SegmentationModel`.
3. Poll `GET /job-status`. `JobProgress` turns the job's `eta_seconds` into the Viewer's progress bar: the time waited against the time left, held from going back when the server's estimate grows, and never full until the job is done.
4. Find the new record with `GET /records`.
5. Download the `nifti_segmented` and `mz3` files.

The Server page's *Scans* list is `GET /records` (the records holding a `nifti` scan). Opening one downloads that scan, then reads its labels and meshes the same way (`RemoteSegmentationService.OpenScanAsync`), so it opens with its organs without running the model again. Its ⋯ menu renames the record (`PATCH /records/{id}`, shown as `Record.name`) or deletes it (`DELETE /records/{id}`), through `RemoteSegmentationService.RenameScanAsync` and `DeleteScanAsync`.

The Viewer lists a result's structures in the same groups, subgroups and order as the server's own viewer (`organGroups` and `organSubgroups` in `viewer.py`): `StructureGroups` places each structure by its tissue (`ServerTissues`). Keep the two in step. A group can be hidden at once or opened to hide single organs. Names and volumes come from the record's `label_table` file when the server lists one (`HoloRepositoryApiClient.GetLabelTableAsync`, applied in `RemoteSegmentationService.BuildStructures`); `GetRecordsAsync` drops file types it does not know. In 3D, the NiiVue page (`NiiVue/holo-niivue.js`) picks the organ under the cursor with an off-screen 1×1 draw, shows its name on hover and posts `select:<label>` on a click, which the viewer turns into a highlighted, scrolled-to row; per-organ opacity goes the other way with `holo.setOrganOpacity`.

Touch in the NiiVue view is handled by `NiiVue/holo-touch.js` instead of NiiVue, whose own handling redraws for every movement and ignores movements under a pixel. It adds up the fingers' movement and draws once per screen refresh, easing towards it so that shaky hand tracking still turns smoothly. The slice views and the built-in 3D view use `TouchGesture` in the core library.

`DemoSegmentationService` is an offline stand-in that uses CT thresholds. Both return a `SegmentationResult` whose label map is aligned voxel-for-voxel with the open series. The Viewer tints slices with it, and `MeshRenderer` draws its surfaces over the volume render, blending up to four translucent layers per pixel so lungs do not hide what is inside them.

**Everything lines up through patient coordinates.**
Each `Volume` carries a `PatientFrame` (DICOM LPS origin and axis directions) taken from `ImagePositionPatient` and `ImageOrientationPatient`. NIfTI images (RAS affines) are resampled onto the series through that frame, and `.mz3` meshes from the server (RAS millimetres, as NiiVue expects) are converted with `PatientFrame.RasToLps` and `Volume.FromPatient`. NIfTI scans opened for viewing (`NiftiImage.LoadSeries`) are re-ordered into the same LPS axis order as DICOM, so anatomy is the right way up.

**Notes for the server team.**
- `JobStatus` does not say which record a job produced. The client compares `GET /records` before and after the job, which works for one user at a time. Returning a `record_id` with a finished job would make this exact.
- The server's mesh merges every label into one surface. When the label map has several structures, the client builds one coloured surface per label from the label map, and uses the server mesh directly only when there is a single structure.

## Threading

- Daemon calls run on the thread pool. Pages `await` them and update XAML on the UI thread.
- `AppServices` raises its events (open scan, segmentation, settings) on whichever thread made the change. UI handlers always marshal through `DispatcherQueue.TryEnqueue`.
- The Viewer drops stale slice responses using a version counter per plane. It also merges 3D render requests made while a render is already running into a single follow-up render.

## Extending the prototype

| To add | Implement | Register in |
|---|---|---|
| Remote compute daemon | `IComputeDaemonClient` (e.g. a gRPC client) | `AppServices.Daemon` |
| Another segmentation backend | `ISegmentationService` | `AppServices.Segmentation` |
| GPU rendering | A backend inside the daemon, selected via `PreferredBackend` | daemon |
