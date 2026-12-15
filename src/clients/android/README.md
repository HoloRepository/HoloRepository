# HoloRepository Android app

An Android phone client for the HoloRepository server's CT scans. It follows the iOS app
(`src/clients/ios`), which is the reference design: same roles, tabs, wording and server API.

- **Doctor:** browse the server's scans and open one in the viewer: textured organs in 3D, CT slices (Axial,
  Coronal, Sagittal) with organ colours, the Structures sheet (show/hide, opacity, Find an organ), measure, and pins
  with notes saved on the phone. Show the patient a QR code for the scan.
- **Patient:** scan the doctor's QR code. The scan is saved in My scans on the phone and opens in a simple guided
  3D view: main organs first, "Show more", a plain-language card and the name of the part tapped.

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

Use the Mac's GPU for the emulator (**Device Manager › Edit › Graphics: Hardware**, or
`emulator -avd <name> -gpu host`). With the default software GPU the textured 3D view takes about a minute to draw
and can freeze the app.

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
`src/clients/ios/HoloRepository/Resources/Viewer/`. The build copies that folder into the app's generated assets, so
edit the page there, never in the Android project. The WebView needs WebGL 2 (Android System WebView on any current phone).

- **Opening a scan:** the app downloads the record's textured mesh and cuts it into organs with the record's
  `mesh_parts` (where each organ is in the mesh), naming and grouping them from its label table, the same way as the
  iOS app. Organs are drawn with the server's tissue textures; lesions are always flat pink. Older results without
  `mesh_parts` show as one whole textured model. The label map is only downloaded for the slices, and kept gzipped.
- **Files:** downloads are kept in the app's cache folder (`ServerFiles/`), named `<server>-<file id>.<ext>` as on
  iOS, so the same file isn't downloaded twice and two servers never mix. **Settings › Storage › Clear cache**
  deletes them.
- **Pins and measurements** are saved on this phone only (`files/ScanAnnotations/`, one file per server and scan).
  They are never sent to the server or shown to the patient.

## How to test each flow
Start the server (`uv run fastapi run src/holo/main.py` in `src/server`) with at least one finished record, then
install the app.

1. **Roles:** first launch shows Doctor / Patient. **Settings › Switch view** goes back to it.
2. **Doctor, Scans:** the server's records, newest first. Search by name or id; pull to refresh. The dot above the
   list is green; stop the server and within 30 s it turns orange while the list stays. Pull to refresh: the error
   screen shows the address with **Try again** and **Change server address**.
   **Use a copy of the server's data (`HOLO_DATA_DIR`) to try these, as delete is permanent:** a scan's menu ›
   **Rename…** changes its name here and on the server; **Delete from Server…** asks, then removes it.
3. **Doctor, viewer:** tap a scan. The organs load in 3D (progress while downloading and separating). Drag to turn,
   pinch to zoom, tap an organ to see its name. Choose **Axial**: the CT downloads with a progress bar, then the
   slice shows with organ colours; move the slider or tap the slice to move the crosshair. **All** shows the three
   slices and 3D in a grid. **Display**: the brightness and contrast presets (Lung, Bone…), **Organ colours** off for
   the plain CT, and in 3D **Look from** a side. The pencil in the top bar renames the scan.
4. **Structures:** in the viewer, tap **Structures**. Bones has **Vertebrae** and **Ribs** as parts with tick boxes
   (a dash when some are shown). Search by the start of a word ("rib", "left lung"): **Show these** / **Hide these**
   act on what it found. Tap a name to show only it, the eye to hide it; an opacity slider per group, and touch and
   hold an organ for its own opacity (the group then says "Mixed"). Tap an organ in 3D: the sheet opens at it.
5. **Find an organ:** in Structures, tap the find button on a row. The sheet closes, the organ stays bright while
   the rest dims, its name shows at the top (× stops), and the slices move to it.
6. **Measure:** on a slice, turn on **Measure** and drag across the slice: the length in mm is drawn and read out.
7. **Pins:** on a slice, tap **Add pin**, write a note (up to 280 characters; it shows the organ at the crosshair)
   and **Save**. **Pins** lists pins and measurements: tap to go there, edit, delete. Close and reopen the scan:
   they come back.
8. **Show QR:** the QR button on a Scans row or in the viewer's top bar. With the address 10.0.2.2 it warns that a
   patient's phone can't reach it.
