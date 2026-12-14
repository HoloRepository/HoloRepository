import math
from contextlib import asynccontextmanager
from typing import Annotated

from fastapi import FastAPI, File, Form, HTTPException, Request, UploadFile, status
from fastapi.responses import FileResponse
from pydantic import BeforeValidator

from holo import viewer
from holo.ct_input import UploadError, read_upload
from holo.jobs import pipeline, runner, store
from holo.log import setup_logging
from holo.models import (
    Job,
    JobStatus,
    Record,
    RecordRename,
    SegmentationAddon,
    SegmentationModel,
    Status,
    UploadType,
)
from holo.settings import max_voxels

DESCRIPTION = """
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
app.include_router(viewer.router)


# --- Jobs ---


@app.post(
    "/new-job",
    tags=["jobs"],
    responses={
        400: {"description": "The upload isn't a readable CT (the message says why)."},
        413: {"description": "The scan has more voxels than this server takes."},
    },
)
def create_job(
    file: Annotated[
        UploadFile,
        File(description="One ZIP archive of a DICOM folder, or one NIfTI file."),
    ],
    file_type: Annotated[UploadType, Form(description="`dicom` (a ZIP) or `nifti`.")],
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
    voxels, limit = math.prod(ct.GetSize()), max_voxels()
    if voxels > limit:
        raise HTTPException(
            status.HTTP_413_CONTENT_TOO_LARGE,
            f"The scan has {voxels:,} voxels, over this server's limit of {limit:,}.",
        )
    job_id, folder = store.new_job_folder()
    store.write_run(folder, store.RunRecord(job=job_id, status=Status.in_queue))
    runner.submit(pipeline.Job(job_id, ct, model, tuple(dict.fromkeys(addons)), folder))
    return Job(id=job_id)


@app.get("/job-status", tags=["jobs"])
def get_job_status(job_id: str) -> JobStatus:
    """Get a processing job's status and, while it waits or runs, an estimate of when it will be done."""
    if (folder := store.folder(job_id)) and (saved := store.read_run(folder)):
        found = JobStatus(status=saved.status, msg=saved.status_message())
        if saved.status in (Status.in_queue, Status.in_progress) and (where := runner.estimate(job_id)):
            found.queue_position, found.eta_seconds = where
        return found
    raise HTTPException(status.HTTP_404_NOT_FOUND, f"No job {job_id}.")


# --- Records & files ---


@app.get("/records", tags=["records"])
def list_records() -> list[Record]:
    """List records. Each record links all the files that belong to one upload."""
    return store.list_records()


@app.patch(
    "/records/{id}",
    tags=["records"],
    status_code=status.HTTP_204_NO_CONTENT,
    responses={404: {"description": "No completed record with that ID."}},
)
def rename_record(id: str, update: RecordRename) -> None:
    """Set a completed record's name. Returns 404 if the record isn't found and 422 for an invalid name."""
    if not store.rename_record(id, update.name):
        raise HTTPException(status.HTTP_404_NOT_FOUND, f"No record {id}.")


@app.delete(
    "/records/{id}",
    tags=["records"],
    status_code=status.HTTP_204_NO_CONTENT,
    responses={
        404: {"description": "No record with that ID."},
        409: {"description": "The job is queued or running, or one of its files is in use. Try again later."},
    },
)
def delete_record(id: str) -> None:
    """Delete a finished or failed job and all its files. Returns 404 if missing, and 409 while queued or running or
    while one of its files is open."""
    try:
        found = runner.delete_record(id)
    except store.RecordInUse:
        raise HTTPException(status.HTTP_409_CONFLICT, f"A file of record {id} is in use. Try again later.") from None
    if found is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, f"No record {id}.")
    if found in (Status.in_queue, Status.in_progress):
        raise HTTPException(status.HTTP_409_CONFLICT, f"Job {id} is queued or running.")


@app.get(
    "/files/{file_id}",
    tags=["records"],
    response_class=FileResponse,
    responses={200: {"content": {"application/octet-stream": {}}}},
)
async def download_file(file_id: str, request: Request) -> FileResponse:
    """Download a file's raw bytes. The label map is sent gzip-encoded (`Content-Encoding: gzip`, about 50 times
    smaller) to clients whose `Accept-Encoding` includes `gzip`; HTTP libraries that send it unpack it themselves, so
    the bytes they hand over are the same either way."""
    if (path := store.file_path(file_id)) is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, f"No file {file_id}.")
    vary = {"Vary": "Accept-Encoding"} if file_id.partition("-")[2] in store.GZIPPED else {}
    if accepts_gzip(request.headers.get("accept-encoding", "")) and (copy := store.gzipped_path(file_id)):
        return FileResponse(copy, media_type="application/octet-stream", filename=path.name,
                            headers={"Content-Encoding": "gzip", **vary})  # fmt: skip
    return FileResponse(path, media_type="application/octet-stream", filename=path.name, headers=vary)


def accepts_gzip(header: str) -> bool:
    """Whether an `Accept-Encoding` header (RFC 9110 12.5.3) takes gzip: listed (or as x-gzip) with a weight above 0,
    or not listed and `*` is, with a weight above 0. `gzip;q=0` refuses it."""
    weights = {}
    for item in header.lower().split(","):
        coding, *params = (part.strip() for part in item.split(";"))
        weight = 1.0
        for param in params:
            name, _, value = param.partition("=")
            if name.strip() == "q":
                try:
                    weight = float(value)
                except ValueError:
                    weight = 0.0  # malformed: not taken as consent
        if coding:
            weights["gzip" if coding == "x-gzip" else coding] = weight
    return weights.get("gzip", weights.get("*", 0.0)) > 0
