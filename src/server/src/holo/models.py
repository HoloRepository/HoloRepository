from enum import StrEnum

from pydantic import BaseModel, Field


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
    """Kind of file stored on the server."""

    nifti = "nifti"
    nifti_segmented = "nifti_segmented"
    mz3 = "mz3"


class MeshStyle(StrEnum):
    """How a mesh is coloured. Both styles of one record share the same geometry."""

    coloured = "coloured"
    textured = "textured"


class SegmentationModel(StrEnum):
    """Model used to segment the upload."""

    nv_segment_ct = "nv-segment-ct"


class SegmentationAddon(StrEnum):
    """Optional add-on run after the base model: kidney cysts, or liver vessels."""

    kidney = "kidney"
    liver = "liver"


class FileRecord(BaseModel):
    """A single file. Download it with `GET /files/{file_id}`."""

    id: str = Field(description="Use with `GET /files/{file_id}`.")
    file_type: FileType
    mesh_style: MeshStyle | None = Field(
        default=None,
        description="Set for `mz3` files only. Show one style at a time and switch "
        "between them to toggle colours and textures.",
    )


class Record(BaseModel):
    """A record, linking all the files that belong to one upload."""

    id: str
    files: list[FileRecord]


class JobStatus(BaseModel):
    """Status of a processing job."""

    status: Status
    msg: str | None = Field(default=None, description="Set when `status` is `error`: a short reason to show the user.")


class Job(BaseModel):
    """A newly started job."""

    id: str = Field(description="Use with `GET /job-status`.")
