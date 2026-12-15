# HoloRepository iOS app: plan

## Overview
- **Purpose:** let a clinician look at the HoloRepository server's CT scans on an iPhone, and let them hand a scan to the patient with a QR code. The patient then sees a simple, plain-language 3D view on their own phone.
- **Platform:** native iOS (Swift / SwiftUI), iPhone, iOS 17+. An Android client with the same features is in `src/clients/android` (see [Android](#android)).
- **Data:** only what the HoloRepository server provides, and what the user does on the phone. The server has no accounts, patients, reports or appointments, so the app has none either.
- **Imaging:** CT only. The server segments CT with NVIDIA NV-Segment-CT and sends a label map, a label table and surface meshes.

The earlier mock-data prototype (sign-in, doctor and patient dashboards, patients, reports, tasks, MDT sessions, appointments) was removed in the redesign: none of it was backed by the server. It is still on the `ios/1-mock-prototype` branch for reference.

---

## Roles
The first screen asks **Doctor** or **Patient**. It is a demo choice, not authentication; the choice is saved, and Settings › "Switch view" changes it.

### Doctor: Scans · Scan QR · Video Meeting · Reports · Settings
| Feature | Status |
| --- | --- |
| Scan list: the server's records, newest first, with name (or short id), search and pull to refresh | Built |
| Server dot: whether the server answers, checked every 30 s | Built |
| Rename and delete a scan on the server (as the desktop apps) | Built |
| Viewer: one large view with an Axial / Coronal / Sagittal / 3D / All switcher | Built |
| 3D: the server's mesh cut into organs; show/hide, isolate, group and structure opacity, tap to name and find in the list; look from each side | Built |
| Structures: groups with parts (vertebrae, ribs, lung lobes, heart), tick boxes, search by word start | Built |
| Slices: brightness and contrast presets; organ colours on or off | Built |
| 2D: the CT (downloaded on first use, with progress) with the label map coloured over it; slice slider; tap to move the crosshair and name the structure | Built |
| Find an organ: search, then highlight it (others dim) and move the slices to it | Built |
| Measure: drag across a slice; the length in mm is drawn on that slice | Built |
| Pin with note: a numbered pin with a short note at the crosshair; shown in 3D and on slices through it | Built |
| Pins and measurements are saved on this phone per scan and come back when the scan is reopened | Built |
| Show QR to patient: a QR code (and share link) for the scan | Built |
| Scan QR: open a scan from a QR code or pasted link | Built |
| Video Meeting tab | Placeholder: says "Coming soon" |
| Reports tab | Placeholder: says "Coming soon" (the server has no reports) |
| Join consultation (a Webex meeting link) | Not built (later, if asked) |
| Clinical notes | Not built: the server has no notes |

### Patient: My scans · Scan QR · Reports · Settings
| Feature | Status |
| --- | --- |
| Scan QR: scan the doctor's QR code (or paste the link); the scan is saved in My scans on this phone | Built |
| My scans: the scans opened on this phone, swipe to remove | Built |
| Guided view: 3D only, main organs first ("Show more" adds bones and muscles), plain-language card, name of the part tapped | Built |
| Reports tab | Placeholder: says "Coming soon" (the server has no reports) |
| Easy-read notes about the scan | Not built: the server has no reports |

### Both
- `holorepository://record/<id>?server=<address>` links open the scan from outside the app, e.g. from the iPhone Camera app. A doctor's link opens the viewer; a patient's is saved to My scans and opened.
- Settings: the server address, and Switch view.

---

## How it works
- **Server API used:** `GET /records`, `GET /files/{id}`, and `PATCH` and `DELETE /records/{id}` for renaming and deleting (`src/server/API contract.md`). No uploads, no authentication.
- **Files:** `nifti` (CT), `nifti_segmented` (label map), `label_table` (names, volumes and tissues), `mesh_parts` (where each organ is in the mesh), `mz3` (mesh, `textured` style used).
- **Organs:** the server sends one textured mesh for all organs and each organ's place in it (`mesh_parts`). The app cuts the organs out with it and names and groups them from the record's label table (by tissue, as the server's viewer). Older results without `mesh_parts` show as one whole model.
- **Viewer:** a web viewer (`HoloRepository/Resources/Viewer`, NiiVue 0.69.0) in a web view. The Android app shows the same page.
- **Stored on the phone:**
  - the role and server address
  - the patient's opened scans
  - the doctor's pins and measurements
  - downloaded files (cache)

---

## Design
- Minimal native iOS: standard SwiftUI components, white space, no gradients or heavy shadows. Follows the phone's light / dark setting; the viewer is always dark.
- Doctor screens use SF Pro; patient screens use SF Pro Rounded and plain language. Dynamic Type throughout; numbers in monospaced digits.
- Spacing in steps of 8; cards radius 16, buttons radius 12; tap targets at least 44 pt; SF Symbols.

| Use | Light | Dark |
| --- | --- | --- |
| Doctor accent (blue) | #2F6FD6 | #5B93EE |
| Patient accent (teal) | #13877F | #3CC4B8 |
| Background | #F7F9FC | #0F1520 |
| Cards | #FFFFFF | #182131 |
| Card border | #E3E8EF | #263246 |
| Viewer background | #0E1420 | #070A10 |
| Success | #2E9E5B | #5FCB8A |
| Warning | #D99A1E | #F0B94A |
| Errors | #C8382F | #F07468 |
| Lesion (viewer only, never UI) | #FF2D95 | #FF2D95 |

---

## Android
**Who builds Android viewing?** Xin Ning Ng built it, as a native Android app (Kotlin, Jetpack Compose, phone
only, Android 8+) in `src/clients/android`, following this iOS app as the reference design. See its
[README](../../android/README.md) and [CLAUDE.md](../../android/CLAUDE.md).

**What was built:** everything in the Roles tables above, with the same wording and server API. The viewer is this
app's page (`HoloRepository/Resources/Viewer`), copied into the Android app at build time and shown in a WebView,
so there is still one copy. The organ split and textures are ports of the iOS code, checked against it on a real
scan.

| Branch | Content |
| --- | --- |
| `android/1-setup-scans` | Theme, CI, roles and tabs, server address, Scans list |
| `android/2-qr-links` | Scan QR (camera and paste), `holorepository://` links, Show QR, patient My scans |
| `android/3-viewer` | The viewer page in a WebView, file cache, organ split, 4 views, measure, pins |
| `android/4-organs-patient` | Textured organs, Structures sheet, Find an organ, patient guided view |

**Differences from iOS:** pins and measurements are stored per server and record (iOS: per record); Find closes the
Structures sheet; rows use buttons and menus instead of swipes; patient screens use the default font; Settings has
Clear cache.

**What's left:** testing on real phones (older and Samsung) for WebGL speed and memory with large scans; TalkBack
testing; a launcher icon. Video Meeting and Reports stay "Coming soon", as on iOS.

---

## Known limitations
- The role picker is not authentication: anyone can choose either role.
- The server has no authentication: anyone with a QR code or record id can open that scan.
- Measurements and pins are saved only on that phone. They aren't shared with other clinicians or the patient.
- Large CT downloads may be slow on mobile data.
- iPhone only; no iPad layout.
- Server records have no patient or date, so scans aren't linked to patients.

---

## Next (not committed)
- "Join consultation" button that opens a Webex meeting link (no SDK).
- Easy-read notes for patients, once the server (or the AI reporting work) can provide them. Mock notes, if added for a demo, must be clearly labelled as mock.

## Open questions
- Is a QR code that carries the server address and record id acceptable, given that the server has no authentication? Should links expire, or need a code?
- Should pins and measurements be stored on the server so other clinicians (or the patient) can see them? The API has no place for them yet.
- Which devices and iOS versions are supported for the demo?
- Is plain `http` on the hospital network acceptable for a phone reaching the server?
- How should a server record be linked to a patient and study?
- Can a meeting link (Webex) be used given the no-cloud rule for imaging, if only the link is opened?
