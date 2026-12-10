<img src="docs/branding/app-icon-source.png" alt="HoloRepository app icon" width="128">

# HoloRepository for macOS

The macOS app for HoloRepository. It opens CT scans (DICOM or NIfTI) and shows them as 2D slices and a 3D view. It can also send a scan to the HoloRepository server, which finds the organs in it, and show the results.

![The organs the server found in a liver CT: coloured in on the slices, and as a 3D model](docs/screenshots/results.jpg)

## Features

- Open DICOM files, NIfTI files (`.nii`, `.nii.gz`) or a whole folder.
- View the scan as axial, coronal and sagittal slices, or in 3D.
- Adjust brightness and contrast, with sliders, by dragging, or with presets for CT.
- Pan, zoom and measure distances. Delete a measurement, or all of them.
- Show the 3D view as Standard, Bone or Skin.
- Keep a list of recent scans for quick access. The app remembers where each scan is and never copies it.
- Send a CT scan to the HoloRepository server for segmentation, and follow its progress.
- See the organs the server found: as a 3D model with tissue textures, and coloured in on the slices in the same colours. The organs are listed in groups (organs, vessels, bones and so on, with the vertebrae, ribs and lung lobes in their own groups). Find an organ or group, jump to an organ, hide it on the slices and in 3D, show it on its own, or make it see-through in 3D, one organ or a whole group at a time.
- Rename a finished job, or delete it from the server.

![The app showing a liver CT](docs/screenshots/viewer.jpg)

![Measuring across the liver](docs/screenshots/viewing-tools.jpg)

![3D view with the Bone preset](docs/screenshots/3d-bone.jpg)

## Run it

1. Open `HoloRepository.xcodeproj` in Xcode (version 26 or later, on macOS 15 or later).
2. Press **⌘R**.

## How to use it

- **Open a scan:** click **Open…** or drag files onto the window. If a folder has several scans, pick one from the list.
- **Change the layout:** use the buttons above the scan (Axial, Coronal, Sagittal, 3D, All views), or ⌘1 to ⌘5.
- **Choose what the mouse does:** Point, Contrast, Pan or Measure. Right-drag always changes contrast.
- **Change brightness and contrast:** use the **Brightness** and **Contrast** sliders in the right-hand panel, drag on the scan with the Contrast tool (or with the right button), or pick a CT preset from **Window**. The sliders follow however you change it.
- **Measure:** pick **Measure** and drag across a slice. Each line is listed under **Measurements** in the right-hand panel: click one to go to its slice, click ⓧ to delete it, or click **Delete All** (⇧⌘⌫). Opening another scan clears them.
- **Zoom:** pinch on the trackpad, or scroll with the Pan tool. **Reset** goes back to the normal view.
- **See where you are:** the status bar shows which slice you are on, such as "Slice 120 of 240" (in All views, one for each view).
- **Use the right-hand panel:** it shows scan details and the 3D options.
- **Find a scan again quickly:** click **Add to Recent**. It stays in **Recent scans** after you quit. **Remove** only takes it off the list; the scan's files are not touched. If the files are moved or deleted, the scan shows "File not found".

![Choosing a scan from a folder](docs/screenshots/import-picker.jpg)

## Segment a scan on the server

The organs are found by the team's HoloRepository server (`src/server` in this repository), not by the app.

1. Start the server (see its README), on this Mac or another computer on the network.
2. In the app, open **HoloRepository ▸ Settings…** and set the server's address. On this Mac it is `http://127.0.0.1:8000` (**Use This Mac**). Click **Test Connection**.
3. Select a CT scan and click **Segment** (or **File ▸ Segment on Server…**, ⇧⌘U). Optionally tick **Kidney cysts** or **Liver vessels**, then **Send to Server**.

   ![Sending a scan to the server](docs/screenshots/segment-sheet.jpg)

4. The job appears under **Server jobs** in the sidebar, with its place in the queue and the time left. You can keep working meanwhile, or quit: the app checks on the job again next time.
5. When it's done, select the job to see the results. The 3D view shows the server's 3D model of the organs, and the slices show the scan with each organ coloured in, in the same colour as in the model. Click an organ on a slice to see its name in the status bar.

