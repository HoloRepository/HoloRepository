"""Job folders and the files stored in them."""

import gzip
import json
import os
import re
import shutil
import uuid
from pathlib import Path
from tempfile import NamedTemporaryFile
from threading import Lock
from time import sleep
from typing import Any

from pydantic import BaseModel, Field

from holo.models import FileRecord, FileType, MeshStyle, Record, SegmentationModel, Status
from holo.settings import data_dir

JOB_ID = re.compile(r"[0-9a-f]{32}")  # uuid4().hex
RUN = "run.json"
MESH_PARTS = "mesh-parts.json"
MSG_CHARS = 200
_records_lock = Lock()  # coordinate listing, renaming, and removing records
_run_lock = Lock()  # Windows refuses to replace run.json while a status request is reading it
REPLACE_TRIES = 6  # waits 50, 100, 200, 400 and 800 ms in between

# A file's id is "<job id>-<kind>"; each kind is one downloadable file.
FILES: dict[str, tuple[str, FileType, MeshStyle | None]] = {
    "ct": ("ct.nii", FileType.nifti, None),
    "labels": ("labels.nii", FileType.nifti_segmented, None),
    "label-table": ("labels.json", FileType.label_table, None),
    "mesh-coloured": ("mesh-coloured.mz3", FileType.mz3, MeshStyle.coloured),
    "mesh-textured": ("mesh-textured.mz3", FileType.mz3, MeshStyle.textured),
    "mesh-parts": (MESH_PARTS, FileType.mesh_parts, None),
}
LABEL_TABLE = FILES["label-table"][0]
# Kinds also kept gzipped beside the file (".gz"), sent to clients that accept gzip: the label map is almost all zeros,
# 348 MB → 7 MB on a 0.5 mm scan. The CT barely compresses (348 → 215 MB), so it isn't.
GZIPPED = ("labels",)
GZIP_LEVEL = 1  # 2 s on that label map; higher levels gain little on runs of zeros


class AddonOutcome(BaseModel):
    requested: list[str] = Field(default_factory=list)
    run: list[dict[str, Any]] = Field(default_factory=list)
    skipped: list[str] = Field(default_factory=list)
    unavailable: list[str] = Field(default_factory=list)
    failed: dict[str, str] = Field(default_factory=dict)


class CTGeometry(BaseModel):
    size: tuple[int, ...]
    spacing: tuple[float, ...]


class HeightCheck(BaseModel):
    skipped: str | None = None  # why the scan had no height scale
    dropped_ml: dict[str, float] = Field(default_factory=dict)  # per structure, on the CT grid


class RunRecord(BaseModel):
    job: str
    name: str | None = None
    started: str | None = None
    model: SegmentationModel | None = None
    voxels: int | None = None
    ct: CTGeometry | None = None
    series: dict[str, Any] | None = None  # DICOM uploads: the series used, as its first file describes it
    versions: dict[str, Any] | None = None
    addons: AddonOutcome | None = None
    engine: dict[str, Any] | None = None
    height_check: HeightCheck | None = None
    warnings: list[str] = Field(default_factory=list)  # a result that may be incomplete: worth a look
    status: Status = Status.error
    error: str | None = None
    traceback: str | None = None
    seconds: float | None = None
    timing: dict[str, Any] | None = None

    def status_message(self) -> str | None:
        if self.error is None or not self.traceback:
            return self.error
        # The stored traceback supplies the exception type when its message is empty.
        _, _, stack = self.traceback.rpartition("Traceback (most recent call last):\n")
        summary = next((line for line in stack.splitlines() if line and not line[0].isspace()), "Error")
        error_type = summary.partition(":")[0].rsplit(".", 1)[-1]
        return short_error(self.error, error_type)


def short_error(error: str, error_type: str) -> str:
    """The first nonempty line (or SimpleITK's error line), shortened for the client."""
    lines = [line.strip() for line in error.splitlines() if line.strip()]
    sitk_error = [line.split("sitk::ERROR:", 1)[1].strip() for line in lines if "sitk::ERROR:" in line]
    text = (sitk_error or lines or [error_type])[0]
    return text if len(text) <= MSG_CHARS else text[: MSG_CHARS - 1] + "…"


def jobs_dir() -> Path:
    return data_dir() / "jobs"


def new_job_folder() -> tuple[str, Path]:
    job_id = uuid.uuid4().hex
    path = jobs_dir() / job_id
    path.mkdir(parents=True)
    return job_id, path


def folder(job_id: str) -> Path | None:
    if not JOB_ID.fullmatch(job_id):
        return None
    path = jobs_dir() / job_id
    return path if path.is_dir() else None


def file_path(file_id: str) -> Path | None:
    job_id, _, kind = file_id.partition("-")
    job_folder = folder(job_id)
    if job_folder is None or kind not in FILES:
        return None
    path = job_folder / FILES[kind][0]
    return path if path.is_file() else None


