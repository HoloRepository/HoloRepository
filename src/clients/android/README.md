# HoloRepository Android app

An Android phone client for the HoloRepository server's CT scans. It follows the iOS app
(`src/clients/ios`), which is the reference design: same roles, tabs, wording and server API.

- **Doctor:** browse the server's scans. Opening a scan in the 2D/3D viewer, and showing it to a patient with a QR
  code, come in later branches.
- **Patient:** My scans and Scan QR come in a later branch.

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

## Tests and CI
- Unit tests: `./gradlew testDebugUnitTest`. They decode `app/src/test/resources/records.json`, a real
  `GET /records` response saved from the server, and check the address rules and the list's search and text.
- CI (`.github/workflows/android-client.yml`) runs `./gradlew assembleDebug testDebugUnitTest` with JDK 17 on
  pull requests and pushes to main that change `src/clients/android/**`. Test reports are uploaded if it fails.

## Feature status
| Feature | Status |
| --- | --- |
| Role picker (Doctor / Patient), saved on the phone | Done (branch 1) |
| Doctor and patient tabs | Done (branch 1) |
| Settings: server address, Test connection, switch view, app version | Done (branch 1) |
| Doctor Scans list: search, pull to refresh, error and empty states | Done (branch 1) |
| Light and dark mode, doctor blue / patient teal | Done (branch 1) |
| Scan QR (camera, paste a link), `holorepository://` links, Show QR, patient My scans | Branch 2 |
| Scan viewer: Axial, Coronal, Sagittal and 3D, file downloads and cache | Branch 3 |
| Organs split from the mesh, structures, patient guided 3D view | Branch 4 |
| Video Meeting and Reports | Coming soon (as iOS) |

## Known limitations
- The role picker is not authentication: anyone can choose either role.
- The server has no authentication: anyone who can reach it can list its scans.
- Cleartext http is allowed only for local addresses in release builds.
- Tapping a scan only says the viewer is coming; the launcher icon is still Android Studio's default.
- Phone only (no tablet layouts).
