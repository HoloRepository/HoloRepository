from typing import Annotated

from fastapi import Depends, FastAPI, File, Form, UploadFile, status
from fastapi.responses import FileResponse
from fastapi.security import OAuth2PasswordRequestForm

from auth import CurrentUser
from log import setup_logging
from models import (
    FileType,
    Job,
    JobStatus,
    Record,
    SegmentationModel,
    Token,
    User,
)

DESCRIPTION = """
The API accepts one ZIP archive of DICOM files or one NIfTI file, segments it with a
selected model, and returns downloadable results, including an `.mz3` mesh.

## Client workflow

1. Create an account with `POST /signup`, then sign in with `POST /token`.
2. Upload a file and pick a model with `POST /new-job`.
3. Poll `GET /job-status?job_id=...` until `status` is `done`.
4. Find the record's files with `GET /records`, then download each with
   `GET /files/{file_id}`.

Every endpoint except `/signup` and `/token` needs `Authorization: Bearer <token>`.

Durations are in seconds. Display `.mz3` meshes with
[NiiVue](https://niivue.com/docs/guide/meshes/).
"""

setup_logging()
app = FastAPI(title="HoloRepository API", version="0.1.0", description=DESCRIPTION)

# --- Jobs ---

@app.post("/new-job", tags=["jobs"])
async def create_job(
    user: CurrentUser,
    file: Annotated[
        UploadFile,
        File(description="One ZIP archive of a DICOM folder, or one NIfTI file."),
    ],
    file_type: Annotated[FileType, Form()],
    model: Annotated[SegmentationModel, Form()] = SegmentationModel.nv_segment_ct,
) -> Job:
    """Upload a file and start processing it.

    Send `multipart/form-data`. For DICOM, ZIP the folder and send the ZIP as `file`;
    the server extracts it.
    """
    raise NotImplementedError()


@app.get("/job-status", tags=["jobs"])
async def get_job_status(user: CurrentUser, job_id: str) -> JobStatus:
    """Get a processing job's status."""
    raise NotImplementedError()


# --- Records & files ---


@app.get("/records", tags=["records"])
async def list_records(user: CurrentUser) -> list[Record]:
    """List records. Each record links all the files that belong to one upload."""
    raise NotImplementedError()


@app.get(
    "/files/{file_id}",
    tags=["records"],
    response_class=FileResponse,
    responses={200: {"content": {"application/octet-stream": {}}}},
)
async def download_file(user: CurrentUser, file_id: str) -> FileResponse:
    """Download a file's raw bytes."""
    raise NotImplementedError()
