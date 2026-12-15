# HoloRepository API contract (v0.1.0)

> Generated from the server code by `scripts/generate_contract.py`. Don't edit this file by hand; change the code and regenerate.

The API accepts one ZIP archive of DICOM files or one NIfTI file, segments it with a
selected model, and returns downloadable results, including an `.mz3` mesh.

## Client workflow

1. Upload a file and pick a model (and any add-ons) with `POST /new-job`. A file that isn't a
   readable CT gets `400`, a scan too large for this server `413`, each with a `detail` message.
2. Poll `GET /job-status?job_id=...` until `status` is `done`. While it waits or runs, `eta_seconds`
   estimates when it will be done.
3. Find the record's files with `GET /records`, then download each with
   `GET /files/{file_id}`.

Durations are in seconds. Display `.mz3` meshes with
[NiiVue](https://niivue.com/docs/guide/meshes/).

## Jobs

### `POST /new-job`

Upload a file and start processing it.

Send `multipart/form-data`. For DICOM, ZIP the folder and send the ZIP as `file`;
the server extracts it. The CT is read before the job id is returned, so a bad upload
fails here; processing then runs in the background (poll `GET /job-status`).

**Request body** (`multipart/form-data`)

| Field | Type | Required | Description |
| -- | -- | -- | -- |
| `file` | file | yes | One ZIP archive of a DICOM folder, or one NIfTI file. |
| `file_type` | [`UploadType`](#uploadtype) | yes | `dicom` (a ZIP) or `nifti`. |
| `model` | [`SegmentationModel`](#segmentationmodel) | no | default `nv-segment-ct` |
| `addons` | list of [`SegmentationAddon`](#segmentationaddon) | no | Add-ons to run after the model, repeating the field for each; skipped when the organ is absent; default `[]` |

**Response `200`:** [`Job`](#job)

### `GET /job-status`

Get a processing job's status and, while it waits or runs, an estimate of when it will be done.

**Parameters**

| Name | In | Type | Required | Description |
| -- | -- | -- | -- | -- |
| `job_id` | query | `string` | yes |  |

**Response `200`:** [`JobStatus`](#jobstatus)

## Records

### `GET /records`

List records. Each record links all the files that belong to one upload.

**Response `200`:** list of [`Record`](#record)

### `PATCH /records/{id}`

Set a completed record's name. Returns 404 if the record isn't found and 422 for an invalid name.

**Parameters**

| Name | In | Type | Required | Description |
| -- | -- | -- | -- | -- |
| `id` | path | `string` | yes |  |

**Request body** (`application/json`)

Type: [`RecordRename`](#recordrename)

**Response `204`:** empty

### `DELETE /records/{id}`

Delete a finished or failed job and all its files. Returns 404 if missing, and 409 while queued or running or
while one of its files is open.

**Parameters**

| Name | In | Type | Required | Description |
| -- | -- | -- | -- | -- |
| `id` | path | `string` | yes |  |

**Response `204`:** empty

### `GET /files/{file_id}`

Download a file's raw bytes. The label map is sent gzip-encoded (`Content-Encoding: gzip`, about 50 times
smaller) to clients whose `Accept-Encoding` includes `gzip`; HTTP libraries that send it unpack it themselves, so
the bytes they hand over are the same either way.

**Parameters**

| Name | In | Type | Required | Description |
| -- | -- | -- | -- | -- |
| `file_id` | path | `string` | yes |  |

**Response `200`:** raw bytes (`application/octet-stream`)

## Models

### `ErrorCode`

What went wrong, for clients to act on. Each value stays the same between versions; `detail` is for people and
may be reworded.

`unreadable_scan` (400), `scan_too_large` (413, more voxels than the server takes), `upload_too_large` (413, over
one of its upload limits: size as sent, size unpacked, files in a ZIP; `detail` says which), `job_not_found` (404, `GET /job-status`), `record_not_found`
(404, renaming or deleting a record), `file_not_found` (404, `GET /files/{file_id}`), `job_not_finished` (409, a
queued or running job can't be deleted), `file_in_use` (409, one of the record's files is open: try again later).

Values: `unreadable_scan`, `scan_too_large`, `upload_too_large`, `job_not_found`, `record_not_found`, `file_not_found`, `job_not_finished`, `file_in_use`

### `ErrorReply`

The body of an error reply (4xx), except `422`: that is FastAPI's validation reply, whose `detail` is a list.

| Field | Type | Required | Description |
| -- | -- | -- | -- |
| `detail` | `string` | yes | What went wrong, in words to show a person. May be reworded between versions. |
| `code` | [`ErrorCode`](#errorcode) | yes | What went wrong, for clients to check. Stays the same between versions. |

### `FileRecord`

A single file. Download it with `GET /files/{file_id}`.

| Field | Type | Required | Description |
| -- | -- | -- | -- |
| `id` | `string` | yes | Use with `GET /files/{file_id}`. |
| `file_type` | [`FileType`](#filetype) | yes |  |
| `mesh_style` | [`MeshStyle`](#meshstyle) \| `null` | no | Set for `mz3` files only. New results have only `textured`; older ones may also, or only, have `coloured`, with the same geometry. |

### `FileType`

Kind of file stored on the server.

`label_table` is JSON with one entry per structure in the label map, keyed by its label id, e.g.
`{"1": {"name": "liver", "parent": null, "ml": 1532.418, "tissue": "liver"}, "116": {"name": "left kidney cyst",
"parent": 14, "ml": 2.5, "tissue": "other"}}`. `name`: the structure's name; `parent`: the label id of the organ
a part belongs to (a kidney cyst's kidney), or null; `ml`: the structure's volume in mL, a number to a
thousandth; `tissue`: what it is made of, for grouping and colouring: `artery`, `vein`, `bone`, `muscle`, `nerve`,
`brain`, an organ's own kind (`liver`, `kidney`, `heart`, `lung`, `gut`, ...) or `other`. The server's viewer groups
by it: `artery` and `vein` as blood vessels, `bone` as bones, `muscle` as muscles, `nerve` and `brain` as the
nervous system, `other` as other structures, the rest as internal organs. Clients should treat values they don't know as `other`.
`mesh_parts` is JSON: where each structure is in the record's `textured` mesh, one entry per label in the mesh's
order, e.g. `[{"label": 1, "first_vertex": 0, "vertex_count": 2400, "first_face": 0, "face_count": 4796}, ...]`,
so a client can hide or fade one structure by drawing only the other ranges. Listed when the job wrote it (jobs
meshed before it existed don't have it).
Clients should ignore file types they don't know.

Values: `nifti`, `nifti_segmented`, `label_table`, `mz3`, `mesh_parts`

### `Job`

A newly started job.

| Field | Type | Required | Description |
| -- | -- | -- | -- |
| `id` | `string` | yes | Use with `GET /job-status`. |

### `JobStatus`

Status of a processing job.

| Field | Type | Required | Description |
| -- | -- | -- | -- |
| `status` | [`Status`](#status) | yes |  |
| `msg` | `string` \| `null` | no | Set when `status` is `error`: a short reason to show the user. |
| `queue_position` | `integer` \| `null` | no | While `in_queue`: how many jobs run before this one (the one running included); 0 while `in_progress`; null otherwise. |
| `eta_seconds` | `integer` \| `null` | no | While `in_queue` or `in_progress`: estimated seconds until this job is done, the jobs before it included. Refined while the job runs, from its own pace. Null otherwise, while the engine is loading, and when a job's size can't be worked out (that job's and those behind it). |

### `MeshStyle`

How a mesh is coloured. Results list a `textured` mesh, which carries each vertex's tissue, so clients draw
either style from it. Older results may also list a `coloured` one, or have only that.

Values: `coloured`, `textured`

### `Record`

A record, linking all the files that belong to one upload.

| Field | Type | Required | Description |
| -- | -- | -- | -- |
| `id` | `string` | yes |  |
| `files` | list of [`FileRecord`](#filerecord) | yes |  |
| `name` | `string` \| `null` | no | Display name set with PATCH /records/{id}; null until renamed. |

### `RecordRename`

A new display name. Surrounding whitespace is trimmed before validation.

| Field | Type | Required | Description |
| -- | -- | -- | -- |
| `name` | `string` | yes | min length `1`, max length `100` |

### `SegmentationAddon`

Optional add-on run after the base model, each a TotalSegmentator model: kidney cysts (`kidney`), liver vessels
(`liver`), lung arteries and veins (`lung_vessels`), internal carotid arteries and jugular veins
(`neck_vessels`), coronary arteries, the celiac trunk, superior mesenteric and renal arteries
(`abdominal_arteries`), the brain's venous sinuses; and other structures: the heart's chambers and pulmonary artery
(`heart_chambers`), brain regions (`brain_regions`), the larynx, hyoid and cartilages (`larynx`), the airway wall
(`airway_wall`), and the eyes, optic nerves, salivary glands and head cavities (`head_glands`). The coronary and
abdominal arteries, venous sinuses, heart chambers and brain regions need a TotalSegmentator licence on the server;
without one, they are reported as unavailable.

Values: `kidney`, `liver`, `heart_chambers`, `lung_vessels`, `airway_wall`, `neck_vessels`, `larynx`, `coronary_arteries`, `abdominal_arteries`, `venous_sinuses`, `brain_regions`, `head_glands`

### `SegmentationModel`

Model used to segment the upload.

Values: `nv-segment-ct`

### `Status`

Processing state of a job.

Values: `in_queue`, `in_progress`, `done`, `error`

### `UploadType`

Kind of file uploaded: a ZIP of a DICOM folder, or a NIfTI file.

Values: `dicom`, `nifti`
