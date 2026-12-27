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
- See the organs the server found: as a 3D model with tissue textures, and coloured in on the slices in the same colours. The organs are listed in groups (organs, vessels, bones and so on, with the vertebrae, ribs and lung lobes in their own groups). Find an organ or group, jump to an organ, hide it on the slices and in 3D, show it on its own, or make it see-through in 3D, one organ or a whole group at a time. Point at an organ to see its name at the bottom of the view, or click it in the 3D model to find it in the list.
- Rename a scan or any job: the name is the same everywhere the app shows it, and on the server. Remove a job from this Mac's list, or delete it from the server.
- See at a glance whether the server answers: a dot with its name at the bottom of the sidebar.
- Browse every finished job on the server, also ones sent from other computers, and open one in the app.

![The app showing a liver CT](docs/screenshots/viewer.jpg)

![Measuring across the liver](docs/screenshots/viewing-tools.jpg)

![3D view with the Bone preset](docs/screenshots/3d-bone.jpg)

## Run it

1. Open `HoloRepository.xcodeproj` in Xcode (version 26 or later, on macOS 15 or later).
2. Press **⌘R**.

## How to use it

- **Open a scan:** click **Open…** at the bottom of the sidebar, choose **File ▸ Open Scan…** (⌘O), or drag files onto the window. While a scan is being read, these wait: the buttons are greyed out and a drop is refused. If a folder has several scans, pick one from the list. Segmentation files that come with some datasets are skipped, as the app opens CT images only.
- **Change the layout:** use the buttons above the scan (Axial, Coronal, Sagittal, 3D, All views), or ⌘1 to ⌘5.
- **Choose what the mouse does:** Point, Pan or Measure (⌥⌘1 to ⌥⌘3). Right-drag always changes brightness and contrast.
- **Change brightness and contrast:** use the **Brightness** and **Contrast** sliders in the right-hand panel, drag on the scan with the right button, or pick a CT preset from **Window**. The sliders follow however you change it.
- **Measure:** pick **Measure** and drag across a slice. Each line is listed under **Measurements** in the right-hand panel: click one to go to its slice, click ⓧ to delete it, or click **Delete All** (⇧⌘⌫). Opening another scan clears them.
- **Zoom:** pinch on the trackpad, or scroll with the Pan tool. **Reset** goes back to the normal view.
- **Turn the 3D view:** drag it, or use the **Look from** buttons in the right-hand panel (Front, Back, Left, Right, Top, Bottom; ⌃⌘1 to ⌃⌘6). Left and right are the patient's.
- **Move the 3D view:** with the Pan tool, dragging the 3D view slides the model instead of turning it, so after zooming in on a tall scan you can bring the part you want, such as the lungs, to the middle. **Reset** puts it back.
- **Look at two scans at once:** **File ▸ New Window** (⌘N). Each window shows its own scan; both scan lists are the same in every window.
- **See where you are:** the status bar shows which slice you are on, such as "Slice 120 of 240" (in All views, one for each view).
- **Use the right-hand panel:** it shows scan details and the 3D options.
- **Find a scan again quickly:** every scan you open goes under **Unsegmented Scans** and stays there after you quit. **Remove** only takes it off the list; the scan's files are not touched. If the files are deleted or put in the Bin, the scan shows "File not found" (a scan you open from the Bin yourself still opens). Files that are only moved or renamed are followed.
- **Put the lists in your own order:** drag a scan up or down under **Unsegmented Scans**, or a job under **Segmented Scans**. Each stays in its own list (a scan never becomes a job by dragging), and the order is kept after you quit. A newly opened scan, a newly sent job, or a job added from **Browse Server…** goes on top. Dragging works while a job is being segmented too.
- **One place per scan:** once a scan is segmented, it leaves Unsegmented Scans and lives on as its job under **Segmented Scans**. The results hold the same CT, so **Show Without Colours** in the panel (⌥⌘C, or View ▸ Show Without Colours) shows it as the plain scan, and **Show Colours** brings the organs back. Opening a segmented scan's files again goes straight to its results. If you remove its job, the scan leaves the lists too (see below). A job deleted on the server from another computer is different: when its results can't be shown and the server says it no longer has the job, the app takes it off the list, says so, and shows the scan from this Mac under Unsegmented Scans, ready to send again.
- **Give a scan your own name:** choose **Rename…** on a scan or a job in the sidebar. A scan you haven't renamed has a name the app made up, such as "CT · Chest". Once you rename a scan, that name is yours: it is kept when the scan is segmented, and sent to the server once its job is done (see below). A scan and its jobs always share one name, so renaming either renames the other, in the sidebar, every window, the panel, Browse Server… and on the server. Only the scan's files on this Mac keep their own name.
- **Get help:** the **HoloRepository** menu (the app's name, in bold) has **About HoloRepository** (the version, a link to the GitHub Page, and the licences of what the app is built with), **HoloRepository Help** (the mouse, the tools and the results in a few lines) and **Keyboard Shortcuts** (⌘/, every shortcut in the app, grouped by what it's for). **Help** (⌘?) searches the menus for any command.

