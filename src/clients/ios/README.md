# HoloRepository iOS app

An iPhone client for the HoloRepository server's CT scans.

- **Doctor:** browse the server's scans and open one in a viewer with Axial, Coronal, Sagittal and 3D views. Find an organ, measure distances, and add pins with short notes. Show the patient a QR code for the scan.
- **Patient:** scan the doctor's QR code. The scan is saved in My scans on the phone and opens in a simple guided 3D view.

Doctors also have Video Meeting and Reports tabs, and patients a Reports tab. These say "Coming soon" for now.

The role is picked on the first screen. It is a demo choice, not a sign-in: the server has no accounts.

## Requirements
- Xcode (built and tested with Xcode 27.2), iOS 17 or later, iPhone (no iPad layout).
- A running HoloRepository server (`src/server`) with at least one finished record.

## Build and run
1. Open `HoloRepository.xcodeproj` and run the **HoloRepository** scheme on an iPhone simulator or device.
2. Command line, from this folder:
   ```
   xcodebuild -project HoloRepository.xcodeproj -scheme HoloRepository \
     -destination 'generic/platform=iOS Simulator' build
   ```
3. Choose Doctor or Patient. The server address is in **Settings**:
   - **Simulator:** the default `http://127.0.0.1:8000` reaches a server running on the same Mac.
   - **iPhone:** use the Mac's network address (e.g. `http://192.168.1.20:8000`), with the server listening on the network (host `0.0.0.0`) and the phone on the same Wi‑Fi. Allow Local Network access when asked.

A QR code or link opens its scan from the server it names, for that scan only: the address in Settings doesn't change.

## How it fits together
- The app only reads from the server: `GET /records` and `GET /files/{id}` (`Core/Services/HoloServerAPI.swift`). Files are downloaded once and cached. The CT is only downloaded when a 2D view is first opened, because it can be hundreds of MB.
- The 3D and 2D views are the shared web viewer (`../shared/viewer`, NiiVue 0.69.0) in a web view, driven through `ViewerBridge`. Keep `HoloRepository/Resources/Viewer` identical to `../shared/viewer`: edit the shared copy, then run `scripts/sync-shared.sh`.
- The server sends all organs as one mesh. The app splits it into organs with the label map, as the Windows client does, and names them from the record's `labels.json`, or from the bundled copy if the record has none.
- Saved on the phone only:
  - the role and server address
  - the patient's opened scans
  - the doctor's pins and measurements (per scan, in Application Support)

  Nothing is uploaded.

## Scan links
Format: `holorepository://record/<id>?server=<address>`. You can open one in three ways:
- the Scan QR tab (camera, or paste the link)
- the iPhone Camera app (scan the doctor's QR code)
- Safari's address bar

## Debug launch arguments
Set these in the Xcode scheme, or use `xcrun simctl launch <device> uk.ac.ucl.holorepository <args>`.

| Argument | What it does | Builds |
| --- | --- | --- |
| `-appRole doctor` / `patient` | Skips the role picker | All (it presets the saved role) |
| `-holoServerAddress <url>` | Sets the server address | All (it presets the saved address) |
| `-demoViewer server` | Opens the newest server scan in the doctor's viewer | Debug |
| `-demoServerScans YES` | Opens the server scan list | Debug |
| `-demoScanLink <link>` | Opens a link as if it came from outside the app | Debug |
| `-demoOpenScan YES` | Patient: opens the newest saved scan | Debug |
| `-demoView axial` / `coronal` / `sagittal` | Starts the doctor's viewer in that view | Debug |
| `-demoHighlight <label>` | Highlights a structure, e.g. `"right kidney"` | Debug |
| `-demoMeasure YES` | Draws one measurement on the slice | Debug |
| `-demoPin <note>` | Adds a pin with that note at the crosshair | Debug |
| `-demoAnnotations YES` | Opens the pins and measurements list | Debug |

## Known limitations
- The role picker is not authentication: anyone can choose either role.
- The server has no authentication, so anyone with a QR code or record id can open that scan.
- Measurements and pins are saved only on the phone they were made on.
- Large CT downloads may be slow on mobile data.
- iPhone only.
