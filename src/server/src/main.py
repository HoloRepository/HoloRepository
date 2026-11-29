import math
import uuid
from contextlib import asynccontextmanager
from typing import Annotated

from fastapi import FastAPI, File, Form, HTTPException, UploadFile, status
from fastapi.responses import FileResponse
from pydantic import BeforeValidator

from log import setup_logging
from models import (
    FileType,
    Job,
    JobStatus,
    Record,
    SegmentationAddon,
    SegmentationModel,
)
from segmentation import pipeline, runner
from segmentation.ct_input import UploadError, read_upload
from settings import data_dir

DESCRIPTION = """
The API accepts one ZIP archive of DICOM files or one NIfTI file, segments it with a
selected model, and returns downloadable results, including an `.mz3` mesh.

## Client workflow

1. Upload a file and pick a model (and any add-ons) with `POST /new-job`. A file that isn't a
   readable CT gets `400`, a scan too large for this server `413`, each with a `detail` message.
2. Poll `GET /job-status?job_id=...` until `status` is `done`.
3. Find the record's files with `GET /records`, then download each with
   `GET /files/{file_id}`.

Durations are in seconds. Display `.mz3` meshes with
[NiiVue](https://niivue.com/docs/guide/meshes/).
"""


@asynccontextmanager
async def lifespan(app: FastAPI):
    runner.start()  # loads the engine in the background; requests are answered meanwhile
    yield
    runner.stop()


def _split_addons(values: list[str]) -> list[str]:
    """Accept `addons` repeated (curl, clients) or comma-separated in one value (Swagger UI); drop empty values."""
    return [name.strip() for value in values for name in value.split(",") if name.strip()]


setup_logging()
app = FastAPI(title="HoloRepository API", version="0.1.0", description=DESCRIPTION, lifespan=lifespan)


# --- Jobs ---


@app.post(
    "/new-job",
    tags=["jobs"],
    responses={
        400: {"description": "The upload isn't a readable CT (the message says why)."},
        413: {"description": "The scan has more voxels than this server takes."},
    },
)
async def create_job(
    file: Annotated[
        UploadFile,
        File(description="One ZIP archive of a DICOM folder, or one NIfTI file."),
    ],
    file_type: Annotated[FileType, Form(description="`dicom` (a ZIP) or `nifti`.")],
    model: Annotated[SegmentationModel, Form()] = SegmentationModel.nv_segment_ct,
    addons: Annotated[
        list[SegmentationAddon],
        BeforeValidator(_split_addons),
        Form(
            description="Add-ons to run after the model, repeating the field for each; skipped when the organ is absent"
        ),
    ] = [],  # noqa: B006 (FastAPI copies the default for each request)
) -> Job:
    """Upload a file and start processing it.

    Send `multipart/form-data`. For DICOM, ZIP the folder and send the ZIP as `file`;
    the server extracts it. The CT is read before the job id is returned, so a bad upload
    fails here; processing then runs in the background (poll `GET /job-status`).
    """
    try:
        ct = read_upload(file.file, file_type)
    except UploadError as error:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, str(error)) from error
    voxels = math.prod(ct.GetSize())
    if voxels > pipeline.MAX_VOXELS:
        raise HTTPException(
            status.HTTP_413_CONTENT_TOO_LARGE,
            f"The scan has {voxels:,} voxels, over this server's limit of {pipeline.MAX_VOXELS:,}.",
        )
    job_id = uuid.uuid4().hex
    folder = data_dir() / "jobs" / job_id
    folder.mkdir(parents=True)
    runner.submit(pipeline.Job(job_id, ct, model, tuple(dict.fromkeys(addons)), folder))
    return Job(id=job_id)


@app.get("/job-status", tags=["jobs"])
async def get_job_status(job_id: str) -> JobStatus:
    """Get a processing job's status."""
    raise NotImplementedError()


# --- Records & files ---


@app.get("/records", tags=["records"])
async def list_records() -> list[Record]:
    """List records. Each record links all the files that belong to one upload."""
    raise NotImplementedError()


@app.get(
    "/files/{file_id}",
    tags=["records"],
    response_class=FileResponse,
    responses={200: {"content": {"application/octet-stream": {}}}},
)
async def download_file(file_id: str) -> FileResponse:
    """Download a file's raw bytes."""
    raise NotImplementedError()
