# How the macOS app works

A short map of the code, for anyone changing it. What the app does and how to use it is in the [README](../README.md), which also has the [folder layout](../README.md#folder-layout) and the [server API steps](../README.md#how-it-works). They aren't repeated here.

## The pieces

The app is a SwiftUI app with a web page in the middle of each window. The page draws the scans with [NiiVue](https://github.com/niivue/niivue) (WebGL); everything around it is SwiftUI.

| Piece | Where | What it does |
| --- | --- | --- |
| `HoloRepositoryApp` | `App/` | Starts the app, makes the shared lists and the windows, and builds the menus. |
| `RecentScans` | `Model/` | Every scan opened, saved as bookmarks to where each scan is. The sidebar lists those with no finished job as Unsegmented Scans (`AppModel.unsegmentedScans`); a segmented one is shown only as its job. Shared by every window. |
| `ServerJobs` | `Server/` | Scans sent to the server, saved with their server ids. Checks on waiting jobs every few seconds. Shared by every window. |
| `AppModel` | `Model/` | One per window. What the window shows, opening files (each goes straight into the list, or to its results if it was segmented) and sending scans. |
| `ViewerController` | `Viewer/` | One per window. Owns the window's web view and is the only code that talks to the page. |
| `ViewerSchemeHandler` | `Viewer/` | Serves the page, and the scan's files, over a private `holo://` address. |
| `viewer.js` | `WebViewer/` | The page's code: loads scans and results into NiiVue and does what the app asks. Its logic that needs no page or NiiVue is in small files beside it (`labels.js`, `memory.js`, `meshParts.js`, `readout.js`, `downloads.js`), so it can be tested on its own. |
| Views | `Views/` | Sidebar, toolbar, the panel on the right, the status bar, Settings, About and Help. |

Each window has its own `AppModel` and `ViewerController`, and so its own web view: two windows can show two scans at once. The scan list and server jobs are shared, so a scan added or a job sent in one window shows in every window. When one window removes or renames something another shows, the other catches up (`AppModel.listsChanged`).

## How Swift and the page talk

- **Swift → page:** `ViewerController.call(...)` runs a function of `window.holo` in the page, such as `window.holo.setLayout(3)` or `window.holo.setHiddenOrgans([5, 12])`. Every `window.holo` function is at the end of `viewer.js`.
- **Page → Swift:** the page sends messages like `{ type: "loaded", … }` with `native(...)`, and `ViewerController.handle(_:)` reads them. The main ones are `ready`, `progress`, `loaded`, `error`, `location` (the crosshair moved), `window` (brightness and contrast changed), `measurements` and `organClicked`.
- **Files:** the page can't read files on the Mac itself. Swift `publish`es the files of the scan being opened under a random address, and the page `fetch`es them. Nothing else on the Mac can be read.
- **Loads:** each load has a number. Messages from an older load (the user picked another scan meanwhile) are ignored on both sides, so a slow scan never shows up after the user moved on.
- If the page's process stops (for example it ran out of memory), the controller reloads the page and the scan that was on screen.

## Opening a scan

1. **Open…**, a drag or a Recent scan gives `AppModel` some files or folders.
2. `ScanImporter` finds the scans in them (reading only DICOM headers, in the background). If there are several, the user picks one.
3. `ViewerController.load` publishes the scan's files and calls `window.holo.loadScan`.
4. The page reads the files. DICOM is turned into one volume by dcm2niix (WebAssembly) first; the last two converted scans are kept in memory, so switching back is quick. The converter is ended after each scan, so its memory is given back. Local files reach the page through `ViewerSchemeHandler` in 8 MB pieces, read off the main thread.
5. NiiVue shows the volume, and the page sends `loaded` with its size and value range. The panel and the status bar fill in.

## Sending a scan to the server

0. First, `AppModel.existingJob(for:)` looks for a job this scan was already sent in, to the server set in Settings (`ServerClient.sameServer`, so "localhost" and "127.0.0.1" count as one). A job matches by the scan's id in the list or by its *content id* (`ScanContent` in `Scan.swift`: a DICOM series' Series Instance UID and file count, or a NIfTI file's size and a hash of a megabyte at its start, middle and end), which is checked again each time a scan is opened. Matching is by content first (`ServerJob.isFor`), so other files saved at a scan's old place don't pick up its results, which each job saves as `scanContentID`. So a scan that was moved, removed and opened again, or copied, still finds its job, and the button says **Show Results** instead of sending a second copy. Scans and jobs saved before content ids get theirs after launch.
1. **Segment** opens the send sheet. `ServerJobs.send` streams the scan straight from its files (`UploadPackage` and `UploadSender`): DICOM as one uncompressed ZIP made while it is sent, NIfTI as it is, named `scan.zip` or `scan.nii(.gz)`. Nothing is copied on the Mac. Once the whole body has been sent the upload can't be stopped, and a lost reply says the server may still have the job.
2. The job is saved and checked every two seconds until it's done or has failed, even after the app restarts. A job whose server doesn't answer is checked less and less often (up to once a minute). Only the server's own "No job" reply marks it failed. `GET /records` lists every job, so its answer is shared by checks close together.
3. When it's done, `ServerJobs` gets the list of its files. If a finished job's results later fail to load and `GET /records` no longer lists it (deleted from another computer), `AppModel.resultsFailed` drops it, so its scan is listed as unsegmented again. When the user removes a job (`deleteJobFromServer`, `dropJob`), `AppModel.forget(_:)` also forgets the scan it was sent for, unless another job or an upload still needs it, so it doesn't come back under Unsegmented Scans.
4. Selecting the job calls `ViewerController.loadResult`. The page downloads the CT, the label map, the label table, the 3D model and the table of where each organ is in the model, all at once and into memory. The last two results stay in memory (within 400 MB, shared with converted DICOM scans), keyed by server and job ID.
5. The page finds each organ in the label map (its centre, for Go to) and sends the list with `loaded`. The panel groups it (`OrganGroups.swift`).
6. The 3D model is drawn organ by organ, so each can be hidden or faded (the `nv.drawMesh3D` override in `viewer.js`). Pointing at an organ names it; clicking one in 3D finds it again by drawing the model once more off screen, with each pixel holding the vertex drawn there (`pickModelOrgan`).

## What is saved

In the app's own folder (`~/Library/Containers/uk.ac.ucl.holorepository2027.macos/Data/Library/Application Support/HoloRepository2027/`, see `SavedLists`):

- `recent-scans.json`: each Recent scan's name, details and a bookmark to its files. Never the scan itself.
- `server-jobs.json`: each job's ids, names, status and server address.

Scans are never copied, and results are kept in memory only. Each scan is remembered by security-scoped bookmarks, which follow files that are moved or renamed. `RecentScans.wasBinned` treats files put in the Bin after the bookmark was made as deleted, since a bookmark would follow them there too. The folder and bundle id still say 2027 so the lists from before the app was renamed carry over.

## Good to know

- **NiiVue's own keys and double-clicks** that would change the view behind the app's back are turned off or narrowed at the top of `viewer.js`.
- **The textures** in `WebViewer/textures/` and the tissue rules in `labels.js` (`TISSUE_WORDS`) are copies of the server's, so results look the same on both. When the server's change, copy them again.
- **The tests** run inside the app (it is their host), so `@testable import HoloRepository` reaches its code. `SavedLists` then keeps the lists in a throwaway folder. Requests to the server go to `PretendServer`, a `URLProtocol` that answers for `127.0.0.1:59999` in place of a server. The app's own URL sessions (the upload's, and the page's downloads of results) put it in front of the network through `ServerClient.testProtocols`, which is always empty in the app. A few seams let the tests run without touching the user's setup: `AppModel.serverAddress` (the tests give their own instead of the one in Settings) and the `ServerJobs` waiting times, which the tests shorten.
- **The page tests** (`ViewerPageTests`, `AppModelTests`) put a real `ViewerController` in a window that is never shown, and wait for the page to be ready. They read what the page sends back, so they check the page and NiiVue too. The page stopping is tested by calling the web view's `webViewWebContentProcessDidTerminate` as WebKit would. The page's own logic is also tested with Node in `WebViewerTests/` (`npm test`).
- **Coverage:** GitHub fails the check when the tests run less than 80% of the app's logic (`scripts/check-coverage.sh`, counting `Model/`, `Server/` and `Viewer/`) or of the page's small JavaScript files (`WebViewerTests/package.json`). Every change comes with its tests.
- **Updating NiiVue:** `scripts/update-niivue.sh` rebuilds `WebViewer/vendor/niivue/niivue.js`. The app uses NiiVue internals (`drawMesh3D`, `uiData`, `inRenderTile`, `canvasPos2frac`), so check those still exist after an update.