![Choosing a scan from a folder](docs/screenshots/import-picker.jpg)

## Segment a scan on the server

The organs are found by the team's HoloRepository server (`src/server` in this repository), not by the app.

1. Start the server (see its README), on this Mac or another computer on the network.
2. In the app, open **HoloRepository ▸ Settings…** and set the server's address. On this Mac it is `http://127.0.0.1:8000` (**Use This Mac**). Click **Test Connection**.
3. Select a CT scan and click **Segment** (or **File ▸ Segment on Server…**, ⇧⌘U). Optionally tick add-ons under **Also find**, then **Send to Server**. There are 12, in two groups: **Blood vessels and heart** (liver vessels, heart chambers, lung arteries and veins, neck arteries and veins, coronary arteries, abdominal arteries, brain venous sinuses) and **Other structures** (kidney cysts, airway wall, larynx, brain regions, eyes and glands). Five are marked * (heart chambers, coronary arteries, abdominal arteries, brain venous sinuses and brain regions): they need a TotalSegmentator licence on the server, and the server skips them without one. If the scan was sent from another window meanwhile, or removed from the list, it isn't sent, and the app says why.

   ![Sending a scan to the server](docs/screenshots/segment-sheet.jpg)

   A DICOM folder of more than 65,534 files isn't sent, as it doesn't fit in one upload. The server has its own limit too (50,000 files unless it is set otherwise), and says so after the upload. Choose a folder with only the series you want segmented.

4. The job appears under **Segmented Scans** in the sidebar, with its place in the queue and the time left. You can keep working meanwhile, or quit: the app checks on the job again next time.
5. When it's done, select the job to see the results. The 3D view shows the server's 3D model of the organs, and the slices show the scan with each organ coloured in, in the same colour as in the model. Point at an organ, on a slice or in the 3D model, to see its name at the bottom of the view the pointer is in (click it on a slice to see it in the status bar too). The name goes when the view changes under a resting pointer (Reset, Look from, another layout, or hiding, fading or going to an organ), and comes back when you move the pointer. Click an organ in the 3D model to find it in the list on the right: its groups open, and it is highlighted.

The dot at the bottom of the sidebar shows whether the server answers: green when it does, orange when it can't be reached (hover over it to see why), grey while the app checks. It's checked at launch, right after you change Settings and every 30 seconds, and **Test Connection** in Settings updates it too, so the two always agree. Click it to open Settings. With the address in Settings left empty, it says **No server set**; an address the app can't use is shown as you typed it.

If you gave a scan your own name before sending it, the job has that name, and when the job finishes the app sends the name to the server once, like **Rename…** does. A name the app made up is never sent. If the server refuses the name, it is kept in the app only. If the server can't be reached, or has a fault, the app tries again later. Renaming a scan whose job is still being sent or segmented renames that job too; renaming one whose job is done renames the job on the server straight away, like **Rename…** on the job. If that server doesn't answer, the app says so and gives the job the name once it does. A job on another server than the one in Settings gets the name the next time the app reaches that server.

