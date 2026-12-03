# HoloRepository iOS app

Native iOS client for HoloRepository 2027 (UCL IXN). Clinicians review 3D medical scans and AI-drafted reports; patients view their own approved scans and reports. The full feature plan is in `docs/APP_PLAN.md`: read it before building a feature.

## Current goal: December viewer
The team plan (confirmed 24 Nov 2026) sets mobile's December target to **viewing only**: the 3D viewer. Later mobile reporting and collaboration are undecided, not committed. Work comes from these issues:
- **MOB-01 / SYS-5:** agree what viewing covers, the supported devices and iOS versions, and sample versus live data.
- **MOB-02 / SYS-13:** the viewer itself (NiiVue in a web view).
- **MOB-03 / SYS-14:** showing the server's real mesh output (`.mz3`). Started: the doctor's Scans tab has "Scans from the server".
- **MOB-04 / SYS-15:** testing on the agreed devices and packaging the demo.

The role screens (sign-in, doctor and patient tabs, reports, tasks, MDT sessions, notes, appointments) are a **mock-data prototype waiting on scope**. Keep them building and working, but don't extend them; put new work into the viewer. Don't delete them or the mock data either: they're evidence for the later scope decision, and the shared mock data is also used by Android.

The shared AI/reporting (ClinicAVT, Granite 4.1, SNOMED-CT, NICE) and Webex/collaboration work runs on the on-premise server for every client, in January–February. It isn't built inside this app.

Everything else stays on **mock data**. The only network calls are the viewer's reads from the HoloRepository server (`GET /records`, `GET /files/{id}`); no uploads and no authentication.

**Do not build yet (later, or not committed):**
- Real authentication, MFA, biometric login, lockout, invitations by SMS or email
- Any other network calls (patients, reports and the rest stay behind `MockDataService`), and uploading scans from the app
- New reporting, task, MDT, notes or appointment features
- Live marker sync, Webex, AI transcription, SNOMED-CT or NICE lookups
- Notifications, family/caregiver access
- Sharing or exporting reports outside the app

If a task seems to need one of these, stop and ask.

## Stack
- Swift, SwiftUI, iOS 17+, `@Observable`, `NavigationStack`
- iPhone only for December (no iPad layouts yet)
- No third-party packages unless asked

## Folder structure
```
HoloRepository/
├── App/            HoloRepositoryApp, AppState (signed-in user + role), RootView
├── Core/
│   ├── Theme/      Theme.swift (colours, spacing, CardStyle, StatusBadge)
│   ├── Models/     User, Patient, Study, Structure, Report, Marker, Appointment
│   ├── Services/   MockDataService (December); DaemonService later, same interface
│   └── Viewer/     ViewerBridge, ModelWebView
├── Features/
│   ├── Auth/       role choice, sign-in, invitation, activation
│   ├── Doctor/     DoctorTabView + Home/, Patients/, Imaging/ ("Scans" tab), Meetings/, Reports/, Profile/
│   └── Patient/    PatientTabView + Home/, MyScans/, MyReports/, Appointments/, Profile/, Search/, ComingSoon/
├── Components/     shared UI: Card, StatusBadge, PatientBanner, EmptyState
└── Resources/      Assets.xcassets, MockData/ (JSON), Viewer/ (holo_viewer.html)
```
- New screens go in `Features/<Role>/<Tab>/`. One view per file, named after the screen.
- Shared mock data and the viewer bundle also live in `../shared/` for Android; keep copies in `Resources/` identical.
- After editing shared mock data, run scripts/sync-shared.sh.