def gzip_copy(path: Path) -> None:
    """`path` gzipped beside it (`<name>.gz`), written whole before it appears."""
    with NamedTemporaryFile(dir=path.parent, delete_on_close=False) as tmp:
        with path.open("rb") as source, gzip.GzipFile(fileobj=tmp, mode="wb", compresslevel=GZIP_LEVEL, mtime=0) as out:
            shutil.copyfileobj(source, out, length=1 << 20)
        tmp.close()
        Path(tmp.name).replace(path.with_name(path.name + ".gz"))


def gzipped_path(file_id: str) -> Path | None:
    """The file's gzipped copy, if its kind keeps one and it exists (jobs from before it was kept have none)."""
    if (path := file_path(file_id)) is None or file_id.partition("-")[2] not in GZIPPED:
        return None
    copy = path.with_name(path.name + ".gz")
    return copy if copy.is_file() else None


def write_run(folder: Path, record: RunRecord, *, keep_times: bool = False) -> None:
    """Replace run.json atomically so a reader sees a complete record during updates."""
    with NamedTemporaryFile(mode="w", encoding="utf-8", dir=folder, delete_on_close=False) as tmp:
        json.dump(record.model_dump(exclude_none=True), tmp, indent=2, default=str)
        tmp.close()
        if keep_times:
            previous = (folder / RUN).stat()
            os.utime(tmp.name, ns=(previous.st_atime_ns, previous.st_mtime_ns))
        _replace_run(Path(tmp.name), folder / RUN)


def _replace_run(new: Path, run: Path) -> None:
    """Swap in the new run.json, waiting for another program (e.g. a virus scanner) that has the old one open."""
    for attempt in range(REPLACE_TRIES):
        try:
            with _run_lock:
                new.replace(run)
            return
        except PermissionError:
            if attempt == REPLACE_TRIES - 1:
                raise
            sleep(0.05 * 2**attempt)


def read_run(folder: Path) -> RunRecord | None:
    """Load the record if present and readable."""
    try:
        with _run_lock:
            text = (folder / RUN).read_text(encoding="utf-8")
        raw = json.loads(text)
        if not isinstance(raw, dict):
            return None
        raw.setdefault("job", folder.name)  # older status-only records may omit the id
        return RunRecord.model_validate(raw)
    except OSError, ValueError:
        return None


def fail_unfinished_jobs() -> None:
    """At startup, mark each job whose processing was interrupted."""
    for path in jobs_dir().glob(f"*/{RUN}"):
        record = read_run(path.parent)
        if record is not None and record.status in (Status.in_queue, Status.in_progress):
            record.status = Status.error
            record.error = "The server restarted before this job finished."
            record.traceback = None
            write_run(path.parent, record)


def rename_record(job_id: str, name: str) -> bool:
    with _records_lock:
        if (path := folder(job_id)) is None or (saved := read_run(path)) is None or saved.status != Status.done:
            return False
        saved.name = name
        write_run(path, saved, keep_times=True)  # keep the record in its original list position
        return True


class RecordInUse(Exception):
    """A file in the record's folder is open (on Windows), so the folder can't be moved yet."""


def delete_record(job_id: str) -> Status | None:
    """Remove a terminal job's folder and return its status. Active jobs are left in place.

    The folder is first moved out of jobs/ in one step, so the record is either fully gone or untouched: on Windows the
    move fails while any of its files is open, which raises RecordInUse. The moved folder is then removed, along with
    any earlier one that could not be removed completely."""
    with _records_lock:
        if (path := folder(job_id)) is None or (saved := read_run(path)) is None:
            return None
        if saved.status in (Status.done, Status.error):
            trash = data_dir() / "deleted"
            trash.mkdir(exist_ok=True)
            try:
                path.rename(trash / f"{job_id}-{uuid.uuid4().hex}")
            except OSError as error:
                raise RecordInUse(job_id) from error
            shutil.rmtree(trash, ignore_errors=True)
        return saved.status


def list_records() -> list[Record]:
    with _records_lock:
        return _list_records()


def _list_records() -> list[Record]:
    runs = jobs_dir().glob(f"*/{RUN}")
    records = []
    for run in sorted(runs, key=lambda path: path.stat().st_mtime, reverse=True):  # newest first
        saved = read_run(run.parent)
        if saved is None or saved.status != Status.done:
            continue
        files = [
            FileRecord(id=f"{run.parent.name}-{kind}", file_type=file_type, mesh_style=style)
            for kind, (name, file_type, style) in FILES.items()
            if (run.parent / name).is_file()
        ]
        records.append(Record(id=run.parent.name, files=files, name=saved.name))
    return records
