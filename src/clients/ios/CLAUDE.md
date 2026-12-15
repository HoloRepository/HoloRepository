# HoloRepository iOS app

Native iOS client for HoloRepository (UCL IXN). It shows the HoloRepository server's CT scans: a doctor browses, renames and deletes the server's scans and views them in a 5-view viewer; a patient opens their own scan by scanning the doctor's QR code and sees a simple guided 3D view. `docs/APP_PLAN.md` is the plan; `README.md` covers building and running.

## Two roles, no accounts
- The first screen is a **role picker** (Doctor / Patient). It is a demo choice, not sign-in: the server has no accounts. The role is saved on the phone; Settings › "Switch view" goes back to the picker.
- **Doctor tabs:** Scans (the server's records) · Scan QR · Video Meeting · Reports · Settings.
- **Patient tabs:** My scans (scans opened on this phone) · Scan QR · Reports · Settings.
- Video Meeting and Reports aren't built: each tab shows `ComingSoonView` (a title, an icon and a plain sentence, no sample content). Replace it when the feature has real data behind it.
- `RootView` picks the tabs from `AppState.role`.

## Data rule
**Don't invent data.** Everything shown comes from the server (`HoloServerAPI`) or from what the user did on this phone (opened scans, pins, measurements, settings). There is no mock data, no sample studies and no placeholder drawing. If a feature needs data the server doesn't have (patients, reports, appointments, accounts), stop and ask.

## Server
- The HoloRepository server is in `src/server`; its API is `src/server/API contract.md` (generated from the code; don't edit it). The app reads (`GET /records`, `GET /files/{id}`) and, for the doctor, renames and deletes records (`PATCH` and `DELETE /records/{id}`). No uploads or segmentation (`POST /new-job` is for the desktop apps and the server's page), no authentication.
- A record's files: `nifti` (the CT), `nifti_segmented` (label map, sent gzipped; URLSession unpacks it), `label_table` (labels.json: `{"<value>": {"name", "parent", "ml", "tissue"}}`, the server's names, volumes and tissues), `mesh_parts` (`[{"label", "first_vertex", "vertex_count", "first_face", "face_count"}]`: each structure's ranges in the textured mesh) and an `mz3` mesh in the `textured` style (older results may also, or only, have a `coloured` one, which the app doesn't use: a record without a textured mesh can't be opened). A record may have a `name`; otherwise it's shown as "Scan <first 8 of id>".
- `Core/Services/HoloServerAPI.swift`: `API…` types copy the contract exactly and stay separate from the app's models; unknown file types decode as `.unknown`. `HoloServerClient` reads; `HoloServerSettings` keeps the address (default `http://127.0.0.1:8000` for the Simulator; a phone needs the Mac's network address and the server listening on the network); `ServerFileCache` downloads each file once into Caches/ServerFiles. Error replies carry a `code` (`APIErrorReply`): `record_not_found` and `file_not_found` mean the scan was deleted (`HoloServerError.scanDeleted`); `job_not_finished` and `file_in_use` that it's busy (`.scanInUse`, 409); a 404 without one means the address isn't a HoloRepository server (for `files/`, an older server's missing file; for `records/{id}`, a server older than rename and delete: `.serverNeedsUpdate`); 422 on a rename is `.invalidName`.
- **Rename and delete** (doctor): a Scans row's swipe actions and context menu, and Rename in the viewer's top bar. Names are trimmed and 1–100 characters as the server counts them (Unicode scalars: `APIRecord.validName`). Deleting asks first, then removes the scan's cached files (`ServerFileCache.removeFiles`, every file named "<server>-<record id>-…") and its pins and measurements (`ScanAnnotationsStore.removeAll`). A scan already deleted elsewhere leaves the list. My scans takes the server's current name when a scan opens (`OpenedScansStore.updateName`).
- **Server dot** (Scans): green when `GET /records` answers, orange when it doesn't, grey while checking; on load, when the address changes and every 30 s while the tab shows (a failed check keeps the list). Tap it for the address.
- The server sends every structure in one textured mesh. `ServerOrgans` cuts each one out with the record's `mesh_parts` (`SurfaceMesh.part`, in `MZ3.swift`) and names it from the `label_table`: its name, its volume (`ml`, shown as the server's viewer and the macOS app do: "1,520 mL", "4.2 mL", "< 0.1 mL") and its group. Groups follow the server's viewer, by tissue: `artery`/`vein` vessels, `bone`, `muscle`, `nerve`/`brain` nervous system, an organ's kind organs, `other` or unknown other structures; lesions (tumour, cancer, mass, cyst, lesion) are found by name first, because the server gives them `other` like the airway. A table without `tissue` (older jobs) uses the tissue baked into the mesh, as the server's viewer does. A record without `mesh_parts` (jobs meshed before it) is shown as the whole textured model. The label map is only for the slices.
- Each cut-out piece keeps its vertex colours (ambient light in red, the tissue in green: `ServerTissue`) and is listed in `ServerOrgans.texturedIDs`; each organ's colour (list and slices) is its tissue's average texture colour, as in the macOS app. Lesions are never textured: they stay `Theme.lesion`. Bump `ServerOrgans.version` when the cut or its output changes.
- `ServerScanLoader` gets a record ready for either viewer.

