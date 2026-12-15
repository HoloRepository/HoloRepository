# HoloRepository Android app

Native Android client for HoloRepository (UCL IXN): a two-role viewer for the HoloRepository server's CT scans.
The iOS app (`src/clients/ios/HoloRepository`, see its `CLAUDE.md`) is the finished reference design: read the
matching iOS files before writing each Android part, and copy their behaviour, wording, API calls and file formats.
`README.md` is for teammates (building, running, feature status).

## Rules
- Work on the branch named in the prompt, created from the base branch named there. Do the steps in order, one
  item at a time.
- **Don't invent data.** Everything shown comes from the server (the same endpoints as iOS `HoloServerAPI`) or from
  what the user did on this phone. No mock data, sample scans or placeholder content; unfinished tabs say
  "Coming soon". Test fixtures are saved from a real server, never written by hand.
- If something in the prompt doesn't match the code or the iOS reference, stop and ask rather than guessing.
- Use the theme and shared components for all styling; no hard-coded colours.
- Every screen works in light and dark mode, with TalkBack labels on icons and touch targets of at least 48dp.
- Don't run segmentation from the phone (`POST /new-job`), and don't add login, server-side storage of pins/notes,
  or an embedded Webex SDK.
- This Mac has 8 GB of RAM: one emulator at a time, no extra Gradle daemons (`./gradlew --stop` frees memory if the
  emulator stalls). Prefer `./gradlew assembleDebug` and unit tests over instrumented tests.

## Commits
- Commit after every item that builds, not only at the end of a step. One logical change per commit.
- Only commit when `./gradlew assembleDebug` and `./gradlew testDebugUnitTest` pass. Never commit a broken build.
- Messages start with the area, e.g. "Setup: …", "Scans: …", "QR: …", "Viewer: …", "Docs: …".
- Run `git status` before each commit. Never commit `.gradle/`, `build/`, `.kotlin/`, `local.properties`, `.idea/`
  (except shared code style), `*.apk`, keystores, `.DS_Store`, scan files (.nii.gz, .nii, DICOM, .mz3) or credentials.
- At the end of each step make the step commit named in the prompt, then push (`git push -u origin <branch>` the
  first time).
- Running out of room: commit what builds, push, and say which step and item were reached.
- End of every branch: update this file and `README.md`; write the PR description (summary, changes per step, how
  to test, known limitations) in chat without opening the PR; report what was done, files changed, differences from
  the prompt or iOS, what couldn't be tested, and anything unfinished.

## Stack
- Kotlin 2.5 (AGP built-in Kotlin), Jetpack Compose, Material 3. One module, `:app`. Phone only.
- `minSdk 26` (Android 8), `targetSdk 35`, `compileSdk 37`. Java 17. Gradle wrapper 9.6.0, AGP 9.5.3.
- Every version is in `gradle/libs.versions.toml`; change versions there only. The Compose BOM is held at
  2026.09.00 because Compose 1.13 needs SDK 37.1 and the installed SDK has 37.0.
- State: ViewModel + `StateFlow`, collected with `collectAsStateWithLifecycle`. No DI framework: `AppContainer`
  (held by `HoloRepositoryApplication`) creates the repositories; ViewModel factories read it via
  `CreationExtras.application()`.
- Networking: Retrofit 3 + OkHttp 5 + kotlinx.serialization. Storage: DataStore Preferences (role, address),
  JSON files in the app's files folder (`opened_scans.json`, `ScanAnnotations/`) and downloads in the cache folder
  (`ServerFiles/`).
- Viewer: androidx.webkit (`WebViewAssetLoader`, `addDocumentStartJavaScript`) showing the iOS viewer page.
- QR: CameraX 1.7 (`LifecycleCameraController`, `PreviewView`) + ML Kit barcode scanning (bundled model, QR only)
  through `camera-mlkit-vision`; ZXing core draws QR codes.
