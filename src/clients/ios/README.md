# HoloRepository for iPhone

The iPhone app for HoloRepository. It shows the CT scans that the HoloRepository server has segmented. Doctors and patients use it differently:

- **Doctor:** browse, rename and delete the server's scans, and open one as 2D slices (axial, coronal, sagittal), as a 3D model of the organs, or all four at once. Find an organ, measure distances and add pins with short notes. Then show the patient a QR code for the scan.
- **Patient:** scan the doctor's QR code. The scan opens in a simple guided 3D view, in plain language, and stays in **My scans** on the phone.

The app reads scans from the server, and the doctor can rename or delete them there. It doesn't upload scans or run segmentation: scans are sent to the server from the Windows or macOS app, or from the server's own page.

<p>
  <img src="docs/screenshots/viewer-3d.jpg" alt="Doctor's viewer: the organs the server found, in 3D with tissue textures" width="240">
  <img src="docs/screenshots/viewer-axial.jpg" alt="Doctor's viewer: an axial slice with the organs coloured in" width="240">
  <img src="docs/screenshots/patient-guided.jpg" alt="Patient's guided 3D view with a plain-language card" width="240">
</p>

## Features

### Doctor
- **Scans:** the server's finished scans, newest first, with search by name or scan ID and pull to refresh. A dot at the top shows whether the server answers (checked every 30 seconds); tap it to change the address.
- **Rename and delete:** swipe left on a scan, or touch and hold it. **Rename** (also in the viewer's top bar) changes the name on the server, for everyone using it (up to 100 characters). **Delete from Server** asks first, then deletes the scan and its results from the server, and its downloads, pins and measurements from the phone. A scan whose job is still running, or that is being downloaded, can't be deleted until it's free; an older server without these routes says it needs updating.
- **Viewer:** one large view that switches between **Axial**, **Coronal**, **Sagittal**, **3D** and **All** (the three slices and the 3D model in a grid).
- **Display** (the sliders button): brightness and contrast presets for the slices (Soft tissue, Lung, Bone, Brain, Liver, as in the macOS app), **Organ colours** on or off to see the plain CT, and **Look from** the front, back, either side (the patient's), the top or the bottom in 3D.
- **3D model:** the server's organ surfaces, cut into one piece per organ and drawn with the server's tissue textures (liver, bone, vessels and so on look as they do in the server's viewer and the desktop apps). Turn the model by dragging and zoom by pinching. Tap an organ to see its name and find it in the Structures list.
- **Slices:** the CT with each organ coloured in. The colours match the 3D model. Move through the scan with the slider, and tap to move the crosshair and see the name of the structure under it. The CT is downloaded the first time a slice view is opened, with progress shown.
- **Structures:**
  - every structure the server found, in groups (lesions, organs, vessels, bones, muscles, nervous system, other structures), with the vertebrae (top to bottom), ribs, lung lobes and heart as parts inside them, as in the server's viewer
  - the volume the server measured for each
  - show or hide one structure, or show only it; a tick box shows or hides a whole group or part (a dash when only some of it is shown)
  - make a whole group see-through with its slider, or one structure (touch and hold it); the group's slider says "Mixed" while they differ
  - **Show all** (every organ shown and fully solid again), **Show relevant** (hides bones and muscles so the organs can be seen) and **Hide all**; while searching, **Show these** and **Hide these** act on what was found
- **Find an organ:** search the structures by the start of any word ("rib", "left lung"), then highlight one. The others are dimmed and the slices move to it.
- **Measure:** drag across a slice. The length in mm is drawn on that slice.
- **Pins:** a numbered pin with a short note at the crosshair. It shows in 3D and on the slices through it.
- **Pins and measurements list:** tap an item to jump to it. Pins and measurements are saved on the phone per scan and come back when the scan is reopened.
- **Show QR to patient:** a QR code and a share link for the scan.
- **Video Meeting** and **Reports** tabs: these say "Coming soon" for now.

### Patient
- **Scan QR:** scan the doctor's QR code with the camera, or paste the link.
- **My scans:** the scans opened on this phone. Swipe to remove one.
- **Guided 3D view:**
  - 3D only, with the main organs first; **Show more** (the eye button) adds bones and muscles
  - a short card that says what you're looking at, in plain language
  - tap a part to see its name
- **Reports** tab: says "Coming soon" for now. The server has no reports.

### Both
- The first screen asks **Doctor** or **Patient**. This is a demo choice, not a sign-in: the server has no accounts. **Settings › Switch view** changes it.
- **Settings** also holds the server address.
- The app follows the phone's light or dark setting. The viewer is always dark. It supports Dynamic Type and VoiceOver.

## Screenshots

| Choose a view | Scans | Structures |
| --- | --- | --- |
| <img src="docs/screenshots/role-picker.jpg" alt="Choosing Doctor or Patient" width="240"> | <img src="docs/screenshots/scans.jpg" alt="The server's scans, newest first" width="240"> | <img src="docs/screenshots/structures.jpg" alt="Structures sheet with volumes, show only and show or hide" width="240"> |

| Slices | Show QR to patient | Patient: tap a part |
| --- | --- | --- |
| <img src="docs/screenshots/viewer-axial.jpg" alt="Axial slice with the crosshair on the liver" width="240"> | <img src="docs/screenshots/show-qr.jpg" alt="QR code and share link for a scan" width="240"> | <img src="docs/screenshots/patient-tapped.jpg" alt="Patient's view naming the part tapped" width="240"> |

The scan shown is a small, low-resolution CT (122 × 101 × 30 voxels, 3 mm), so the slices look blocky.

## Requirements
- Xcode 27.2 (the version the app is built and tested with), on a Mac
- iPhone with iOS 17 or later; there is no iPad layout
- A running HoloRepository server (`src/server`) with at least one finished scan

## Build and run
1. Open `HoloRepository.xcodeproj` and run the **HoloRepository** scheme (⌘R) on an iPhone simulator or device.
2. Or build from the command line, in this folder:
   ```
   xcodebuild -project HoloRepository.xcodeproj -scheme HoloRepository \
     -destination 'generic/platform=iOS Simulator' build
   ```

Pull requests and pushes to `main` that touch `src/clients/ios/` run the [iOS client workflow](../../../.github/workflows/ios-client.yml), which builds the app for the Simulator.

## Try it with the server
1. Start the server. From `src/server`:
   ```
   uv run fastapi run src/holo/main.py
   ```
   Wait for `Ready in … s` in the log. Scans are segmented on the server, using its page at <http://127.0.0.1:8000/> or the Windows or macOS app. A scan needs a finished job before it can be opened on the phone.
2. Set the server address in the app's **Settings**:
   - **Simulator:** the default `http://127.0.0.1:8000` reaches a server on the same Mac.
   - **iPhone:** use the Mac's network address (e.g. `http://192.168.1.20:8000`). The phone must be on the same network. `fastapi run` already listens on the network. Allow Local Network access when asked. Some networks, such as eduroam, block one device from reaching another; a phone hotspot works.
3. **Doctor:** choose **Doctor**, open **Scans** and tap a scan. Try 3D, the slice views, **Structures**, **Measure** and **Add pin**.
4. **Patient:** in the doctor's viewer, tap the QR button. On the patient's phone, choose **Patient**, open **Scan QR** and scan the code. In the Simulator, use **Share link**, then paste the link in **Scan QR**.

A QR code made with `127.0.0.1` only works on the same device. The app warns about this, as shown in the screenshot above.

## Scan links
Format: `holorepository://record/<id>?server=<address>`. You can open one in three ways:
- the Scan QR tab (camera, or paste the link)
- the iPhone Camera app (scan the doctor's QR code)
- Safari's address bar

A link opens its scan from the server it names, for that scan only. The address in Settings doesn't change, so a QR code can't move the app to another server.

## How it works
The screens are SwiftUI. The 3D model and the slices are drawn by [NiiVue](https://niivue.com) 0.69.0, in a web view (`HoloRepository/Resources/Viewer`). NiiVue is bundled, so the viewer never loads anything from the internet.

The app uses two routes of the server's API (`src/server/API contract.md`):

1. `GET /records` lists the server's scans and their files.
2. `GET /files/{id}` downloads a scan's files. Each is downloaded once and kept in a cache for that server:
   - `mz3`: the 3D model, in the `textured` style (or `coloured`, from older servers)
   - `nifti_segmented`: the label map, which holds one structure number per voxel
   - `label_table`: each structure's name, its group and its volume in mL
   - `nifti`: the CT itself. It can be hundreds of MB, so it is only downloaded when a slice view is first opened.

The server sends every organ in one textured 3D model, with a list of where each organ is in it (`mesh_parts`). The app cuts it into one piece per organ with that list and names each piece from the scan's label table, which also gives its volume and what it's made of (for the groups). Scans made before the server wrote that list open as one whole model.

The textured model stores, for each point, which tissue it is (liver, bone, artery…). The viewer draws it with the server viewer's own tissue shader and textures (`holo_tissue.js` and `Resources/Viewer/textures`, bundled, so nothing is downloaded). Each organ's colour in the list and on the slices is its tissue's average texture colour, so the slices match the 3D model. Lesions are always drawn in flat pink. With an older server, or if the textures can't load, the organs are drawn in flat colours.

Saved on the phone only, never uploaded:
- the role and server address
- the patient's opened scans
- the doctor's pins and measurements, per scan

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
| `-demoView axial` / `coronal` / `sagittal` / `3d` / `all` | Starts the doctor's viewer in that view | Debug |
| `-demoWindow lung` / `bone` / `brain` / `liver` / `softTissue` | Sets the brightness and contrast preset | Debug |
| `-demoColours NO` | Turns the organ colours on the slices off | Debug |
| `-demoCamera front` / `back` / `left` / `right` / `top` / `bottom` | Turns the 3D model to look from that side | Debug |
| `-demoFind <label>` | Opens the Structures list at a structure, as tapping it in 3D does | Debug |
| `-demoRename <name>` | Renames the newest scan on the server (as Rename does) | Debug |
| `-demoDelete YES` | Asks to delete the newest scan (nothing is deleted until you confirm) | Debug |
| `-demoHighlight <label>` | Highlights a structure, e.g. `"right kidney"` | Debug |
| `-demoMeasure YES` | Draws one measurement on the slice | Debug |
| `-demoPin <note>` | Adds a pin with that note at the crosshair | Debug |
| `-demoAnnotations YES` | Opens the pins and measurements list | Debug |

## Project layout
```
HoloRepository/
├── App/            app entry, role and server address, opening links
├── Core/           theme, models, server API and file cache, organ cutting, scan links, saved data, viewer bridge
├── Features/       role picker, doctor (scans, viewer, structures, pins), patient (My scans, guided view), QR, settings
├── Components/     shared views such as the "Coming soon" page
└── Resources/      assets, the NiiVue viewer
docs/               APP_PLAN.md and screenshots
```

## Known limitations
- The role picker is not authentication: anyone can choose either role.
- The server has no authentication, so anyone with a QR code or record id can open that scan.
- Measurements and pins are saved only on the phone they were made on. They aren't shared with other clinicians or the patient.
- Large CT downloads may be slow on mobile data.
- iPhone only, CT only.
- The server has no accounts, so any doctor using the app can rename or delete any scan on it, for everyone.
- In **All**, the tiles are small: measuring and pins work in the single slice views only, and a tap in the 3D tile moves the crosshair instead of naming an organ.
- Brightness and contrast come as presets only; there is no free drag adjustment.
- Server records have no patient or date, so scans aren't linked to patients.

## Privacy
- The app has no accounts and no telemetry. It only talks to the HoloRepository server whose address is set in Settings, or that a scan link names.
- Downloaded scan files stay in the app's cache on the phone. Pins, measurements and the patient's list of scans never leave the phone.