Names, for scans and jobs alike, can be at most 100 characters, the server's limit. They are counted as the server counts them, so some emoji count as two or more.

**Browse Server…** (the button at the bottom of the sidebar, or **File ▸ Browse Server…**, ⇧⌘B) opens a window listing every finished job on the server in Settings, newest first. Its title bar names the server, and the list changes to the new server's once you stop typing a new address in Settings. Jobs this Mac sent say **From this Mac** (not ones you added from the list); one with no name on the server shows the name this Mac gives it, and a name still waiting to reach the server shows at once. Search by name or job ID in the field at the top (⌘F), and click **Refresh** to ask the server again. A job you delete or rename in the sidebar changes in the list at once, even while the list is being fetched. Double-click a job, or select it and click **Open**, to add it to **Segmented Scans** and show it; its row says "added from the server" where a sent job shows its time, and the panel says **Added: From the server's list**. A job with no results is greyed out and can't be opened. A job this Mac sent that the server has finished opens straight away, even if this Mac hadn't heard it was done yet. A finished job you took off the list with **Remove from List** comes back as this Mac's, with its name and scan, so it still says **From this Mac** and can still be deleted from the server. Jobs opened before a main window is open all open in the window that appears. A job a newer version of the app saved on this Mac isn't added again; the app says so. **File ▸ Open Scan…** (⌘O) with this window in front opens the scan in the main window that was in front last.

![Browse Server: every finished job on the server, with search](docs/screenshots/browse-server.jpg)

The panel on the right lists the organs found, with the volume the server measured for each (older versions of the server don't send volumes). They are grouped by the tissue the result's label table gives each organ, as on the server's own viewer: Internal Organs, Blood Vessels, Bones, Muscles, Nervous System and Other Structures (an organ with no tissue, or one the app doesn't know, goes under Other Structures and gets its colour), with Vertebrae (top to bottom), Ribs and Lung Lobes as groups inside them. Click an organ to move the crosshair to it, or untick it to hide it on the slices and in the 3D model. A group's tick box hides or shows everything in it, and shows a dash when only some of it is shown. Each organ and group has a slider for how solid it is in the 3D model; a group's slider sets every organ in it, and says Mixed while they differ. The search finds organs and groups by the start of any word ("rib", "left lung"); **Hide All** and **Show All** then act on what it shows. **Show All** also makes see-through organs solid again. Right-click an organ or group and choose **Show Only** to see just that. Under **View**, **Model opacity** sets how see-through the 3D model is, and **Slice colours** how strongly the organs are coloured in on the slices.

Right-click a job in the sidebar for more:

