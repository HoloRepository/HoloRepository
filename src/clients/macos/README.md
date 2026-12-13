<img src="docs/branding/app-icon-source.png" alt="HoloRepository app icon" width="128">

# HoloRepository for macOS

The macOS app for HoloRepository. It opens CT scans (DICOM or NIfTI) and shows them as 2D slices and a 3D view. It can also send a scan to the HoloRepository server, which finds the organs in it, and show the results.

![The organs the server found in a liver CT: coloured in on the slices, and as a 3D model](docs/screenshots/results.jpg)

## Features

- Open DICOM files, NIfTI files (`.nii`, `.nii.gz`) or a whole folder.
- View the scan as axial, coronal and sagittal slices, or in 3D.
- Adjust brightness and contrast, with sliders, by dragging, or with presets for CT.
- Pan, zoom and measure distances. Delete a measurement, or all of them.
- Show the 3D view as Standard, Bone or Skin, and turn it to look from the front, back, either side, the top or the bottom.
- Open several windows, to look at two scans side by side.
- Every scan you open stays under **Unsegmented Scans** until you segment it; then it's listed once, under **Segmented Scans**. The app remembers where each scan is and never copies it.
- Send a CT scan to the HoloRepository server for segmentation, and follow its progress.
- See the organs the server found: as a 3D model with tissue textures, and coloured in on the slices in the same colours. The organs are listed in groups (organs, vessels, bones and so on, with the vertebrae, ribs and lung lobes in their own groups). Find an organ or group, jump to an organ, hide it on the slices and in 3D, show it on its own, or make it see-through in 3D, one organ or a whole group at a time. Point at an organ to see its name, or click it in the 3D model to find it in the list.
- Rename a finished job, or delete it from the server.

![The app showing a liver CT](docs/screenshots/viewer.jpg)

![Measuring across the liver](docs/screenshots/viewing-tools.jpg)

![3D view with the Bone preset](docs/screenshots/3d-bone.jpg)

## Run it

1. Open `HoloRepository.xcodeproj` in Xcode (version 26 or later, on macOS 15 or later).
2. Press **⌘R**.

## How to use it

- **Open a scan:** click **Open…** or drag files onto the window. If a folder has several scans, pick one from the list. Segmentation files that come with some datasets are skipped, as the app opens CT images only.
- **Change the layout:** use the buttons above the scan (Axial, Coronal, Sagittal, 3D, All views), or ⌘1 to ⌘5.
- **Choose what the mouse does:** Point, Contrast, Pan or Measure. Right-drag always changes contrast.
- **Change brightness and contrast:** use the **Brightness** and **Contrast** sliders in the right-hand panel, drag on the scan with the Contrast tool (or with the right button), or pick a CT preset from **Window**. The sliders follow however you change it.
- **Measure:** pick **Measure** and drag across a slice. Each line is listed under **Measurements** in the right-hand panel: click one to go to its slice, click ⓧ to delete it, or click **Delete All** (⇧⌘⌫). Opening another scan clears them.
- **Zoom:** pinch on the trackpad, or scroll with the Pan tool. **Reset** goes back to the normal view.
- **Turn the 3D view:** drag it, or use the **Look from** buttons in the right-hand panel (Front, Back, Left, Right, Top, Bottom; ⌃⌘1 to ⌃⌘6). Left and right are the patient's.
- **Look at two scans at once:** **File ▸ New Window** (⌘N). Each window shows its own scan; both scan lists are the same in every window.
- **See where you are:** the status bar shows which slice you are on, such as "Slice 120 of 240" (in All views, one for each view).
- **Use the right-hand panel:** it shows scan details and the 3D options.
- **Find a scan again quickly:** every scan you open goes under **Unsegmented Scans** and stays there after you quit. **Remove** only takes it off the list; the scan's files are not touched. If the files are deleted or put in the Bin, the scan shows "File not found" (a scan you open from the Bin yourself still opens). Files that are only moved or renamed are followed.
- **One place per scan:** once a scan is segmented, it leaves Unsegmented Scans and lives on as its job under **Segmented Scans**. The results hold the same CT, so **Show Without Colours** in the panel (⌥⌘C, or View ▸ Show Without Colours) shows it as the plain scan, and **Show Colours** brings the organs back. Opening a segmented scan's files again goes straight to its results. If you remove its job, the scan leaves the lists too (see below). A job deleted on the server from another computer is different: when its results can't be shown and the server says it no longer has the job, the app takes it off the list, says so, and shows the scan from this Mac under Unsegmented Scans, ready to send again.
- **Get help:** the **HoloRepository** menu (the app's name, in bold) has **About HoloRepository** (the version, a link to the GitHub Page, and the licences of what the app is built with), **HoloRepository Help** (the mouse, the tools and the results in a few lines) and **Keyboard Shortcuts** (⌘/, every shortcut in the app, grouped by what it's for). **Help** (⌘?) searches the menus for any command.

