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
- Networking: Retrofit 3 + OkHttp 5 + kotlinx.serialization. Storage: DataStore Preferences (later: JSON files in
  the app's files/cache folders).
- Navigation Compose with type-safe `@Serializable` routes.
- Package and application id: `uk.ac.ucl.holorepository` (same as the iOS bundle id).

## Packages (`app/src/main/java/uk/ac/ucl/holorepository`)
- root: `MainActivity` (edge to edge), `AppRoot` (theme + role → picker or tabs), `AppViewModel` (saved role),
  `HoloRepositoryApplication`, `ViewModels.kt`.
- `core/api`: server API types (`ApiModels.kt`), Retrofit interface and client (`HoloServerApi.kt`), `ServerAddress`.
- `core/data`: `AppContainer`, `SettingsRepository` (DataStore), `ServerRepository` (address + cached client).
- `core/model`: the app's own models (`AppRole`).
- `features/role`: `RoleChoiceScreen`, the first screen.
- `features/doctor`, `features/patient`: each role's bottom tabs.
- `features/scans`: the doctor's Scans tab (`ServerScansScreen`, `ServerScansViewModel`).
- `features/settings`: `SettingsScreen`, the server section (`ServerSettings.kt`) and its ViewModel.
- `ui/theme`: `Color.kt` (HoloColors tokens), `Theme.kt`, `Type.kt`, `Dimens.kt` (Spacing, Radius, MinTouchTarget).
- `ui/components`: `HoloScreen`, `HoloCard`, `SectionHeader`, `StatusBadge`, `MessageState`, `ComingSoonScreen`,
  `RoleTabs`, `PreviewSurface`.
- Still to come (empty folders aren't committed): `core/viewer`, `features/qr`, `features/viewer`.

## Build, test, run
- From `src/clients/android`: `./gradlew assembleDebug testDebugUnitTest`. Install: `./gradlew installDebug` or
  `adb install -r app/build/outputs/apk/debug/app-debug.apk`.
- Unit tests are in `app/src/test`; fixtures in `app/src/test/resources` (`records.json` is a real `GET /records`).
- Server: `uv run fastapi run src/holo/main.py` in `src/server` (port 8000).
- Emulator: the default address `http://10.0.2.2:8000` is the Mac running the emulator.
- Phone: the Mac's Wi-Fi address (e.g. `http://192.168.1.20:8000`), same Wi-Fi, the server listening on `0.0.0.0`.
- Cleartext http (`res/xml/network_security_config.xml`, the Android version of iOS `NSAllowsLocalNetworking`):
  release builds allow it only for 10.0.2.2, localhost and 127.0.0.1; the `debug` source set allows it everywhere
  so a phone can reach the Mac's Wi-Fi address.
- CI: `.github/workflows/android-client.yml` runs `assembleDebug testDebugUnitTest` (JDK 17) on pull requests and
  pushes to main that touch `src/clients/android/**`.

## Server API
- Contract: `src/server/API contract.md` (generated; don't edit). Read only, no authentication.
- Used so far: `GET /records` (finished records, newest first). Later branches add `GET /files/{id}`.
- `core/api/ApiModels.kt` copies iOS `API…` types field for field: `ApiRecord(id, files, name?)`,
  `ApiFileRecord(id, file_type, mesh_style?)`, `ApiFileType` (nifti, nifti_segmented, label_table, mz3),
  `ApiMeshStyle` (coloured, textured). Unknown enum values decode as `Unknown`; `HoloJson` ignores unknown keys.
  Keep them separate from the app's models.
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
- Not built yet: Scan QR and My scans (branch 2); Video Meeting and Reports (iOS `ComingSoonView` text).
  `ComingSoonScreen` shows a title, icon and one sentence, no sample content.
- Settings (both roles): HoloRepository server (address, Test connection), View, About (app version).
- Scans: search (name or id), pull to refresh, loading / empty / error (address, Try again, Change server address).
  Tapping a scan says the viewer comes later.

## Theme
- Tokens only (`HoloTheme.colors`, `MaterialTheme.colorScheme`), copied from iOS `Theme.swift` with light and dark
  values. Doctor accent blue, patient accent teal (from the role); no dynamic colour.
- Lesions are always #FF2D95 (`lesion`), and nothing else uses it. The viewer background is always dark.
- Status colours (approved, pending, danger) only where they carry meaning.
- Spacing 4/8/16/24/32 dp, radius 12 (buttons) and 16 (cards), touch targets ≥ 48dp, Material type scale.
- Follow the system light/dark setting. Previews use `@PreviewLightDark` with `PreviewSurface`.

## Branch plan
- `android/1-setup-scans` (from main): theme, CI, roles and tabs, server address, Scans list. **Done.**
- `android/2-qr-links`: Scan QR (camera and paste), `holorepository://` links, Show QR, patient My scans. To do.
- `android/3-viewer`: the iOS web viewer (NiiVue) in a WebView, file downloads and cache, doctor viewer. To do.
- `android/4-organs-patient`: split the mesh into organs, structures, patient guided view. To do.
- Each branch starts from the previous one. Links must never change the saved server (as iOS on main), and
  downloaded files are cached per server.

## Known limitations
- The role picker is not authentication; the server has none either.
- Cleartext http only for local addresses in release builds.
- The launcher and splash icon are still the template's default.
- Patient screens use the default font (iOS uses rounded; Android has no system rounded font).
- 8 GB Mac: the emulator can stall ("System UI isn't responding"); stop Gradle daemons or reboot the emulator.