9. **Patient, Scan QR:** in the patient view, scan the doctor's QR code (or **Paste** the link and **Open**). The
   scan is saved in **My scans** and opens in the guided view: main organs, the card, **Show more** (bones and
   muscles), tap a part for its name, **Reset view**. Remove it from My scans with the row's menu.
10. **Deep links:** see Scan links above; try with the app closed, open, and before a role is chosen.

## Tests and CI
- Unit tests: `./gradlew testDebugUnitTest`. They decode `app/src/test/resources/records.json`, a real
  `GET /records` response saved from the server, and check the address rules, the list's search and text, scan
  links (every form iOS accepts, and build then parse), My scans storage, how links open for each role, the viewer
  bridge messages, the file cache (against a local test server: error codes, the gzipped label map), MZ3 reading,
  cutting organs from mesh parts, groups by tissue, organ names and volumes (with the real `mesh-parts.json` and
  `label-table.json`), the Structures and Find logic, and pin/measurement storage.
- CI (`.github/workflows/android-client.yml`) runs `./gradlew assembleDebug testDebugUnitTest` with JDK 17 on
  pull requests and pushes to main that change `src/clients/android/**` or the iOS `Resources/Viewer/` folder. Test reports are uploaded if it fails.

## Features
| Feature | Branch |
| --- | --- |
| Role picker (Doctor / Patient), saved on the phone; Settings: server address, Test connection, Switch view, Storage, version | 1, 3 |
| Doctor Scans list: search, pull to refresh, error and empty states | 1 |
| Light and dark mode, doctor blue / patient teal; the viewer always dark | 1 |
| Scan QR (camera, paste a link), `holorepository://` links, Show QR, patient My scans | 2 |
| Viewer: the iOS page in a WebView, file cache, organs split from the mesh | 3 |
| Doctor: Axial / Coronal / Sagittal / 3D, organ colours on slices, Measure, pins with notes | 3 |
| Textured organs (the server's tissue textures) | 4 |
| Structures sheet and Find an organ | 4 |
| Patient guided view (Show more, plain-language card, tap to name) | 4 |
| Rename and delete scans on the server, server dot | 6 |
| Display (brightness and contrast presets, organ colours, Look from), All views | 6 |
| Structures parts and tick boxes, search by word start, opacity per organ, tap in 3D to find | 6 |
| Video Meeting and Reports | Coming soon (as iOS) |

## iOS and Android
| | iOS | Android |
| --- | --- | --- |
| Roles, tabs, wording, server API (`GET /records`, `GET /files/{id}`, `PATCH` / `DELETE /records/{id}`) | ✓ | ✓ same |
| Rename and delete a scan | swipe or touch and hold | row menu |
| Server dot, Display menu, All views, Structures parts, opacity per organ, tap to find | ✓ | ✓ |
| Scan list, search, pull to refresh | ✓ | ✓ |
| Scan QR, paste a link, `holorepository://` links | ✓ | ✓ |
| Show QR to patient, local-address warning, share link | ✓ | ✓ |
| Viewer page (NiiVue) | WKWebView | WebView, the same files copied at build time |
| Organ split, textured organs | ✓ | ✓ port; same output on a real scan |
| Axial / Coronal / Sagittal / 3D, organ colours on slices | ✓ | ✓ |
| Structures sheet, Find an organ | ✓ (sheet stays half open) | ✓ (Find closes the sheet to show the result) |
| Measure, pins with notes | ✓ | ✓ |
| Pins and measurements stored per | record id | server + record id |
| Remove a pin / a My scans entry | swipe | Delete button / row menu |
| Patient guided view | ✓ | ✓ |
| Patient font | SF Pro Rounded | default (no system rounded font) |
| Clear downloaded files | — | Settings › Storage › Clear cache |
| Video Meeting, Reports | Coming soon | Coming soon |

## Known limitations
- The role picker is not authentication; anyone can choose either role.
- The server has no authentication: anyone with a QR code or record id can open that scan.
- Measurements and pins are saved only on that phone.
- Large CT downloads may be slow on mobile data.
- Results with only a coloured mesh (very old jobs) can't be opened; results without `mesh_parts` show as one whole
  model.
- Cleartext http is allowed only for local addresses (debug: all).
- The 57 texture images add about 4.5 MiB to the app.
- The server has no accounts, so any doctor can rename or delete any scan, for everyone.
- In **All**, measuring and pins work in the single slice views only; brightness and contrast are presets only.
- Phone only (no tablet layouts). The launcher icon is still Android Studio's default.
