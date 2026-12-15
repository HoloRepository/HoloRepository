from enum import StrEnum
from typing import Annotated

from pydantic import BaseModel, Field, StringConstraints


class Status(StrEnum):
    """Processing state of a job."""

    in_queue = "in_queue"
    in_progress = "in_progress"
    done = "done"
    error = "error"


class UploadType(StrEnum):
    """Kind of file uploaded: a ZIP of a DICOM folder, or a NIfTI file."""

    dicom = "dicom"
    nifti = "nifti"


class FileType(StrEnum):
    """Kind of file stored on the server.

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
    """

    nifti = "nifti"
    nifti_segmented = "nifti_segmented"
    label_table = "label_table"
    mz3 = "mz3"
    mesh_parts = "mesh_parts"


class MeshStyle(StrEnum):
    """How a mesh is coloured. Results list a `textured` mesh, which carries each vertex's tissue, so clients draw
    either style from it. Older results may also list a `coloured` one, or have only that."""

    coloured = "coloured"
    textured = "textured"


class SegmentationModel(StrEnum):
    """Model used to segment the upload."""

    nv_segment_ct = "nv-segment-ct"


class SegmentationAddon(StrEnum):
    """Optional add-on run after the base model, each a TotalSegmentator model: kidney cysts (`kidney`), liver vessels
    (`liver`), lung arteries and veins (`lung_vessels`), internal carotid arteries and jugular veins
    (`neck_vessels`), coronary arteries, the celiac trunk, superior mesenteric and renal arteries
    (`abdominal_arteries`), the brain's venous sinuses; and other structures: the heart's chambers and pulmonary artery
    (`heart_chambers`), brain regions (`brain_regions`), the larynx, hyoid and cartilages (`larynx`), the airway wall
    (`airway_wall`), and the eyes, optic nerves, salivary glands and head cavities (`head_glands`). The coronary and
    abdominal arteries, venous sinuses, heart chambers and brain regions need a TotalSegmentator licence on the server;
    without one, they are reported as unavailable."""

    kidney = "kidney"
    liver = "liver"
    heart_chambers = "heart_chambers"
    lung_vessels = "lung_vessels"
    airway_wall = "airway_wall"
    neck_vessels = "neck_vessels"
    larynx = "larynx"
    coronary_arteries = "coronary_arteries"
    abdominal_arteries = "abdominal_arteries"
    venous_sinuses = "venous_sinuses"
    brain_regions = "brain_regions"
    head_glands = "head_glands"


class FileRecord(BaseModel):
    """A single file. Download it with `GET /files/{file_id}`."""

    id: str = Field(description="Use with `GET /files/{file_id}`.")
    file_type: FileType
    mesh_style: MeshStyle | None = Field(
        default=None,
        description="Set for `mz3` files only. New results have only `textured`; older ones may also, or only, have "
        "`coloured`, with the same geometry.",
    )


class Record(BaseModel):
    """A record, linking all the files that belong to one upload."""

    id: str
    files: list[FileRecord]
    name: str | None = Field(None, description="Display name set with PATCH /records/{id}; null until renamed.")


class RecordRename(BaseModel):
    """A new display name. Surrounding whitespace is trimmed before validation."""

    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]


class JobStatus(BaseModel):
    """Status of a processing job."""

    status: Status
    msg: str | None = Field(default=None, description="Set when `status` is `error`: a short reason to show the user.")
    queue_position: int | None = Field(
        default=None,
        description="While `in_queue`: how many jobs run before this one (the one running included); 0 while "
        "`in_progress`; null otherwise.",
    )
    eta_seconds: int | None = Field(
        default=None,
        description="While `in_queue` or `in_progress`: estimated seconds until this job is done, the jobs before it "
        "included. Refined while the job runs, from its own pace. Null otherwise, while the engine is loading, and "
        "when a job's size can't be worked out (that job's and those behind it).",
    )


class Job(BaseModel):
    """A newly started job."""

    id: str = Field(description="Use with `GET /job-status`.")


class ErrorCode(StrEnum):
    """What went wrong, for clients to act on. Each value stays the same between versions; `detail` is for people and
    may be reworded.

    `unreadable_scan` (400), `scan_too_large` (413, more voxels than the server takes), `upload_too_large` (413, over
    one of its upload limits: size as sent, size unpacked, files in a ZIP; `detail` says which), `job_not_found` (404, `GET /job-status`), `record_not_found`
    (404, renaming or deleting a record), `file_not_found` (404, `GET /files/{file_id}`), `job_not_finished` (409, a
    queued or running job can't be deleted), `file_in_use` (409, one of the record's files is open: try again later).
    """

    unreadable_scan = "unreadable_scan"
    scan_too_large = "scan_too_large"
    upload_too_large = "upload_too_large"
    job_not_found = "job_not_found"
    record_not_found = "record_not_found"
    file_not_found = "file_not_found"
    job_not_finished = "job_not_finished"
    file_in_use = "file_in_use"


class ErrorReply(BaseModel):
    """The body of an error reply (4xx), except `422`: that is FastAPI's validation reply, whose `detail` is a list."""

    detail: str = Field(description="What went wrong, in words to show a person. May be reworded between versions.")
    code: ErrorCode = Field(description="What went wrong, for clients to check. Stays the same between versions.")
