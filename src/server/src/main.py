import json
import math
import re
import uuid
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Annotated

from fastapi import FastAPI, File, Form, HTTPException, UploadFile, status
from fastapi.responses import FileResponse, HTMLResponse
from pydantic import BeforeValidator

from log import setup_logging
from models import (
    FileRecord,
    FileType,
    Job,
    JobStatus,
    MeshStyle,
    Record,
    SegmentationAddon,
    SegmentationModel,
    Status,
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


VIEWER = Path(__file__).parent / "viewer.html"

# A file's id is "<job id>-<kind>"; each kind is one file in the job's folder.
FILES: dict[str, tuple[str, FileType, MeshStyle | None]] = {
    "ct": ("ct.nii", FileType.nifti, None),
    "labels": ("labels.nii", FileType.nifti_segmented, None),
    "mesh-coloured": ("mesh-coloured.mz3", FileType.mz3, MeshStyle.coloured),
}
JOB_ID = re.compile(r"[0-9a-f]{32}")  # uuid4().hex, as create_job makes them


def _job_folder(job_id: str) -> Path | None:
    """The job's folder, or None for an id create_job couldn't have made or a job that doesn't exist."""
    if not JOB_ID.fullmatch(job_id):
        return None
    folder = data_dir() / "jobs" / job_id
    return folder if folder.is_dir() else None


def _saved_status(folder: Path) -> JobStatus | None:
    """The status run.json recorded, for jobs from before a restart (the runner keeps statuses in memory only)."""
    try:
        run = json.loads((folder / "run.json").read_text(encoding="utf-8"))
    except OSError, ValueError:
        return None
    return JobStatus(status=Status(run.get("status", "error")), msg=run.get("error"))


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
    if found := runner.status(job_id):
        return found
    if (folder := _job_folder(job_id)) and (saved := _saved_status(folder)):
        return saved
    raise HTTPException(status.HTTP_404_NOT_FOUND, f"No job {job_id}.")


# --- Records & files ---


@app.get("/records", tags=["records"])
async def list_records() -> list[Record]:
    """List records. Each record links all the files that belong to one upload."""
    folders = (data_dir() / "jobs").glob("*/run.json")
    records = []
    for run in sorted(folders, key=lambda path: path.stat().st_mtime, reverse=True):  # newest first
        saved = _saved_status(run.parent)
        if saved is None or saved.status != Status.done:
            continue
        files = [
            FileRecord(id=f"{run.parent.name}-{kind}", file_type=file_type, mesh_style=style)
            for kind, (name, file_type, style) in FILES.items()
            if (run.parent / name).exists()
        ]
        records.append(Record(id=run.parent.name, files=files))
    return records


@app.get(
    "/files/{file_id}",
    tags=["records"],
    response_class=FileResponse,
    responses={200: {"content": {"application/octet-stream": {}}}},
)
async def download_file(file_id: str) -> FileResponse:
    """Download a file's raw bytes."""
    job_id, _, kind = file_id.partition("-")
    folder = _job_folder(job_id)
    if folder is None or kind not in FILES or not (path := folder / FILES[kind][0]).exists():
        raise HTTPException(status.HTTP_404_NOT_FOUND, f"No file {file_id}.")
    return FileResponse(path, media_type="application/octet-stream", filename=path.name)


# --- Viewer (for checking results by eye; not part of the client contract) ---


@app.get("/", include_in_schema=False)
async def viewer() -> HTMLResponse:
    return HTMLResponse(VIEWER.read_text(encoding="utf-8"))


@app.get("/viewer/labels/{job_id}", include_in_schema=False)
async def viewer_labels(job_id: str) -> dict:
    """The job's labels.json: names for the label ids, shown when hovering a label."""
    if (folder := _job_folder(job_id)) is None or not (path := folder / "labels.json").exists():
        raise HTTPException(status.HTTP_404_NOT_FOUND, f"No labels for job {job_id}.")
    return json.loads(path.read_text(encoding="utf-8"))