## Roles and navigation
- Sign-in → role check → doctor or patient tabs (RootView decides).
- **Doctor tabs:** Home · Patients · Scans · Video Meeting · Reports. "Scans" is the Imaging feature (`Features/Doctor/Imaging/`). Video Meeting (`Features/Doctor/Meetings/`) lists the active and upcoming MDT sessions; each opens the MDT session detail (cases open the 3D viewer). Joining video is a "Video joining arrives in March" note until Webex is built.
- Doctor Home order: greeting and date (bell → notifications list, avatar → profile), Active MDT session, Pending tasks (filters: Not started · In progress · Urgent · Completed), Upcoming meetings. No recent activity or notification cards on Home.
- Tasks have a `status` (notStarted / inProgress / completed) and a separate `priority` (normal / urgent). The Urgent filter is priority across all statuses except completed. Tasks open existing screens: review scan / annotations → 3D viewer, approve report → report detail, MDT invitation / case preparation → MDT session detail. Notifications are not tasks.
- MDT session status (Live / Starting soon / Scheduled) is worked out from the start and end times.
- **Patient tabs:** Home · Reports · Scans · Messages · Profile. Appointments has no tab: it opens from Home (Quick access, the Upcoming appointment card) and from search.
- Patient Home order: header (bell, avatar), greeting, search bar, Quick access (Reports, Scans, Appointments / Messages, Family Access, AI Assistant), Your latest results, Upcoming appointment.
- Features not built yet (Messages, Family Access, AI Assistant, patient notifications) open the shared `ComingSoonView`.
- Profile/settings open from the avatar on each Home (on the patient app, the avatar switches to the Profile tab).
- Patients only ever see content marked as approved / authorised for patient access. Doctors see AI drafts and approved content.
- Patient identity is linked to a verified clinical record, not just an email.

## 3D viewer
The 3D model is the shared web viewer (`../shared/viewer/holo_viewer.html`) inside a `WKWebView`. Never rebuild 3D natively. Talk to it only through `ViewerBridge`:
- Swift → JS: `HoloViewer.loadCase(case)`, `HoloViewer.setVisible(ids)`, `HoloViewer.resetView()`, `HoloViewer.setOpacity(group, value)`
- JS → Swift: `{type: "ready"}`, `{type: "tap", id}`, `{type: "loaded", id, renderer}`, `{type: "error", message}`
- **NiiVue** (0.69.0, the same copy as the Windows client) draws `.mz3` surface meshes: a case's whole `mesh` (the server's coloured mesh, in its own colours), or one `mesh` per structure (a server scan split into organs). Mock studies have no meshes and get the placeholder drawing (`holo_viewer_placeholder.js`), as does a device without WebGL 2.
- The placeholder is always labelled as an example (`PlaceholderModelNote`, shown while `ViewerBridge.isShowingPlaceholder`), as the Windows client labels its offline demo: doctors see "Sample shapes, not this patient's scan", patients "This is an example picture, not your own scan." The label goes away by itself when a real mesh loads.
- The app makes no meshes itself: they come from the HoloRepository server.
- The page loads through `ViewerSchemeHandler` (`holo-viewer://app/…`): the page and NiiVue from the app bundle (flat, so viewer file names must be unique), and downloaded meshes as `server/<name>` from `ServerFileCache` (the app's caches folder). The page itself never uses the network.
- Tapping casts a ray through NiiVue's camera matrix in the page (`holo_viewer.js`) and names the structure hit. A server scan shown as one whole model (when its organs couldn't be separated) names nothing. Structures faded below half opacity are tapped through.
- Debug builds (Xcode scheme arguments, or `xcrun simctl launch <device> uk.ac.ucl.holorepository <args>`): `-demoViewer s-001` opens that mock study's viewer, `-demoViewer server` the newest server scan, `-demoServerScans YES` the server scan list. Each skips sign-in.
- **CT only.** The daemon segments CT with NVIDIA NV-Segment-CT. Every study is 3D-ready: no modality filter, no modality icons, no "no 3D model" state. Keep the `Modality` type (just `.ct`) so other modalities can be added later.
- Structure IDs are NV-Segment-CT label names exactly as the model outputs them (e.g. `"kidney mass"`, `"right kidney"`, `"left rib 9"`); `name` is the display name. Don't invent IDs for structures the model doesn't segment.
- Structure groups: lesions, organs, vessels, bones, muscles. Lesions are always #FF2D95 (`Theme.lesion`) and nothing else uses that colour.
- On a phone the model fills the screen; structures, markers and notes open in a bottom sheet (`.presentationDetents([.medium, .large])`).
- Doctor viewer has a "Patient view" button that switches to the simple patient view on the same phone.
- Markers ("tap model → marker → comment") are saved on the device in December, with a "Share with patient" toggle.