- Navigation Compose with type-safe `@Serializable` routes.
- Package and application id: `uk.ac.ucl.holorepository` (same as the iOS bundle id).

## Packages (`app/src/main/java/uk/ac/ucl/holorepository`)
- root: `MainActivity` (edge to edge; receives holorepository:// links), `AppRoot` (theme + role → picker or tabs), `AppViewModel` (saved role),
  `HoloRepositoryApplication`, `ViewModels.kt`.
- `core/api`: server API types (`ApiModels.kt`), Retrofit interface and client (`HoloServerApi.kt`), `ServerAddress`.
- `core/data`: `AppContainer`, `SettingsRepository` (DataStore), `ServerRepository` (address + cached client),
  `OpenedScansStore` (the patient's scans, JSON file), `LinkOpener` (finds a link's record on its server),
  `ServerFileCache` (downloads), `ServerOrgans` (organ names/colours/groups, cut from mesh parts, cached),
  `ServerScanLoader` (download + cut, falls back to the whole mesh), `ScanAnnotationsStore` (pins and measurements).
- `core/mesh`: `MZ3` (read/write, gzip; `SurfaceMesh.part` cuts one structure out by its `mesh_parts` range).
- `core/viewer`: `ViewerFiles` (asset origin and paths), `ViewerWebView`, `ViewerBridge`, `ViewerMessage`.
- `core/model`: the app's own models (`AppRole`, `ScanLink`, `OpenedScan`, `Structure`, `StudyModel`).
- `features/role`: `RoleChoiceScreen`, the first screen.
- `features/doctor`, `features/patient`: each role's bottom tabs; `patient` also has My scans
  (`MyScansScreen`, `MyScansViewModel`) and `GuidedViewerScreen` (the patient's 3D view).
- `features/qr`: `LinksViewModel` (the one place links open), `ScanQrScreen`, `QrCamera.kt`, `ShowQrDialog`,
  `LinkDialogs` (progress and errors).
- `features/viewer`: `ServerScanViewerViewModel` (both roles: load, bridge, pins, slices), `ServerScanViewerScreen`
  (doctor), `StudyViewerModel` (shown / opacity / highlighted organs), `StructuresSheet`, `PinNoteSheet`,
  `AnnotationsSheet`.
- `features/scans`: the doctor's Scans tab (`ServerScansScreen`, `ServerScansViewModel`).
- `features/settings`: `SettingsScreen`, the server section (`ServerSettings.kt`), Storage (`StorageSettings.kt`,
  Clear cache) and their ViewModels.
- `ui/theme`: `Color.kt` (HoloColors tokens), `Theme.kt`, `Type.kt`, `Dimens.kt` (Spacing, Radius, MinTouchTarget).
- `ui/components`: `HoloScreen`, `HoloCard`, `SectionHeader`, `StatusBadge`, `MessageState`, `ComingSoonScreen`,
  `RoleTabs`, `PreviewSurface`.

## Build, test, run
- From `src/clients/android`: `./gradlew assembleDebug testDebugUnitTest`. Install: `./gradlew installDebug` or
  `adb install -r app/build/outputs/apk/debug/app-debug.apk`.
- Unit tests are in `app/src/test`; fixtures in `app/src/test/resources` (`records.json` is a real `GET /records`).
- Deep link: `adb shell am start -a android.intent.action.VIEW -d "'holorepository://record/<id>?server=http://10.0.2.2:8000'"`
  (keep both quotes). Right after `adb install` the emulator's "Updating…" screen relaunches the app and drops the
  link: wait until it has finished.
- Emulator GPU: start it with `-gpu host` (e.g. `emulator -avd <name> -no-window -gpu host`); the default software
  GPU is very slow for the textured viewer and can hang.
- Camera on the emulator: the back camera is a virtual room. `adb emu virtualscene-image wall <png>` puts an image on
  its wall, but it can only be brought into view from the emulator window (Option + mouse/WASD).
- Server: `uv run fastapi run src/holo/main.py` in `src/server` (port 8000).
- Emulator: the default address `http://10.0.2.2:8000` is the Mac running the emulator.
- Phone: the Mac's Wi-Fi address (e.g. `http://192.168.1.20:8000`), same Wi-Fi, the server listening on `0.0.0.0`.
- Cleartext http (`res/xml/network_security_config.xml`, the Android version of iOS `NSAllowsLocalNetworking`):
  release builds allow it only for 10.0.2.2, localhost and 127.0.0.1; the `debug` source set allows it everywhere
  so a phone can reach the Mac's Wi-Fi address.
- CI: `.github/workflows/android-client.yml` runs `assembleDebug testDebugUnitTest` (JDK 17) on pull requests and
  pushes to main that touch `src/clients/android/**` or the iOS `Resources/Viewer/**`.
- Debug the page: `chrome://inspect` (WebView debugging is on in debug builds only).

## Server API
- Contract: `src/server/API contract.md` (generated; don't edit). No authentication.
- Used: `GET /records` (finished records, newest first; also how a link's record is found, as the API has no
  `GET /records/{id}`), `GET /files/{id}` (textured mesh, mesh parts, label table, label map, CT), and for the
  doctor `PATCH /records/{id}` (rename, `ApiRecordRename`) and `DELETE /records/{id}`. Never `POST /new-job`.
- `core/api/ApiModels.kt` copies iOS `API…` types field for field: `ApiRecord(id, files, name?)`,
  `ApiFileRecord(id, file_type, mesh_style?)`, `ApiFileType` (nifti, nifti_segmented, label_table, mz3,
  mesh_parts), `ApiMeshStyle` (textured; older results' `coloured` mesh isn't used), `ApiMeshPart`,
  `ApiErrorReply`. Unknown enum values decode as `Unknown`; `HoloJson` ignores unknown keys. Keep them separate
  from the app's models. A record without a textured mesh can't be opened ("No 3D model").
- Errors (`HoloServerError.of`, as iOS): error replies carry a `code`; `record_not_found` / `file_not_found` mean
  the scan was deleted (`ScanDeleted`); `job_not_finished` / `file_in_use` that it's busy (`ScanInUse`, 409); a 404
  without a code means the address isn't a HoloRepository server (for `files/`, an older server's missing file:
  `FileNotFound`; for `records/{id}` (`isRecordChange`), a server older than rename and delete:
  `ServerNeedsUpdate`); 422 on a rename is `InvalidName`.
- Names (`ApiRecord.validName`): trimmed, 1–100 characters counted as code points, as the server counts them.
- A record with no `name` is shown as "Scan <first 8 of id>".
- `HoloServerClient` (15 s connect, 60 s read) maps failures to `HoloServerError` with the iOS wording.
  `ServerRepository` keeps one client per address and rebuilds it when the address changes.
- The address is saved in DataStore (`holoServerAddress`); `ServerAddress.parse` accepts http(s) with a host
  (adds `http://` when missing).

## Roles and tabs
- First screen: role picker (Doctor / Patient), the iOS wording. A demo choice, not sign-in; saved in DataStore
  (`appRole`). Settings › "Switch view" goes back to it.
- Doctor tabs: Scans · Scan QR · Video Meeting · Reports · Settings.
- Patient tabs: My scans · Scan QR · Reports · Settings.
- Not built: Video Meeting and Reports (iOS `ComingSoonView` text). `ComingSoonScreen` shows a title, icon and one
  sentence, no sample content.
- Settings (both roles): HoloRepository server (address, Test connection), View, About (app version).
- Scans: search (name or id), pull to refresh, loading / empty / error (address, Try again, Change server address).
  Each row has "Show QR to patient" and a menu with "Rename…" and "Delete from Server…" (iOS swipes); tapping a row
  opens the viewer. Delete asks first (the iOS wording), then removes the scan's cached files
  (`ServerFileCache.removeFiles`, every file named "<server>-<record>-…") and its `ScanAnnotations` file. A scan
  already deleted elsewhere leaves the list. Dialogs: `features/scans/ScanActions.kt`.
- Server dot (`ServerStatusRow`) above the list: green when `GET /records` answers, orange when it doesn't, grey while
  checking; on load, when the address changes and every 30 s while the tab is started (`repeatOnLifecycle`); a failed
  check keeps the list. Tap it for the address dialog.
- My scans (patient): opened scans with name, "Added <date>" and server, newest first; menu › "Remove from this
  phone"; empty state "No scans yet" with "Scan a QR code".

## Links and QR codes
- A scan link is `holorepository://record/<id>?server=<address>` (as iOS). `ScanLink.parse` is the only reader; it
  also takes http(s) links with `/record(s)/<id>` or `?record=`/`?id=`, and a bare id. `ScanLink.build` writes it
  (':' and '/' unencoded, as iOS). Keep it in step with iOS `ScanLink.swift`.
- Every entry point (deep link, paste, camera) goes through `LinksViewModel` (activity-scoped, shared by
  `MainActivity` and `AppRoot`). It finds the record on the link's server, else the saved one, and never changes
  the saved address. A link waits while the role picker shows. Doctor: the scan opens in the viewer (Scans tab).
  Patient: saved to My scans (`OpenedScansStore`), then opened in the guided view.
- Errors use the iOS alerts: "Can't open this link" (deep links), "Can't open this scan" (Scan QR). A pasted or
  scanned text that isn't a link shows "That isn't a HoloRepository scan link." under the field.
- Deep links: an intent filter for scheme `holorepository` on `MainActivity` (`singleTop`), handled in `onCreate`
  (first creation only) and `onNewIntent`.
- Camera: `CAMERA` permission with `uses-feature camera` not required. Asked the first time Scan QR shows; if off,
  "Camera access is off" + Open Settings, checked again on resume; no camera → paste only. A code in view opens once
  and again after 3 s out of view. The camera is bound to the tab's lifecycle and released when it isn't showing.
- Show QR to patient: always light (dark on white, `QrDark`/`QrLight`), the iOS warning for 10.0.2.2, localhost and
  127.0.0.1, Share link. Opened from a Scans row or the viewer's QR button (doctor).

## Viewer
- **One page, from iOS.** The page is `src/clients/ios/HoloRepository/Resources/Viewer/` (`holo_viewer.html`,
  `holo_viewer.js`, `holo_tissue.js`, NiiVue 0.69.0, `textures/`): the only copy. Don't restore `shared/viewer` or
  commit a second copy, and don't change the page for Android. `copy<Variant>ViewerAssets` in `app/build.gradle.kts`
  copies it into generated assets `viewer/` at build time.
- Served by `WebViewAssetLoader` at `https://appassets.androidplatform.net/assets/viewer/holo_viewer.html`; server
  files at `/assets/viewer/server/<name>` from the cache folder (same origin, as the page's CSP needs). No file
  access, no navigation away; the WebView must be MATCH_PARENT (WRAP_CONTENT gives the page 0 height). Needs WebGL 2.
- **Bridge.** A document-start shim defines `window.webkit.messageHandlers.holoViewer.postMessage` (what the page
  calls on iOS) and forwards JSON to the `holoViewerAndroid` interface; messages count only when the WebView's URL
  is the asset origin. `ViewerBridge` queues calls until "ready", and a new page ("ready" again, e.g. after rotation
  or the renderer dying) gets the scan, opacity, highlight, pins and slices again. The full list is at the top of
  `holo_viewer.js`:
  - App → page: `loadCase` (structures with `mesh` and `textured`, or a whole `mesh` with `meshTextured`), `setVisible`, `setOpacity`, `highlight`,
    `resetView`, `loadSlices`, `setView`, `setSlicePosition`, `setTool`, `setMeasurements`, `setPins`, `goTo`,
    `setStructureOpacity`, `setWindow`, `setLabelOpacity`, `setCamera`. A new page also gets the window preset,
    organ colours and opacities per structure again.
  - Page → app (`ViewerMessage.parse`; unknown types ignored): `ready`, `tap`, `loaded`, `error`, `slicesLoaded`,
    `slicesError`, `slice`, `measured`, `pinTapped`, `log`.
- **Cache** (`ServerFileCache`): the iOS flat layout `ServerFiles/<cacheKey>-<file id>.<ext>`, `cacheKey` = host
  with non-alphanumerics → `_` + `-port`. Downloads go to a `.part` file, then are renamed; cancellable; progress
  Flow. Settings › Storage › Clear cache empties it. The label map is downloaded with `keepGzip` (the app sends
  `Accept-Encoding: gzip` itself, so OkHttp doesn't unpack it) and saved as `.nii.gz`: about 50 times smaller, with
  a known size for the progress; NiiVue reads it as it is.
- **Mesh code** (`core/mesh`, `core/data/ServerOrgans.kt`, `ServerScanLoader.kt`): ports of iOS `MZ3`,
  `ServerOrgans`, `ServerTissue` and `ServerScanLoader`. **Keep them in step with iOS.**
  - The server sends every structure in one textured mesh. `ServerOrgans` cuts each one out with the record's
    `mesh_parts` (`SurfaceMesh.part`) and names it from the label table (name, `ml`, `tissue`). The label map is
    only for the slices. A record without `mesh_parts` or a label table (older jobs), or any failure (or out of
    memory), shows the whole textured mesh with the tissue shader.
  - Pieces keep their vertex colours (ambient light in red, tissue index in green) via `MZ3.write(colours = true)`
    and are listed in `ServerOrgans.texturedIDs`; the page draws them with the tissue shader. Each organ's colour
    (list and slices) is its tissue's average texture colour (`ServerTissue.averageHex`). Lesions are never
    textured and always `#FF2D95`.
  - Groups by tissue, as the server's viewer (`ServerLabelCatalogue.group`): `artery`/`vein` Vessels, `bone`
    Bones, `muscle` Muscles, `nerve`/`brain` Nervous system, an organ's kind Organs, `other` or unknown Other
    structures. Lesions (tumour, cancer, mass, cyst, lesion) are found by name first, because the server gives them
    `other` like the airway. A table without `tissue` (older jobs) uses the tissue baked into the mesh.
  - Volumes: the table's `ml`, shown as "1,520 mL", "4.2 mL", "< 0.1 mL"; none if the table has none.
  - Results are cached as `<server>-<record>-organs.json` + `-organ-<label>.mz3`; bump `ServerOrgans.VERSION` (now
    5, as iOS) when the cut or its output changes.
- **Doctor** (`ServerScanViewerScreen`): Axial / Coronal / Sagittal / 3D / All (the page's multiplanar grid; no
  slider, measuring or pins there); the CT downloads on the first view that shows slices; organ colours on slices.
  Toolbar: Structures, Measure (the WebView gets the drag), Add pin (at the crosshair, note ≤ 280, organ name), Pins
  (and measurements), Display (`WindowPreset` brightness and contrast, Organ colours on or off, Look from
  `CameraSide`, the iOS and macOS values), Reset view. Rename and Show QR in the top bar.
- **Structures sheet:** groups with parts inside them (`core/model/StructureList.kt`, iOS `StructureGroupList`:
  Vertebrae top to bottom, Ribs, Lung lobes, Heart with 2+ parts), matched by name as the server's viewer does (the
  label table's `parent` only links a lesion to its organ). Tri-state tick boxes on groups and parts; search by the
  start of any word, and Show these / Hide these act on what it found (else Show all, Show relevant, Hide all); tap a
  name to show only it, Find to highlight, show/hide; opacity per group (slider, "Mixed" when its structures differ)
  and per structure (touch and hold, or TalkBack actions). Tapping a structure in 3D opens the sheet at it
  (`ViewerBridge.State.tapCount`, `StudyViewerModel.focus`). Visibility and highlight are kept while the viewer is open; the page keeps slices and 3D in step.
- **Patient** (`features/patient/GuidedViewerScreen`, iOS `GuidedViewerView`): 3D only, textured; main organs first
  (bones and muscles hidden until "Show more"), the plain-language card, the name of the part tapped, Reset view.
  No slices, volumes, lists, measure, pins or Show QR.
- Pins and measurements: `ScanAnnotationsStore`, `files/ScanAnnotations/<cacheKey>-<record>.json`, keyed by server
  + record id (iOS uses the record id only). Never sent to the server.

## Theme
- Tokens only (`HoloTheme.colors`, `MaterialTheme.colorScheme`), copied from iOS `Theme.swift` with light and dark
  values. Doctor accent blue, patient accent teal (from the role); no dynamic colour.
- Lesions are always #FF2D95 (`lesion`), and nothing else uses it. The viewer background is always dark.
- Status colours (approved, pending, danger) only where they carry meaning.
- Spacing 4/8/16/24/32 dp, radius 12 (buttons) and 16 (cards), touch targets ≥ 48dp, Material type scale.
- Follow the system light/dark setting. Previews use `@PreviewLightDark` with `PreviewSurface`.

## Branch plan
- `android/1-setup-scans` (from main): theme, CI, roles and tabs, server address, Scans list. **Done.**
- `android/2-qr-links`: Scan QR (camera and paste), `holorepository://` links, Show QR, patient My scans. **Done.**
- `android/3-viewer`: the iOS viewer page in a WebView, file cache, organ split, 4 views, measure, pins. **Done.**
- `android/4-organs-patient`: textured organs (includes a merge of `ios/6-textures`), Structures sheet, Find an
  organ, patient guided view, final docs. **Done.**
- `android/5-server-results` (#96; includes a merge of `ios/8-server-results`): new server results (textured mesh
  only, organs from `mesh_parts`, groups by tissue, error codes, gzipped label map); no mesh splitter or bundled
  label names. **Done.**
- `android/6-scan-tools` (#<Android issue>; includes a merge of `ios/9-scan-tools`, #102): rename and delete on the
  server, server dot, Display menu (presets, organ colours, Look from), All views, Structures parts, tick boxes,
  opacity per structure and tap to find. **Done.**
- Each branch starts from the previous one. Links must never change the saved server (as iOS on main), and
  downloaded files are cached per server.

## Known limitations
- The role picker is not authentication; the server has none either.
- Cleartext http only for local addresses in release builds.
- The launcher and splash icon are still the template's default.
- Patient screens use the default font (iOS uses rounded; Android has no system rounded font).
- Pins and measurements are only on that phone.
- Large CT downloads may be slow on mobile data.
- Results with only a coloured mesh (very old jobs) can't be opened; results without `mesh_parts` show as one whole
  model (no organ list).
- The emulator's default GPU is software (SwiftShader): textured 3D takes about a minute and can hang the GPU
  (the app stops responding when a sheet opens). Start it with `-gpu host` (the Mac's GPU): under 20 s.
- The 57 texture images add about 4.5 MiB to the APK.
- Annotations sheet rows use Edit/Delete buttons (iOS swipes); Scans rows use a menu for Rename and Delete.
- The server has no accounts, so any doctor can rename or delete any scan, for everyone.
- In All, measuring and pins work in the single slice views only; brightness and contrast are presets only.
- Patient: remove from My scans with the row's menu (iOS swipes; there is no swipe here).
- 8 GB Mac: the emulator can stall ("System UI isn't responding"); stop Gradle daemons or reboot the emulator.