## QR codes and links
- A scan link is `holorepository://record/<id>?server=<address>`. `ScanLink.parse` is the only reader; it also takes http(s) links with `/record(s)/<id>` or `?record=`/`?id=`, and a bare id.
- Doctor: "Show QR to patient" in the viewer (`ShowQRSheet`). Both roles: the Scan QR tab (camera, or paste a link). The app also opens `holorepository://` links from outside (`onOpenURL` → `AppState.pendingLink` → `opensPendingScanLinks`).
- Opening a link finds the record on the link's server and uses that server for this scan only (`ImagingRoute.serverScan` and `OpenedScan` carry it). It never changes the saved address, so a QR code can't move the app to another server. A doctor's scan opens in the viewer; a patient's is saved to My scans (`OpenedScansStore`, on this phone) and opened.
- The target's Info settings (camera and local network usage descriptions, `NSAllowsLocalNetworking`, the `holorepository` URL type) are in Xcode. **Never hand-edit the Xcode project**; files in the folders are picked up automatically.

## Viewer
- The viewer is a web page (`Resources/Viewer/holo_viewer.html`, `holo_viewer.js`, NiiVue 0.69.0) in a `WKWebView`. Never rebuild it natively. It is the only copy: edit it there.
- Textured organs are drawn with the server viewer's tissue shader (`holo_tissue.js`, copied unchanged from the macOS app's `tissueShader.js`) and its textures (`Resources/Viewer/textures`, from `src/server/src/holo/viewer_textures`). When the server's look changes, copy both again. Until the textures load, or if they can't, the shader draws each tissue in its flat colour.
- Talk to it only through `ViewerBridge`. The full message list is at the top of `holo_viewer.js`. Swift → JS: `loadCase`, `setVisible`, `resetView`, `setOpacity`, `setStructureOpacity`, `loadSlices`, `setView`, `setSlicePosition`, `highlight`, `setTool`, `setMeasurements`, `setPins`, `goTo`, `setWindow`, `setLabelOpacity`, `setCamera`. Android shows this same page: keep old messages working when adding new ones. JS → Swift: `ready`, `tap`, `loaded`, `error`, `slicesLoaded`, `slicesError`, `slice`, `measured`, `pinTapped`.
- `ViewerSchemeHandler` serves the page and NiiVue from the bundle and downloaded files as `server/<name>` (`holo-viewer://app/…`). The page never uses the network.
- **Doctor (`ServerScanViewerView`):** one large view with Axial / Coronal / Sagittal / 3D / All (NiiVue multiplanar: the three slices and 3D in a grid; no slider, measuring or pins there). 3D shows the organs. The page never ray-casts the CT while meshes show (`drawImage3D` is skipped), and meshes aren't drawn on slices (`meshThicknessOn2D: 0`).
- **Display menu** (bottom bar): brightness and contrast presets for the slices (`WindowPreset`: soft tissue, lung, bone, brain, liver, the macOS app's values), Organ colours on or off (off: label map opacity 0), and Look from (`CameraSide`, the macOS app's angles; left and right are the patient's).
- **Structures sheet:** groups by tissue with parts inside them (`StructureGroupList`: Vertebrae top to bottom, Ribs, Lung lobes, Heart with 2+ parts), matched by name as the server's viewer does; the label table's `parent` only links a lesion to its organ. Tick boxes on groups and parts (a dash when some are shown); search by the start of any word ("rib", "left lung"), and Show these / Hide these act on what it found; isolate, find (highlight), show/hide; opacity per group (a slider, "Mixed" when its structures differ) and per structure (touch and hold, or VoiceOver actions). Tapping a structure in 3D opens the sheet at it (`ViewerBridge.tapCount`, `StudyViewerModel.focusedID`). The CT is downloaded the first time a 2D view is chosen, with progress; the label map is coloured over it (marked `intent_code = 1002`, or the background is tinted). Measure: drag on a slice. Pin: a numbered pin with a short note at the crosshair. Pins and measurements are saved per record on this phone (`ScanAnnotationsStore`, Application Support/ScanAnnotations) and never sent to the server.
- **Patient (`GuidedViewerView`):** 3D only, main organs first (bones and muscles hidden until "Show more"), a plain-language card, the name of the part tapped. No slices or clinician tools.
- CT only. Structure ids are the server's label names (e.g. `"right kidney"`); groups: lesions, organs, vessels, bones, muscles, nervous system, other structures. Lesions are always #FF2D95 (`Theme.lesion`), and nothing else uses that colour.

## Debug launch arguments
Xcode scheme arguments, or `xcrun simctl launch <device> uk.ac.ucl.holorepository <args>`:
- `-appRole doctor|patient` (skips the picker) and `-holoServerAddress <url>`: these preset saved settings, so they work in any build.
- Debug builds only: `-demoViewer server` (newest server scan), `-demoServerScans YES`, `-demoRename <name>` (renames the newest scan), `-demoDelete YES` (asks to delete it), `-demoView all`, `-demoWindow lung|bone|…`, `-demoColours NO`, `-demoCamera left|…`, `-demoFind <label>` (as tapping it in 3D), `-demoScanLink <link>` (as if opened from outside), `-demoOpenScan YES` (patient: open the newest saved scan), `-demoView axial|coronal|sagittal`, `-demoHighlight <label>`, `-demoMeasure YES` (draws one measurement), `-demoPin <note>`, `-demoAnnotations YES` (opens the pins list).

## Stack
- Swift, SwiftUI, iOS 17+, `@Observable`, `NavigationStack`. Default actor isolation is MainActor.
- iPhone only (no iPad layouts). No third-party packages unless asked.

## Folder structure
```
HoloRepository/
├── App/            HoloRepositoryApp (onOpenURL), AppState (role, server address, pending link), RootView
├── Core/
│   ├── Theme/      Theme.swift (colours, spacing, CardStyle)
│   ├── Models/     Structure, StudyModel (the viewer's structures), StructureList (groups' parts, search)
│   ├── Services/   HoloServerAPI, MZ3, ServerOrgans, ServerScanLoader, ScanLink,
│   │               OpenedScansStore, ScanAnnotationsStore
│   └── Viewer/     ViewerBridge, ModelWebView, ViewerSchemeHandler
├── Features/
│   ├── Auth/       RoleChoiceView
│   ├── Doctor/     DoctorTabView; Imaging/ (scan list, viewer, structures, pins and measurements sheets)
│   ├── Patient/    PatientTabView, PatientStyle; MyScans/ (list, guided viewer)
│   ├── QR/         scanner, Scan QR tab, Show QR sheet, link opening
│   └── Settings/   SettingsView (server address, switch view)
├── Components/     shared UI: ComingSoonView (unused leftovers: ScanThumbnail, ListCountHeader, ListSearchField)
└── Resources/      Assets.xcassets, Viewer/ (holo_viewer.html, .js, holo_tissue.js, NiiVue, textures/)
```
One view per file, named after the screen.

## Design
- Minimal native iOS: standard SwiftUI components, white space, no gradients or heavy shadows.
- Colours from `Theme.swift` only; never hard-code colours in views. Doctor accent `Theme.doctorAccent` (blue), patient `Theme.patientAccent` (teal), set with `.tint` on each role's tabs. Status colours only where they carry meaning. The viewer background is always dark (`Theme.viewerBackground`).
- Follow the phone's light/dark setting (except the viewer).
- Dynamic Type text styles only, regular and semibold. Patient screens use `.patientStyle()` (rounded, plain language). Numbers use `.monospacedDigit()`.
- `List(.insetGrouped)`, `.cardStyle()`, one `.borderedProminent` button per screen, `ContentUnavailableView` for empty and error states, SF Symbols.
- Spacing in steps of 8 (`Theme.Spacing`); radius 12 for buttons, 16 for cards; tap targets at least 44 pt.

## Accessibility
Every interactive element has an accessibility label. Support Dynamic Type without truncation, VoiceOver and WCAG AA contrast. Plain language on patient screens.

## Rules
- Never commit scan files (.nii, .nii.gz, DICOM, .mz3), signing files, credentials, `.DS_Store`, `xcuserdata/` or build output.
- Small, focused commits that build; messages start with the area (e.g. "Viewer: …").
- After changes, build for the iPhone Simulator and fix every error before committing.