### The team's server and other clients
- The HoloRepository server is in `src/server`. Its API is `src/server/API contract.md` (generated from the code, so don't edit it). You upload a CT, poll the job, then download the record's files, including one `.mz3` mesh holding every organ, in a `coloured` or `textured` style. The server has no accounts, and nothing for patients, users, reports or MDT sessions.
- Organ names come from the server's `src/server/src/holo/segmentation/labels.json`.
- Windows (`src/clients/windows`), the server's own test viewer and the macOS branches all show those meshes with NiiVue in a web view, as iOS does. The server sends every organ in one mesh with no label per vertex, so the app splits it back into organs, as the Windows client does:
  - `Core/Services/ServerMeshSplitter.swift` ports Windows' `ServerMeshSplitter` (keep the two in step), with a small MZ3 reader/writer and a NIfTI-1 label-map reader (memory-mapped). Each label's mesh is a contiguous vertex block in increasing label order; blocks are matched to labels by voting in the label map (`nifti_segmented`), and labels that can't be matched confidently are left out.
  - `Core/Services/ServerOrgans.swift` turns the pieces into `Structure`s: id = the label name from the bundled copy of the server's `labels.json` (`Resources/Server/server_labels.json`, refresh it when the server's changes), group from the name (lesions first), the server's colour (lesions #FF2D95), volume from the voxel count. Each piece is cached as `<record>-organ-<label>.mz3` with a `<record>-organs.json` manifest, so a scan is split once.
  - The viewer gets one `mesh` per structure, so the usual Structures sheet, show/hide, opacity and tap-to-name work. If a record has no label map or nothing matches, it shows the whole mesh instead.
  - If the server ever sends one mesh per organ (or a label per vertex), drop the splitter.
- **iOS server code** is in `Core/Services/HoloServerAPI.swift`: `API…` types copy the contract (v0.1.0) exactly and stay separate from the app's own models; `HoloServerClient` reads only; `HoloServerSettings` keeps the address (default `http://127.0.0.1:8000`, for the Simulator with the server on the same Mac; a phone needs the Mac's network address, and the server listening on the network). Screens: `Features/Doctor/Imaging/ServerScansView.swift` and `ServerScanViewerView.swift`.
- Server records have no patient, name or date, so they're listed by short id, newest first, and aren't linked to the mock patients.
- Plain `http://` to 127.0.0.1 works in the Simulator. A real iPhone reaching the Mac over Wi-Fi may need App Transport Security's "Allow Local Networking" and a Local Network usage description, added in Xcode (target › Info); never by hand-editing the project.

## Design
- Minimal native iOS: standard SwiftUI components, white space, no gradients or heavy shadows.
- Use colours from `Theme.swift` only. Never hard-code colours in views.
  - Doctor accent: `Theme.doctorAccent` (blue). Patient accent: `Theme.patientAccent` (teal). Set with `.tint(...)` on each role's tab view.
  - Status colours only where they carry meaning: `Theme.approved`, `Theme.pending`, `Theme.danger`.
  - `Theme.lesion` is reserved for lesions in the 3D view. Never use it in UI.
  - The 3D viewer background is always dark (`Theme.viewerBackground`).
- Follow the phone's light/dark setting.
- Text: Dynamic Type text styles only (`.largeTitle`, `.headline`, `.body`, `.subheadline`, `.caption`), regular and semibold. Patient app uses `.fontDesign(.rounded)` at the phone's normal text size (no extra size boost). Numbers use `.monospacedDigit()`.
- Components: `TabView` with icons and labels; `List(.insetGrouped)`; cards via `.cardStyle()`; one `.borderedProminent` button per screen; `.searchable`; `ContentUnavailableView` for empty states; SF Symbols for icons.
- Doctor Home: the Active MDT session card is the most prominent element; Pending tasks shows up to 3 rows with "See all"; Upcoming meetings shows up to 3 compact rows with date blocks.
- Spacing in steps of 8 (`Theme.Spacing`); radius 12 for buttons, 16 for cards; tap targets at least 44 pt.

## AI content labels
Reports and findings show their real verification state, never invented confidence scores:
- **Verified reference:** linked to an identifiable clinical source
- **Requires review:** AI-generated, needs clinician verification
- **AI-generated:** not yet approved

## Accessibility
Every interactive element has an accessibility label. Support Dynamic Type without truncation, VoiceOver and WCAG AA contrast. Plain language on patient screens.

## Rules
- Keep model names and JSON fields identical to the Android app and `../shared/mock-data`.
- Use realistic but fake mock data. Never real patient data.
- Never commit scan files (.nii.gz, DICOM), signing files or credentials.
- Explain the plan before large changes; prefer small, focused edits that build.
- After changes, build the project and fix compile errors before finishing.