![Choosing a scan from a folder](docs/screenshots/import-picker.jpg)

## Segment a scan on the server

The organs are found by the team's HoloRepository server (`src/server` in this repository), not by the app.

1. Start the server (see its README), on this Mac or another computer on the network.
2. In the app, open **HoloRepository ▸ Settings…** and set the server's address. On this Mac it is `http://127.0.0.1:8000` (**Use This Mac**). Click **Test Connection**.
3. Select a CT scan and click **Segment** (or **File ▸ Segment on Server…**, ⇧⌘U). Optionally tick **Kidney cysts** or **Liver vessels**, then **Send to Server**.

   ![Sending a scan to the server](docs/screenshots/segment-sheet.jpg)

4. The job appears under **Segmented Scans** in the sidebar, with its place in the queue and the time left. You can keep working meanwhile, or quit: the app checks on the job again next time.
5. When it's done, select the job to see the results. The 3D view shows the server's 3D model of the organs, and the slices show the scan with each organ coloured in, in the same colour as in the model. Point at an organ, on a slice or in the 3D model, to see its name next to the pointer (click it on a slice to see it in the status bar too). Click an organ in the 3D model to find it in the list on the right: its groups open, and it is highlighted.

The panel on the right lists the organs found, with the volume the server measured for each (older versions of the server don't send volumes). They are in the same groups as on the server's own viewer: Internal Organs, Blood Vessels, Bones, Muscles, Nervous System and Other Structures, with Vertebrae (top to bottom), Ribs and Lung Lobes as groups inside them. Click an organ to move the crosshair to it, or untick it to hide it on the slices and in the 3D model. A group's tick box hides or shows everything in it, and shows a dash when only some of it is shown. Each organ and group has a slider for how solid it is in the 3D model; a group's slider sets every organ in it, and says Mixed while they differ. The search finds organs and groups by the start of any word ("rib", "left lung"); **Hide All** and **Show All** then act on what it shows. Right-click an organ or group and choose **Show Only** to see just that. Under **View**, **Model opacity** sets how see-through the 3D model is, and **Slice colours** how strongly the organs are coloured in on the slices.

Right-click a job in the sidebar for more:

- **Show Original Scan** shows the scan as it is on this Mac, without the server, when the app still knows where it is. If the server can't be reached, the results view offers the same with **Show Scan from This Mac**.
- **Stop Sending** stops an upload. Once the whole scan has reached the server it can't be stopped any more: the server is already making the job. Quitting while a scan is being sent asks first, for the same reason.
- **Remove from List…** is for a job the server is still working on when that server is gone for good: this Mac stops following it, and the server keeps it.
- **Rename…** gives a finished job a name on the server, so it has that name wherever it is shown, also on other computers using the same server.
- **Delete from Server…** (or the Delete button, or the Delete key) deletes the job, the scan it was sent and all its results from the server, after asking. This can't be undone. Your own copy of the scan isn't touched. A job the server is still working on can be deleted once it's done. So the list only ever holds jobs the server still has, and each one is opened again by its job ID.
- After removing a job (deleting it or **Remove from List…**), the window goes back to "Open a scan" and the scan is not put back under Unsegmented Scans: you removed it on purpose. Open its files again to list it again. A job deleted elsewhere is different: its scan comes back under Unsegmented Scans so you can send it again.

A scan is only sent once to each server. Once it has been segmented, its **Segment** button says **Show Results** and opens that job, as long as the server still has it. If the job was deleted on the server (from another computer, say), the scan is sent again. A scan is matched to its job by what its files hold, not only by where they are: if other files are saved where a scan was (an export saved over an older one, say), they count as a new scan. The other way round works too: moving or renaming a scan's files or folder, even while the app is open, doesn't make it a new scan. Opening it from its new place shows the same entry and its results, and it is never sent twice.

Only the server set in Settings counts: after switching servers, a scan segmented on the old one is listed under Unsegmented Scans again, so it can be sent to the new one. Its job on the old server is kept, and is found again when you switch back.

The app knows a scan by what's in its files (a DICOM series by its series ID, a NIfTI file by its contents), not by where they are. So moving the files, removing the scan from the list and opening it again, or opening a copy all still find the job that's already on the server. Changing the server in **Settings** sends the scan to the new server once. Changing back finds the first job again, and when there are jobs on more than one server, each finished job says which server it's on.

![The server's 3D model with tissue textures](docs/screenshots/results-3d.jpg)

Over plain http, the app only talks to a server on this Mac or the local network. Use an https address for anything further away.

## App icon

The icon artwork is `docs/branding/app-icon-source.png`. To change it, replace that file and run `python3 scripts/make_app_icon.py`, which needs Pillow (`pip install pillow`). The script makes every icon size Xcode needs.

## How it works

The window, buttons and scan lists are written in Swift (SwiftUI). The scan itself is drawn by [NiiVue](https://niivue.com), a medical image viewer running inside the app. The Windows app can reuse the same viewer, in the `WebViewer/` folder. [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) explains how the pieces fit together.

The app uses the server's API (`src/server/API contract.md`):

1. **Test Connection** reads `GET /openapi.json` and checks that the server has every route the app needs. The server has no accounts, so there is nothing to sign in to.
2. **Send to Server** uploads the scan with `POST /new-job`: DICOM files as one ZIP, or the NIfTI file as it is, with the model and any add-ons.
3. The app checks `GET /job-status` every few seconds for the queue place and the time left, until the job is done or has failed. If the server can't be reached, it checks less and less often (up to once a minute) until it answers again. A job is only marked failed when the server says it has no such job.
4. It then finds the job's files and name with `GET /records`: the scan as the server read it, the label map (one organ number per voxel), the label table (each organ's name, the organ it belongs to and its volume in mL) and the 3D model in two styles. The app shows the textured one; results from older servers only have the coloured one.
5. Selecting the job downloads those files with `GET /files/{id}`, and the table of where each organ is in the 3D model with `GET /viewer/mesh-parts/{id}`, so single organs can be hidden or made see-through in 3D. The model is then drawn organ by organ, as the server's viewer does: solid organs first, then the see-through ones from the back to the front. Results without a label table use the copy of the server's names in `WebViewer/labels.json`. The 3D model is drawn with the server viewer's own shader and tissue textures, so it looks the same as on the server. On the slices, each organ gets the colour of its tissue in the model, using the server's own rules for which tissue an organ is.
6. **Rename…** sends `PATCH /records/{id}` and **Delete from Server…** sends `DELETE /records/{id}`. When the app starts, it reads `GET /records` once to pick up names given on other computers.

## Folder layout

```
HoloRepository/           The app (Swift)
  App/                    App entry point and menus
  Model/                  Opening scans, the list of scans
  Server/                 Server API client, uploads, server jobs
  Viewer/                 Connects the window to the viewer page
  Views/                  Sidebar, viewer, panel, Settings
WebViewer/                The viewer page: NiiVue and the code that drives it
  textures/               Tissue textures for the 3D models (from the server)
  vendor/                 NiiVue and dcm2niix, with their licences
HoloRepositoryTests/      The app's tests, with a pretend server
WebViewerTests/           Tests for the viewer page's JavaScript
Config/                   App permissions (entitlements)
docs/                     ARCHITECTURE.md (how the code fits together), screenshots, the icon artwork
scripts/                  Icon and NiiVue update scripts, and the coverage check
```

## Privacy

Scans are always read from where they already are, such as a hospital drive or a USB stick. The app never copies them. The list of scans only stores a small bookmark to each scan's location.

A scan leaves the Mac only when you choose **Segment on Server**, and only to the server address you set. DICOM files are sent with their headers, which can include the patient's details; the server keeps the scan and its results. The upload is read straight from the scan's files while it is sent, so no copy of the scan is written anywhere on the Mac, and even a large scan uses little memory. The list of server jobs stores only job ids, scan and job names, and statuses.

Results are downloaded from the server and kept in memory only, never saved on the Mac. The last two scans and the last two results opened stay in memory while the app is open (up to 400 MB in all), so switching between them is quick.

## Credits

- [NiiVue](https://github.com/niivue/niivue) draws the scans (BSD 2-Clause licence). [dcm2niix](https://github.com/rordenlab/dcm2niix) converts DICOM for it (BSD licence). Their licences, and those of the libraries bundled inside them, are in `WebViewer/vendor/`, and in the app under **About HoloRepository**.
- The organ names and the tissue textures for the 3D models come from the team's server (`src/server`). The textures were made by the team, with no third-party images (see `WebViewer/textures/CREDITS.md`).
- The screenshots show a scan from the Colorectal-Liver-Metastases collection, used under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/): Simpson, A. L., et al. (2023). *Preoperative CT and Survival Data for Patients Undergoing Resection of Colorectal Liver Metastases (Colorectal-Liver-Metastases)* (Version 2) [Data set]. The Cancer Imaging Archive. https://doi.org/10.7937/QXK2-QG03

## Tests

The app's tests are in `HoloRepositoryTests/` and use Swift Testing. Run them in Xcode with **⌘U**, or:

```bash
xcodebuild test -project HoloRepository.xcodeproj -scheme HoloRepository -destination "platform=macOS"
```

They check:

- telling scans apart by what their files hold, and finding a scan's server job again;
- the list of scans: keeping it after a restart, following files that are moved or renamed, and treating files put in the Bin as deleted;
- reading DICOM headers (every encoding the app reads, and broken or cut-off files) and grouping files into scans, with segmentation files skipped;
- the requests sent to the server and how its replies and errors are read, against a pretend server inside the tests, so no server has to be running;
- sending a scan and following its job: the upload, waiting, results, a server that stops answering, renaming and deleting jobs;
- the upload: the form, and the ZIP of DICOM files, which Python's `zipfile` (what the server uses) must open with every file's bytes unchanged;
- what each window does: opening scans (one, several, dropped, moved, gone), which scans can be segmented, removing and renaming;
- the viewer page itself, run in a hidden web view: opening NIfTI and DICOM scans, server results and their organs, the view controls, drag and drop, and the page stopping while it opens a scan;
- the files the page reads, and that it can't read anything outside its own folder;
- the organ list's groups, their order, and search.

The ZIP check needs Python 3 from python.org or Homebrew, and is skipped without it. The tests run inside the app's sandbox, where Xcode's own `/usr/bin/python3` won't start.

The tests run inside the app, which then keeps its lists in a throwaway folder, so running them never changes your own lists of scans and jobs.

The viewer page's own logic (organ names, tissues and colours, what is kept in memory, the readout under the viewer, downloads) is in small JavaScript files in `WebViewer/`, tested in `WebViewerTests/` with Node's built-in test runner. With Node 22.8 or later:

```bash
cd WebViewerTests && npm test
```

Every pull request that changes `src/clients/macos` is built and tested on GitHub (`.github/workflows/macos-client.yml`). The tests must run at least 80% of the app's logic (`Model/`, `Server/` and `Viewer/`) and of the page's JavaScript, or the check fails. The screens aren't counted. To see the app's numbers yourself (Xcode won't write over results from an earlier run, so they are removed first):

```bash
rm -rf build/Tests.xcresult
```

```bash
xcodebuild test -project HoloRepository.xcodeproj -scheme HoloRepository -destination "platform=macOS" -enableCodeCoverage YES -resultBundlePath build/Tests.xcresult
```

```bash
scripts/check-coverage.sh build/Tests.xcresult
```

## Coming next

- A server status dot, your own names for scans, and a window listing every job on the server.
- The add-ons the server is adding: blood vessels, heart chambers, brain regions, optic nerves and more.
