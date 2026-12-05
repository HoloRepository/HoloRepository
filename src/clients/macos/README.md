<img src="docs/branding/app-icon-source.png" alt="HoloRepository app icon" width="128">

# HoloRepository for macOS

The macOS app for HoloRepository2027. It opens CT and MR scans (DICOM or NIfTI) and shows them as 2D slices and a 3D view. It can also send a CT scan to the HoloRepository server, which finds the organs in it, and show the results.

![The organs the server found in a liver CT: coloured in on the slices, and as a 3D model](docs/screenshots/results.jpg)

## Features

- Open DICOM files, NIfTI files (`.nii`, `.nii.gz`) or a whole folder.
- View the scan as axial, coronal and sagittal slices, or in 3D.
- Adjust brightness and contrast, with presets for CT.
- Pan, zoom and measure distances.
- Show the 3D view as Standard, Bone or Skin.
- Keep a list of recent scans for quick access. The app remembers where each scan is and never copies it.
- Send a CT scan to the HoloRepository server for segmentation, and follow its progress.
- See the organs the server found: coloured in on the slices, and as a 3D model with tissue textures. Find an organ, jump to it, hide it on the slices and in 3D, or show it on its own.

![The app showing a liver CT](docs/screenshots/viewer.jpg)

![Measuring across the liver](docs/screenshots/viewing-tools.jpg)

![3D view with the Bone preset](docs/screenshots/3d-bone.jpg)

## Run it

1. Open `HoloRepository2027.xcodeproj` in Xcode (version 26 or later, on macOS 15 or later).
2. Press **⌘R**.

## How to use it

- **Open a scan:** click **Open…** or drag files onto the window. If a folder has several scans, pick one from the list.
- **Change the layout:** use the buttons above the scan (Axial, Coronal, Sagittal, All views, 3D).
- **Choose what the mouse does:** Point, Contrast, Pan or Measure. Right-drag always changes contrast.
- **Zoom:** pinch on the trackpad, or scroll with the Pan tool. **Reset** goes back to the normal view.
- **Use the right-hand panel:** it shows scan details and the 3D options.
- **Find a scan again quickly:** click **Add to Recent**. It stays in **Recent scans** after you quit. **Remove** only takes it off the list; the scan's files are not touched. If the files are moved or deleted, the scan shows "File not found".

![Choosing a scan from a folder](docs/screenshots/import-picker.jpg)

## Segment a scan on the server

The organs are found by the team's HoloRepository server (`src/server` in this repository), not by the app.

1. Start the server (see its README), on this Mac or another computer on the network.
2. In the app, open **HoloRepository2027 ▸ Settings…** and set the server's address. On this Mac it is `http://127.0.0.1:8000` (**Use This Mac**). Click **Test Connection**.
3. Select a CT scan and click **Segment** (or **File ▸ Segment on Server…**, ⇧⌘U). Optionally tick **Kidney cysts** or **Liver vessels**, then **Send to Server**.

   ![Sending a scan to the server](docs/screenshots/segment-sheet.jpg)

4. The job appears under **Server jobs** in the sidebar, with its place in the queue and the time left. You can keep working meanwhile, or quit: the app checks on the job again next time.
5. When it's done, select the job to see the results. The slices show the scan with each organ coloured in, and the 3D view shows the server's 3D model of the organs. Click an organ on a slice to see its name in the status bar.

The panel on the right lists the organs found, with their volumes. Click one to move the crosshair to it, or untick it to hide it on the slices and in the 3D model. Right-click an organ and choose **Show Only** to see it on its own. You can also switch the 3D model between **Textures** and **Colours**, and change how see-through the model and the organ colours are.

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
4. It then finds the job's files with `GET /records`: the scan as the server read it, the label map (one organ number per voxel) and the 3D model in two styles.
5. Selecting the job downloads those files with `GET /files/{id}`, and the table of where each organ is in the 3D model with `GET /viewer/mesh-parts/{id}`, so single organs can be hidden in 3D. The organ names come from the server's label table, kept in the app as `WebViewer/labels.json`. The 3D model is drawn with the server viewer's own shader and tissue textures, so it looks the same as on the server.

## Folder layout

```
HoloRepository2027/       The app (Swift)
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

A scan leaves the Mac only when you choose **Segment on Server**, and only to the server address you set. DICOM files are sent with their headers, which can include the patient's details; the server keeps the scan and its results. While sending, the app writes the upload to a temporary file and deletes it as soon as the upload ends. The list of server jobs stores only job ids, scan names and statuses.

Results are downloaded from the server each time you open them and are kept in memory only, never saved on the Mac.

## Credits

- [NiiVue](https://github.com/niivue/niivue) draws the scans (BSD 2-Clause licence). [dcm2niix](https://github.com/rordenlab/dcm2niix) converts DICOM for it (BSD licence). Their licences, and those of the libraries bundled inside them, are in `WebViewer/vendor/`.
- The organ names and the tissue textures for the 3D models come from the team's server (`src/server`). The textures were made by the team, with no third-party images (see `WebViewer/textures/CREDITS.md`).
- The screenshots show a scan from the Colorectal-Liver-Metastases collection, used under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/): Simpson, A. L., et al. (2023). *Preoperative CT and Survival Data for Patients Undergoing Resection of Colorectal Liver Metastases (Colorectal-Liver-Metastases)* (Version 2) [Data set]. The Cancer Imaging Archive. https://doi.org/10.7937/QXK2-QG03

## Coming next

- Unit tests.