The panel on the right lists the organs found, with the volume the server measured for each (older versions of the server don't send volumes). They are in the same groups as on the server's own viewer: Internal Organs, Blood Vessels, Bones, Muscles, Nervous System and Other Structures, with Vertebrae (top to bottom), Ribs and Lung Lobes as groups inside them. Click an organ to move the crosshair to it, or untick it to hide it on the slices and in the 3D model. A group's tick box hides or shows everything in it, and shows a dash when only some of it is shown. Each organ and group has a slider for how solid it is in the 3D model; a group's slider sets every organ in it, and says Mixed while they differ. The search finds organs and groups by the start of any word ("rib", "left lung"); **Hide All** and **Show All** then act on what it shows. Right-click an organ or group and choose **Show Only** to see just that. Under **View**, **Model opacity** sets how see-through the 3D model is, and **Slice colours** how strongly the organs are coloured in on the slices.

Right-click a job in the sidebar for more:

- **Rename…** gives a finished job a name on the server, so it has that name wherever it is shown, also on other computers using the same server.
- **Remove from List** (or the Remove button, or the Delete key) only takes the job off this Mac's list. Its results stay on the server. For a few seconds afterwards, **Undo** at the bottom of the sidebar puts it back.
- **Delete from Server…** deletes the job, the scan it was sent and all its results from the server. This can't be undone. Your own copy of the scan isn't touched.

![The server's 3D model with tissue textures](docs/screenshots/results-3d.jpg)

Over plain http, the app only talks to a server on this Mac or the local network. Use an https address for anything further away.

## App icon

The icon artwork is `docs/branding/app-icon-source.png`. To change it, replace that file and run `python3 scripts/make_app_icon.py`, which needs Pillow (`pip install pillow`). The script makes every icon size Xcode needs.

## How it works

The window, buttons and Recent scans list are written in Swift (SwiftUI). The scan itself is drawn by [NiiVue](https://niivue.com), a medical image viewer running inside the app. The Windows app can reuse the same viewer, in the `WebViewer/` folder.

The app uses the server's API (`src/server/API contract.md`):

1. **Test Connection** reads `GET /openapi.json` and checks that the server has every route the app needs. The server has no accounts, so there is nothing to sign in to.
2. **Send to Server** uploads the scan with `POST /new-job`: DICOM files as one ZIP, or the NIfTI file as it is, with the model and any add-ons.
3. The app checks `GET /job-status` every few seconds for the queue place and the time left, until the job is done or has failed.
4. It then finds the job's files and name with `GET /records`: the scan as the server read it, the label map (one organ number per voxel), the label table (each organ's name, the organ it belongs to and its volume in mL) and the 3D model in two styles. The app shows the textured one; results from older servers only have the coloured one.
5. Selecting the job downloads those files with `GET /files/{id}`, and the table of where each organ is in the 3D model with `GET /viewer/mesh-parts/{id}`, so single organs can be hidden or made see-through in 3D. The model is then drawn organ by organ, as the server's viewer does: solid organs first, then the see-through ones from the back to the front. Results without a label table use the copy of the server's names in `WebViewer/labels.json`. The 3D model is drawn with the server viewer's own shader and tissue textures, so it looks the same as on the server. On the slices, each organ gets the colour of its tissue in the model, using the server's own rules for which tissue an organ is.
6. **Rename…** sends `PATCH /records/{id}` and **Delete from Server…** sends `DELETE /records/{id}`. When the app starts, it reads `GET /records` once to pick up names given on other computers.

## Folder layout

```
HoloRepository/           The app (Swift)
  App/                    App entry point and menus
  Model/                  Opening scans, Recent scans
  Server/                 Server API client, uploads, server jobs
  Viewer/                 Connects the window to the viewer page
  Views/                  Sidebar, viewer, panel, Settings
WebViewer/                The viewer page: NiiVue and the code that drives it
  textures/               Tissue textures for the 3D models (from the server)
  vendor/                 NiiVue and dcm2niix, with their licences
Config/                   App permissions (entitlements)
docs/                     Screenshots and the icon artwork
scripts/                  Icon and NiiVue update scripts
```

## Privacy

Scans are always read from where they already are, such as a hospital drive or a USB stick. The app never copies them. Recent scans only stores a small bookmark to each scan's location.

A scan leaves the Mac only when you choose **Segment on Server**, and only to the server address you set. DICOM files are sent with their headers, which can include the patient's details; the server keeps the scan and its results. While sending, the app writes the upload to a temporary file and deletes it as soon as the upload ends. The list of server jobs stores only job ids, scan and job names, and statuses.

Results are downloaded from the server each time you open them and are kept in memory only, never saved on the Mac.

## Credits

- [NiiVue](https://github.com/niivue/niivue) draws the scans (BSD 2-Clause licence). [dcm2niix](https://github.com/rordenlab/dcm2niix) converts DICOM for it (BSD licence). Their licences, and those of the libraries bundled inside them, are in `WebViewer/vendor/`.
- The organ names and the tissue textures for the 3D models come from the team's server (`src/server`). The textures were made by the team, with no third-party images (see `WebViewer/textures/CREDITS.md`).
- The screenshots show a scan from the Colorectal-Liver-Metastases collection, used under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/): Simpson, A. L., et al. (2023). *Preoperative CT and Survival Data for Patients Undergoing Resection of Colorectal Liver Metastases (Colorectal-Liver-Metastases)* (Version 2) [Data set]. The Cancer Imaging Archive. https://doi.org/10.7937/QXK2-QG03

## Checks

Every pull request that changes `src/clients/macos` is built on GitHub (`.github/workflows/macos-client.yml`), without code signing.

## Coming next

- Unit tests, run by the same check.
- The vessel add-ons the server is adding (lung, neck, coronary, pulmonary, abdominal and brain vessels).
