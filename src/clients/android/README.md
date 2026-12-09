# HoloRepository Android app

An Android phone client for the HoloRepository server's CT scans. It follows the iOS app
(`src/clients/ios`), which is the reference design: same roles, tabs, wording and server API.

- **Doctor:** browse the server's scans and show a patient the QR code for one. Scan a QR code or paste a link to
  open a scan in the viewer: organs in 3D, CT slices (Axial, Coronal, Sagittal) with organ colours, measure, and
  pins with notes saved on the phone.
- **Patient:** scan the doctor's QR code. The scan is saved in My scans on the phone and opens in 3D.

The role is picked on the first screen. It is a demo choice, not a sign-in: the server has no accounts.

## Requirements
- Android Studio 2026.2 or later (built and tested with 2026.2; it brings its own JDK 25 for Gradle).
- JDK 17 or later to build from the command line (CI uses JDK 17).
- Android SDK 37 (installed by Android Studio's Standard setup).
- An emulator or phone with Android 8.0 (API 26) or later.
- A running HoloRepository server (`src/server`) with at least one finished record.

## Open, build and run
1. In Android Studio, **File › Open** `src/clients/android` and wait for the Gradle sync.
2. Run the **app** configuration on an emulator or phone. From the command line, in `src/clients/android`:
   ```
   ./gradlew assembleDebug
   ./gradlew installDebug        # on the emulator or phone that's connected
   ```
3. Start the server on the Mac, in `src/server`: `uv run fastapi run src/holo/main.py` (port 8000).

### Emulator
Create one emulator in **Device Manager** (any phone image, API 26 or later). The default server address,
`http://10.0.2.2:8000`, is the Mac the emulator runs on, so nothing needs changing.

### Samsung (or other) phone over USB
1. On the phone, **Settings › About phone › Software information**, tap **Build number** seven times to turn on
   developer mode.
2. **Settings › Developer options**, turn on **USB debugging**.
3. Connect the phone by USB and allow the computer when the phone asks. It then appears in Android Studio's device
   list (`adb devices` shows it too).
4. Put the phone and the Mac on the same Wi-Fi. The server must listen on the network (`fastapi run` listens on
   `0.0.0.0` by default).
5. In the app, **Settings › Server address**, enter the Mac's Wi-Fi address, e.g. `http://192.168.1.20:8000`
   (**System Settings › Wi-Fi › Details** on the Mac). Tap **Test connection**.

University and other managed Wi-Fi networks often block traffic between devices; a phone hotspot works instead.

## Server address
**Settings › HoloRepository server** shows the address. Tap it to change it: it must be an http(s) address with a
host (`http://` is added if left out). **Use the emulator default** puts back `http://10.0.2.2:8000`.
**Test connection** calls `GET /records` and shows how many scans the server has, or why it can't be reached.
The Scans tab's error screen also has **Change server address**.

Plain http is allowed only where it's needed (`app/src/main/res/xml/network_security_config.xml`): release builds
allow it for 10.0.2.2, localhost and 127.0.0.1 only; debug builds allow it everywhere so a phone can reach the Mac.

## Scan links
Format (the same as the iOS app): `holorepository://record/<id>?server=<address>`. The app also accepts an http(s)
address with `/records/<id>` (or `?record=<id>`), and a bare record id. A link opens its scan from the server it
names, for that scan only: the address in Settings doesn't change.

Test a link on the emulator or a USB phone, with the app open or closed (use a record id from your server):
```
adb shell am start -a android.intent.action.VIEW \
  -d "'holorepository://record/<id>?server=http://10.0.2.2:8000'"
```
Keep both sets of quotes: the inner ones stop the phone's shell from cutting the link at `?`.

- **Doctor:** the scan opens in the Scans tab.
- **Patient:** the scan is saved in My scans, then opens.
- **No role chosen yet:** the link waits, and opens once Doctor or Patient is chosen.
- A link that isn't a scan link, or a scan the server doesn't have, shows "Can't open this link".

Right after installing a new build, wait for the emulator's "Updating…" screen to finish before sending a link:
it restarts the app and the link is lost.

## Scan QR and the camera
- **Scan QR** (both roles) shows the camera, with **Or paste a link** below it. The **Paste** button reads the
  clipboard; **Open** opens what's typed.
- The app asks to use the camera the first time. If you refuse, the tab says "Camera access is off" with
  **Open Settings**; turn on **Camera** there and come back. Without a camera only pasting works.
- On the emulator the camera shows a virtual room. To scan a code there, open the emulator's **Extended controls ›
  Camera**, set a wall image to a QR code, then look around with Option + mouse (or test on a phone).
- **Show QR to patient** (doctor): the QR button on each Scans row, or the QR button in the viewer. The code is
  always black on white. If the server address is 10.0.2.2, localhost or 127.0.0.1 it warns that a patient's phone
  can't reach it: set the Mac's Wi-Fi address in Settings first.

## Viewer
The viewer is the iOS app's web page (NiiVue), shown in a WebView. There is only one copy of it:
`src/clients/ios/HoloRepository/Resources/Viewer/`. The build copies that folder (and
`Resources/Server/server_labels.json`) into the app's generated assets, so edit the page there, never in the Android
project. The WebView needs WebGL 2 (Android System WebView on any current phone; the emulator draws it in software,
so it is slow there).

- **Opening a scan:** the app downloads the record's coloured mesh (`.mz3`) and label map
  (`nifti_segmented`), then splits the mesh into organs on the phone, the same way as the iOS app
  (`core/mesh/ServerMeshSplitter.kt`, a port of iOS `ServerMeshSplitter.swift`). If the split isn't possible the
  whole mesh is shown instead. The mesh code must stay in step with iOS (and the Windows client).
- **Files:** downloads are kept in the app's cache folder (`ServerFiles/`), named
  `<server>-<file id>.<ext>` as on iOS, so the same file isn't downloaded twice and two servers never mix.
  **Settings › Storage › Clear cache** deletes them.
- **Doctor:** Axial / Coronal / Sagittal / 3D. The CT downloads the first time a slice view is chosen (a progress
  bar shows). **Measure** draws a distance on a slice; **Add pin** puts a numbered pin at the crosshair with a note
  (up to 280 characters) and the organ there; **Pins and measurements** lists them (tap to go there, edit, delete).
- **Patient:** 3D only, main organs, Reset view.
- **Pins and measurements** are saved on this phone only (`files/ScanAnnotations/`, one file per server and
  scan). They are never sent to the server or shown to the patient.

## Tests and CI
- Unit tests: `./gradlew testDebugUnitTest`. They decode `app/src/test/resources/records.json`, a real
  `GET /records` response saved from the server, and check the address rules, the list's search and text, scan
  links (every form iOS accepts, and build then parse), My scans storage, how links open for each role, the viewer
  bridge messages, the file cache (against a local test server), MZ3 and NIfTI reading, the organ split, organ
  names, and pin/measurement storage.
- CI (`.github/workflows/android-client.yml`) runs `./gradlew assembleDebug testDebugUnitTest` with JDK 17 on
  pull requests and pushes to main that change `src/clients/android/**`, the iOS `Resources/Viewer/` folder or
  `server_labels.json`. Test reports are uploaded if it fails.

## Feature status
| Feature | Status |
| --- | --- |
| Role picker (Doctor / Patient), saved on the phone | Done (branch 1) |
| Doctor and patient tabs | Done (branch 1) |
| Settings: server address, Test connection, switch view, app version | Done (branch 1) |
| Doctor Scans list: search, pull to refresh, error and empty states | Done (branch 1) |
| Light and dark mode, doctor blue / patient teal | Done (branch 1) |
| Scan QR (camera, paste a link), `holorepository://` links, Show QR, patient My scans | Done (branch 2) |
| Viewer: organs split from the mesh, Axial/Coronal/Sagittal/3D, file cache, measure, pins (doctor); 3D (patient) | Done (branch 3) |
| Textures, structures list, patient guided view | Branch 4 |
| Video Meeting and Reports | Coming soon (as iOS) |

## Known limitations
- The role picker is not authentication: anyone can choose either role.
- The server has no authentication: anyone who can reach it can list its scans.
- Cleartext http is allowed only for local addresses in release builds.
- The launcher icon is still Android Studio's default.
- Pins and measurements are only on the phone that made them.
- Large CT downloads can be slow on mobile data, and splitting a large mesh can be slow on older phones.
- No textures yet: organs are flat-coloured (branch 4).
- Anyone with a QR code or link can open that scan (no sign-in).
- My scans and the camera permission are on this phone only; removing a scan doesn't touch the server.
- Phone only (no tablet layouts).