- **Show Original Scan** shows the scan as it is on this Mac, without the server, when the app still knows where it is. If the server can't be reached, the results view offers the same with **Show Scan from This Mac**.
- **Stop Sending** stops an upload. Once the whole scan has reached the server it can't be stopped any more: the server is already making the job. Quitting while a scan is being sent asks first, for the same reason.
- **Remove from List…** is for a job the server is still working on when that server is gone for good: this Mac stops following it, and the server keeps it. A job that was never sent (its upload failed) has **Remove from List** instead, which only takes it off the list; its scan stays under Unsegmented Scans, to send again. If the whole scan had reached the server before the reply was lost, the server may have made the job anyway: its tooltip says to check **Browse Server…** before sending it again. A scan the server refused (not a CT, say) says the server's reason; a scan too large says "The scan is too large for this server" with the reason.
- **Rename…** is on every job, and renames its scan on this Mac too. A finished job is renamed on the server at once, so it has that name wherever it is shown, also on other computers using the same server. A job still being sent, waiting or being segmented takes the name now and gives it to the server when it is done. A job that failed is renamed in this app only: the server renames only finished jobs. A job added from Browse Server… is someone else's, but names on the server are shared, so renaming it renames it on the server for everyone (the rename box says so). If the server no longer has the job (it was deleted from another computer), the app says so and takes it off the list. A name that can't reach the server yet (it is off, or not the one in Settings) is shown at once everywhere: in the sidebar, the window's title, the panel and Browse Server…. If you rename twice quickly, the second name is the one kept.
- A finished job this Mac sent has two ways to go: **Remove from List** only takes it off this Mac's list (the server keeps it, and **Browse Server…** brings it back), and **Delete from Server…** deletes the job, the scan it was sent and all its results from the server, for everyone, after asking. This can't be undone. Your own copy of the scan isn't touched either way. If a finished job is deleted on the server from another computer, the app notices at its next check, takes it off the list and says so. A failed job the server knows has **Delete from Server…** only. A job the server is still working on can be deleted once it's done.
- A job added from **Browse Server…** was sent from another computer, so it can't be deleted from the server here: it only has **Remove from List**, which takes it off at once (one click in Browse Server… brings it back).
- Every job can be selected, so the button at the bottom of the sidebar and the Delete key work on any of them, without a mouse: **Stop Sending**, **Remove…**, **Remove** or **Delete**, as above. For a finished job this Mac sent, they ask how: **Remove from List** (the default), **Delete from Server…** or **Cancel**. The Delete key asks before it stops sending a scan. A selected job without results says what it is doing (sending, waiting, being segmented) or why it failed.
- After removing a finished job (from the list or from the server), the window goes back to "Open a scan" and the scan is not put back under Unsegmented Scans: you removed it on purpose. Open its files again to list it again. A failed job's scan was never hidden, so it stays under Unsegmented Scans, and so does the scan of a job on another server than the one in Settings. A job deleted elsewhere is different: its scan comes back under Unsegmented Scans so you can send it again. Removing a scan from Unsegmented Scans never asks: it only takes it off the list.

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
2. **Send to Server** uploads the scan with `POST /new-job`: DICOM files as one ZIP, or the NIfTI file as it is, with the model and any add-ons (the 12 listed above, sent by their names).
3. The app checks `GET /job-status` every few seconds for the queue place and the time left, until the job is done or has failed. If the server can't be reached, it checks less and less often (up to once a minute) until it answers again. A job is only marked failed when the server says it has no such job. The app tells errors apart by the `code` the server sends with them (such as `job_not_found` or `scan_too_large`), never by the wording of the message. An error with no code, from a proxy or an older server, is never taken as "the job is gone".
4. It then finds the job's files and name with `GET /records`: the scan as the server read it, the label map (one organ number per voxel), the label table (each organ's name, the organ it belongs to and its volume in mL) and the textured 3D model. A result that lists only a coloured model (from an older server) shows its slices with no 3D model. The app has no list of organ names of its own: a label missing from the result's table is shown as "Structure 7" (its number).
5. Selecting the job downloads those files with `GET /files/{id}`, and the table of where each organ is in the 3D model (the record's `mesh_parts` file, from the same route), so single organs can be hidden or made see-through in 3D. The model is then drawn organ by organ, as the server's viewer does: solid organs first, then the see-through ones from the back to the front. The 3D model is drawn with the server viewer's own shader and tissue textures, so it looks the same as on the server. On the slices, each organ gets the colour of its tissue in the model, the tissue being the one the label table gives it.
6. **Rename…** sends `PATCH /records/{id}` and **Delete from Server…** sends `DELETE /records/{id}`. When the app starts, it reads `GET /records` once to pick up names given on other computers. When a job finishes and its scan has a name you chose, the same `PATCH /records/{id}` sends that name once. **Browse Server…** reads `GET /records` for the list of jobs.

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
- The organ names (in each result's label table) and the tissue textures for the 3D models come from the team's server (`src/server`). The textures were made by the team, with no third-party images (see `WebViewer/textures/CREDITS.md`).
- The screenshots show a scan from the Colorectal-Liver-Metastases collection, used under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/): Simpson, A. L., et al. (2023). *Preoperative CT and Survival Data for Patients Undergoing Resection of Colorectal Liver Metastases (Colorectal-Liver-Metastases)* (Version 2) [Data set]. The Cancer Imaging Archive. https://doi.org/10.7937/QXK2-QG03

## Tests

The app's tests are in `HoloRepositoryTests/` and use Swift Testing. Run them in Xcode with **⌘U**, or:

```bash
xcodebuild test -project HoloRepository.xcodeproj -scheme HoloRepository -destination "platform=macOS"
```

They check:

- telling scans apart by what their files hold, and finding a scan's server job again;
- the list of scans: keeping it after a restart, following files that are moved or renamed, treating files put in the Bin as deleted, and opening a scan's files only while it is shown or sent;
- the saved lists: an entry from a newer version of the app is skipped, and kept in the file; a file that can't be read as a list at all is kept beside it (`server-jobs.unreadable.json`, say) before anything is saved;
- reading DICOM headers (every encoding the app reads, and broken or cut-off files) and grouping files into scans, with segmentation files skipped;
- the requests sent to the server and how its replies and errors are read, against a pretend server inside the tests, so no server has to be running;
- sending a scan and following its job: the upload, waiting, results, a check that changes nothing shown leaving the list alone, a server that stops answering, renaming jobs in every state, and deleting them (never one added from the server);
- scan names: only a name you chose is sent to the server, once, after the job finishes, and is tried again when the server is down;
- the server status dot: connected, can't be reached (with the reason) and checking, checks after Settings change, and Settings' Test Connection showing on it;
- Browse Server…: the list of jobs on the server, which have results to open, search, and adding a job to Segmented Scans;
- the upload: the form, a DICOM folder with too many files for one ZIP refused before it is sent, and the ZIP of DICOM files, which Python's `zipfile` (what the server uses) must open with every file's bytes unchanged;
- what each window does: opening scans (one, several, dropped, moved, gone), which scans can be segmented, removing jobs from the list or the server, and renaming, with a scan and its jobs sharing one name;
- the viewer page itself, run in a hidden web view: opening NIfTI and DICOM scans, server results and their organs, the view controls, Pan in 3D, finding the organ under the pointer and naming it, not keeping files already closed, drag and drop, the page stopping while it opens a scan, losing its drawing, and never being reloaded;
- the files the page reads, and that it can't read anything outside its own folder;
- the organ list's groups, their order, and search.

The ZIP check needs Python 3 from python.org or Homebrew, and is skipped without it. The tests run inside the app's sandbox, where Xcode's own `/usr/bin/python3` won't start.

The tests run inside the app, which then keeps its lists in a throwaway folder and doesn't check the server in your Settings, so running them never changes your own lists of scans and jobs.

The viewer page's own logic (organ names, tissues and colours, what is kept in memory, the readout under the viewer, downloads, the mouse tools, starting the page, the guards against the page being reloaded or losing its drawing) is in small JavaScript files in `WebViewer/`, tested in `WebViewerTests/` with Node's built-in test runner. With Node 22.8 or later:

```bash
cd WebViewerTests && npm test
```

Every pull request that changes `src/clients/macos` is built and tested on GitHub (`.github/workflows/macos-client.yml`). The tests must run at least 80% of the app's logic (`Model/`, `Server/` and `Viewer/`) and of the page's small JavaScript files (not `viewer.js` itself, which needs NiiVue and a page; the viewer tests above run it), or the check fails. The screens aren't counted. To see the app's numbers yourself (Xcode won't write over results from an earlier run, so they are removed first):

```bash
rm -rf build/Tests.xcresult
```

```bash
xcodebuild test -project HoloRepository.xcodeproj -scheme HoloRepository -destination "platform=macOS" -enableCodeCoverage YES -resultBundlePath build/Tests.xcresult
```

```bash
scripts/check-coverage.sh build/Tests.xcresult
```

