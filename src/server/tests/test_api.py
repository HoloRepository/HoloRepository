import contextlib
import gc
import io
import json
import logging
import math
import queue
import threading
import time
import weakref
from pathlib import Path

import numpy as np
import pytest
import SimpleITK as sitk
import torch
from fastapi.testclient import TestClient
from test_ct_input import nifti_upload, write_series, zip_upload

from holo import devices, log
from holo.devices import setup
from holo.jobs import eta, pipeline, runner
from holo.models import JobStatus, SegmentationModel
from holo.processing.texturing import LABELS
from holo.segmentation import labels
from holo.segmentation.engines import Segmentation

LIVER, SPLEEN, VESSEL = (labels.id_of(n) for n in ("liver", "spleen", "hepatic vessel"))
STRAY = (-1, -1, -1)  # one liver voxel in the far corner: removed by post-processing
OPENAPI = Path(__file__).parents[1] / "openapi.json"
WORK = 10
NO_ESTIMATE = {"queue_position": None, "eta_seconds": None}  # a job neither waiting nor running


# ---------------------------------------------------------------- stand-ins


class Engine:
    """Liver block, spleen block, one stray liver voxel; optionally raises, or holds halfway through inference until
    `release` is set. Its work is WORK units for any CT."""

    def __init__(self, error=None, hold=False, second=False):
        self.error, self.running, self.most_at_once, self.second = error, 0, 0, second
        self.halfway, self.release = threading.Event(), threading.Event()
        if not hold:
            self.release.set()

    def describe(self):
        return {"engine": "stand-in"}

    def work(self, ct):
        return WORK

    def segment(self, ct, timer, progress=None):
        report = progress or (lambda done, total: None)
        self.running += 1
        self.most_at_once = max(self.most_at_once, self.running)
        try:
            with timer("inference"):
                report(0, WORK)
                time.sleep(0.05)
                report(WORK // 2, WORK)
                self.halfway.set()
                self.release.wait(5)
                if self.error:
                    raise self.error
                report(WORK, WORK)
            array = np.zeros(sitk.GetArrayViewFromImage(ct).shape, np.uint16)
            array[:3, :2, :2] = LIVER  # fits the smallest test CT (6 x 4 x 5)
            array[:2, 2:4, 3:5] = SPLEEN
            array[STRAY] = LIVER
            image = sitk.GetImageFromArray(array)
            image.CopyInformation(ct)
            if not self.second:
                return Segmentation(image)
            fallback = sitk.GetImageFromArray(np.full(array.shape, VESSEL, np.uint8))  # every second label a vessel
            fallback.CopyInformation(ct)
            return Segmentation(image, second=fallback)
        finally:
            self.running -= 1


class AddOn:
    """`vessels`: marks a liver voxel as hepatic vessel; `skip`: returns None; `fail`: raises."""

    def __init__(self, behaviour):
        self.behaviour = behaviour

    def describe(self):
        return {"addon": self.behaviour}

    def hand_back(self, image):
        array = sitk.GetArrayFromImage(image)
        array[array == VESSEL] = LIVER  # as the liver add-on: the base model's vessels go back to the liver
        handed = sitk.GetImageFromArray(array)
        handed.CopyInformation(image)
        return handed

    second_labels = hand_back  # it fills no organ

    def run(self, ct, label_map):
        if self.behaviour == "fail":
            raise ValueError("nnU-Net crashed")
        if self.behaviour == "skip":
            return None
        array = sitk.GetArrayFromImage(label_map)
        array[1, 1, 1] = VESSEL  # inside the liver
        image = sitk.GetImageFromArray(array)
        image.CopyInformation(label_map)
        return image


class Server:
    """The running app (`client`) and what its stand-in load() and meshing saw."""

    client: TestClient

    def __init__(self, device, engine, addons, load_hook):
        self.device, self.engine, self.addons, self.load_hook = device, engine, addons, load_hook
        self.loads, self.meshed = 0, []

    def load(self):
        self.loads += 1
        if self.load_hook:
            self.load_hook(self.loads)
        return pipeline.Loaded(self.device, {SegmentationModel.nv_segment_ct: self.engine}, self.addons)

    def mesh(self, folder):
        self.meshed.append(folder)

    def post(self, upload, file_type="nifti", **data):
        return self.client.post("/new-job", files={"file": ("upload", upload)}, data={"file_type": file_type, **data})


@pytest.fixture
def start_server(monkeypatch, tmp_path):
    """`start_server(engine=…, addons=…, load_hook=…)` starts the app with a fresh runner and a temporary data folder.

    The runner loads at startup, so a test's engine and add-ons go in here; `load_hook(n)` runs inside the n-th load().
    """
    monkeypatch.setenv("HOLO_DATA_DIR", str(tmp_path))
    monkeypatch.setattr(log, "setup_logging", lambda: None)  # main calls it on import: keep the tests' logs out
    from holo import main

    monkeypatch.setattr(runner, "_queue", queue.Queue())
    monkeypatch.setattr(runner, "_thread", None)
    for name, fresh in {"_waiting": [], "_running": None, "_loaded": None, "_rates": None, "_sizes": {}}.items():
        monkeypatch.setattr(runner, name, fresh)
    stack = contextlib.ExitStack()

    def start(engine=None, addons=None, load_hook=None):
        addons = {"kidney": AddOn("fail"), "liver": AddOn("vessels")} if addons is None else addons
        server = Server(setup("cpu"), engine or Engine(), addons, load_hook)
        monkeypatch.setattr(pipeline, "load", server.load)
        monkeypatch.setattr(pipeline, "_mesh", lambda label_map, folder, *grid: server.mesh(folder))
        server.client = stack.enter_context(TestClient(main.app))  # runs the lifespan: starts the runner
        return server

    yield start
    stack.close()
    if runner._thread is not None:
        runner._thread.join(5)


@pytest.fixture
def server(start_server):
    return start_server()


def nifti(tmp_path):
    return nifti_upload(tmp_path, np.full((6, 8, 10), 40, np.int16))[1]


def wait(server, job_id, *statuses, timeout=10.0):
    end = time.monotonic() + timeout
    while True:
        response = server.client.get("/job-status", params={"job_id": job_id})
        if response.is_success:
            found = JobStatus.model_validate(response.json())
            if found.status in statuses:
                return found
        if time.monotonic() >= end:
            raise AssertionError(f"job {job_id}: {response.text}, expected {statuses}")
        time.sleep(0.01)


def folder_of(job_id, tmp_path):
    return tmp_path / "jobs" / job_id


# ---------------------------------------------------------------- a job end to end


def test_nifti_job_runs_to_done(server, tmp_path):
    response = server.post(nifti(tmp_path))
    assert response.status_code == 200
    job_id = response.json()["id"]
    assert wait(server, job_id, "done").msg is None
    folder = folder_of(job_id, tmp_path)
    assert sorted(p.name for p in folder.iterdir()) == [
        "ct.nii",
        "labels.json",
        "labels.nii",
        "labels.nii.gz",
        "run.json",
    ]
    assert server.meshed == [folder]

    ct, label_map = sitk.ReadImage(str(folder / "ct.nii")), sitk.ReadImage(str(folder / "labels.nii"))
    assert label_map.GetPixelID() == sitk.sitkUInt16
    assert label_map.GetSize() == ct.GetSize()
    for get in (sitk.Image.GetSpacing, sitk.Image.GetOrigin, sitk.Image.GetDirection):
        assert get(label_map) == get(ct)
    array = sitk.GetArrayFromImage(label_map)
    assert array[STRAY] == 0  # post-processing ran

    table = json.loads((folder / "labels.json").read_text(encoding="utf-8"))
    voxel_ml = np.prod(label_map.GetSpacing()) / 1000
    assert set(table) == {str(LIVER), str(SPLEEN)}
    for label_id, entry in table.items():
        assert entry == labels.table_for({int(label_id): (array == int(label_id)).sum()}, voxel_ml, LABELS)[label_id]


def test_run_json_records_the_job(server, tmp_path):
    job_id = server.post(nifti(tmp_path)).json()["id"]
    wait(server, job_id, "done")
    record = json.loads((folder_of(job_id, tmp_path) / "run.json").read_text(encoding="utf-8"))
    assert record["status"] == "done" and record["job"] == job_id and record["model"] == "nv-segment-ct"
    assert record["voxels"] == 480 and record["ct"]["size"] == [10, 8, 6]
    assert set(record["versions"]) == {"python", "torch", "monai", "simpleitk"}
    assert record["engine"] == {"engine": "stand-in"}
    stages = record["timing"]["stages"]
    assert {"writing ct", "inference", "post-processing", "writing labels", "meshing"} <= set(stages)
    assert {"peak_device_gb", "peak_ram_gb"} <= set(record["timing"]) and record["seconds"] >= 0
    assert record["warnings"] == ["Height check skipped: 0 vertebrae to measure from, fewer than 3"]  # no spine


def test_done_job_listed_with_downloadable_files(server, tmp_path):
    job_id = server.post(nifti(tmp_path)).json()["id"]
    wait(server, job_id, "done")
    (folder_of(job_id, tmp_path) / "mesh-coloured.mz3").write_bytes(b"mesh")  # meshing is a stand-in here
    parts = [{"label": 1, "first_vertex": 0, "vertex_count": 3, "first_face": 0, "face_count": 1}]
    (folder_of(job_id, tmp_path) / "mesh-parts.json").write_text(json.dumps(parts), encoding="utf-8")

    assert server.client.get("/job-status", params={"job_id": job_id}).json() == {
        "status": "done",
        "msg": None,
        **NO_ESTIMATE,
    }
    (record,) = server.client.get("/records").json()
    assert record["id"] == job_id
    assert [(f["id"], f["file_type"], f["mesh_style"]) for f in record["files"]] == [
        (f"{job_id}-ct", "nifti", None),
        (f"{job_id}-labels", "nifti_segmented", None),
        (f"{job_id}-label-table", "label_table", None),
        (f"{job_id}-mesh-coloured", "mz3", "coloured"),
        (f"{job_id}-mesh-parts", "mesh_parts", None),
    ]
    assert server.client.get(f"/files/{job_id}-mesh-parts").json() == parts
    table = server.client.get(f"/files/{job_id}-label-table").json()
    assert table == json.loads((folder_of(job_id, tmp_path) / "labels.json").read_text(encoding="utf-8"))
    assert server.client.get(f"/files/{job_id}-mesh-coloured").content == b"mesh"
    ct = server.client.get(f"/files/{job_id}-ct").content
    assert ct == (folder_of(job_id, tmp_path) / "ct.nii").read_bytes()


def test_the_label_map_is_sent_gzipped_to_clients_that_accept_it(server, tmp_path):
    job_id = server.post(nifti(tmp_path)).json()["id"]
    wait(server, job_id, "done")
    folder = folder_of(job_id, tmp_path)
    url = f"/files/{job_id}-labels"

    gzipped = server.client.get(url, headers={"Accept-Encoding": "gzip"})
    assert gzipped.headers["content-encoding"] == "gzip" and gzipped.headers["vary"] == "Accept-Encoding"
    assert int(gzipped.headers["content-length"]) == (folder / "labels.nii.gz").stat().st_size
    assert gzipped.content == (folder / "labels.nii").read_bytes()  # unpacked by the client: the same bytes
    plain = server.client.get(url, headers={"Accept-Encoding": "identity"})
    assert "content-encoding" not in plain.headers and plain.content == (folder / "labels.nii").read_bytes()
    (folder / "labels.nii.gz").unlink()  # a job from before the copy was kept: sent as it is
    assert "content-encoding" not in server.client.get(url, headers={"Accept-Encoding": "gzip"}).headers
    ct = server.client.get(f"/files/{job_id}-ct", headers={"Accept-Encoding": "gzip"})
    assert "content-encoding" not in ct.headers and "vary" not in ct.headers


@pytest.mark.parametrize(
    ("header", "taken"),
    [
        ("gzip", True),
        ("gzip, deflate, br", True),
        ("GZIP;Q=0.5", True),
        ("x-gzip", True),
        ("*", True),
        ("identity", False),
        ("", False),
        ("gzip;q=0, identity", False),
        ("gzip; q=0.000", False),
        ("*;q=0", False),
        ("gzip;q=0, *", False),  # listed: its own weight counts, not the wildcard's
        ("*;q=0, gzip;q=1", True),
        ("gzip;q=nonsense", False),
    ],
)
def test_gzip_is_sent_only_when_the_header_takes_it(header, taken):
    from holo.main import accepts_gzip

    assert accepts_gzip(header) is taken


def test_a_client_refusing_gzip_gets_the_plain_label_map(server, tmp_path):
    job_id = server.post(nifti(tmp_path)).json()["id"]
    wait(server, job_id, "done")
    plain = server.client.get(f"/files/{job_id}-labels", headers={"Accept-Encoding": "gzip;q=0, identity"})
    assert "content-encoding" not in plain.headers
    assert plain.content == (folder_of(job_id, tmp_path) / "labels.nii").read_bytes()


def test_record_name_is_trimmed_and_persists_across_restart(start_server, tmp_path, monkeypatch):
    from holo.main import app

    job_id = "1" * 32
    folder = folder_of(job_id, tmp_path)
    folder.mkdir(parents=True)
    (folder / "run.json").write_text(json.dumps({"status": "done"}), encoding="utf-8")
    start_server()  # install the engine stand-in
    runner.stop()
    assert runner._thread is not None
    runner._thread.join(5)
    assert not runner._thread.is_alive()
    monkeypatch.setattr(runner, "_queue", queue.Queue())

    with TestClient(app) as client:
        assert client.get("/records").json() == [{"id": job_id, "files": [], "name": None}]
        response = client.patch(f"/records/{job_id}", json={"name": "  Follow-up CT  "})
        assert response.status_code == 204
        assert response.content == b""
    assert runner._thread is not None
    runner._thread.join(5)
    assert not runner._thread.is_alive()

    with TestClient(app) as client:
        assert client.get("/records").json() == [{"id": job_id, "files": [], "name": "Follow-up CT"}]


@pytest.mark.parametrize("name", ["", "  \t ", "x" * 101])
def test_invalid_record_name_is_rejected(server, tmp_path, name):
    job_id = server.post(nifti(tmp_path)).json()["id"]
    wait(server, job_id, "done")
    assert server.client.patch(f"/records/{job_id}", json={"name": name}).status_code == 422
    assert server.client.get("/records").json()[0]["name"] is None


def test_delete_removes_record_and_files(server, tmp_path):
    job_id = "1" * 32
    folder = folder_of(job_id, tmp_path)
    folder.mkdir(parents=True)
    (folder / "run.json").write_text(json.dumps({"status": "done"}), encoding="utf-8")
    for name in ("ct.nii", "labels.nii", "labels.json", "mesh-coloured.mz3", "mesh-textured.mz3", "mesh-parts.json"):
        (folder / name).write_bytes(b"scan output")
    (record,) = server.client.get("/records").json()
    assert len(record["files"]) == 6

    response = server.client.delete(f"/records/{job_id}")
    assert response.status_code == 204
    assert response.content == b""
    assert not folder.exists()
    assert server.client.get("/records").json() == []
    for file in record["files"]:
        assert_error(server.client.get(f"/files/{file['id']}"), 404, "file_not_found")
    assert_error(server.client.delete(f"/records/{job_id}"), 404, "record_not_found")
    assert_error(server.client.patch(f"/records/{job_id}", json={"name": "Missing scan"}), 404, "record_not_found")


def test_record_with_an_open_file_is_kept_whole(server, tmp_path, monkeypatch):
    job_id = "1" * 32
    folder = folder_of(job_id, tmp_path)
    folder.mkdir(parents=True)
    (folder / "run.json").write_text(json.dumps({"status": "done"}), encoding="utf-8")
    (folder / "ct.nii").write_bytes(b"scan output")
    rename = Path.rename

    def in_use(self, target):  # how Windows refuses to move a folder while one of its files is open
        if self == folder:
            raise PermissionError(32, "The process cannot access the file because it is being used by another process")
        return rename(self, target)

    monkeypatch.setattr(Path, "rename", in_use)
    assert_error(server.client.delete(f"/records/{job_id}"), 409, "file_in_use")
    assert (folder / "ct.nii").read_bytes() == b"scan output"
    assert [record["id"] for record in server.client.get("/records").json()] == [job_id]

    monkeypatch.setattr(Path, "rename", rename)
    assert server.client.delete(f"/records/{job_id}").status_code == 204
    assert not folder.exists()
    assert not (tmp_path / "deleted").exists()


def test_queued_and_running_jobs_cannot_be_deleted(start_server, tmp_path):
    engine = Engine(hold=True)
    server = start_server(engine=engine)
    running = server.post(nifti(tmp_path)).json()["id"]
    try:
        assert engine.halfway.wait(5)
        queued = server.post(nifti(tmp_path)).json()["id"]
        for job_id in (running, queued):
            assert_error(server.client.delete(f"/records/{job_id}"), 409, "job_not_finished")
    finally:
        engine.release.set()
    for job_id in (running, queued):
        wait(server, job_id, "done")


def test_job_past_its_time_limit_fails_and_the_next_runs(start_server, tmp_path, monkeypatch):
    engine = Engine(hold=True)
    monkeypatch.setattr(runner, "limit", lambda size, addons, rates: 30.0 if engine.release.is_set() else 0.3)
    server = start_server(engine=engine)
    stuck = server.post(nifti(tmp_path)).json()["id"]
    failed = wait(server, stuck, "error")
    assert failed.msg == "The job took longer than its time limit of 1 minute and was stopped."
    engine.release.set()  # the next job runs while the stuck one's thread is still out there
    wait(server, server.post(nifti(tmp_path)).json()["id"], "done")
    thread = next((t for t in threading.enumerate() if t.name == f"job-{stuck[:8]}"), None)
    if thread is not None:
        thread.join(5)
    assert wait(server, stuck, "error").msg == failed.msg  # its own record didn't overwrite the failure
    assert not (folder_of(stuck, tmp_path) / "labels.nii").exists()  # it stopped at the next stage


def test_time_limit_from_the_estimate():
    rates = eta.Rates(inference=1.0, preparing=0.0, finishing=0.0)
    assert runner.limit(1000, [], rates) == 3000  # 3x the estimate
    assert runner.limit(10, [], rates) == 600  # at least 10 minutes


@pytest.mark.parametrize(("size", "rates"), [(None, eta.Rates(1.0, 0.0, 0.0)), (1000, None)])
def test_time_limit_without_an_estimate(monkeypatch, size, rates):
    monkeypatch.delenv("HOLO_JOB_LIMIT_WITHOUT_ESTIMATE_MIN", raising=False)
    assert runner.limit(size, [], rates) == 7200
    monkeypatch.setenv("HOLO_JOB_LIMIT_WITHOUT_ESTIMATE_MIN", "30")
    assert runner.limit(size, [], rates) == 1800


@pytest.mark.parametrize("file_id", ["0" * 32 + "-ct", "..-ct", "{job}-run.json", "{job}"])
def test_unknown_files_and_jobs_get_404(server, tmp_path, file_id):
    job_id = server.post(nifti(tmp_path)).json()["id"]
    wait(server, job_id, "done")
    assert_error(server.client.get(f"/files/{file_id.format(job=job_id)}"), 404, "file_not_found")
    assert_error(server.client.get("/job-status", params={"job_id": "0" * 32}), 404, "job_not_found")


def test_status_after_restart_comes_from_run_json(start_server, tmp_path):
    job_id = "1" * 32
    folder = folder_of(job_id, tmp_path)
    folder.mkdir(parents=True)
    (folder / "run.json").write_text(json.dumps({"job": job_id, "status": "done"}), encoding="utf-8")

    server = start_server()
    assert server.client.get("/job-status", params={"job_id": job_id}).json() == {
        "status": "done",
        "msg": None,
        **NO_ESTIMATE,
    }


def test_interrupted_job_is_marked_as_error_on_startup(start_server, tmp_path):
    job_id = "1" * 32
    folder = folder_of(job_id, tmp_path)
    folder.mkdir(parents=True)
    (folder / "run.json").write_text(json.dumps({"job": job_id, "status": "in_progress"}), encoding="utf-8")

    server = start_server()
    response = server.client.get("/job-status", params={"job_id": job_id})

    assert response.status_code == 200
    assert response.json() == {
        "status": "error",
        "msg": "The server restarted before this job finished.",
        **NO_ESTIMATE,
    }


def test_dicom_zip_job_runs_to_done(server, tmp_path):
    write_series(tmp_path / "scan", n=6)
    response = server.post(zip_upload(tmp_path / "scan"), "dicom")
    assert response.status_code == 200
    wait(server, response.json()["id"], "done")


# ---------------------------------------------------------------- rejected uploads


def bad_uploads(tmp_path):
    write_series(tmp_path / "mr", modality="MR")
    return {
        "corrupt zip": (b"not a zip", "dicom"),
        "MR series": (zip_upload(tmp_path / "mr"), "dicom"),
        "path escape": (zip_upload(entries=[("../evil.dcm", b"x", 0o100644)]), "dicom"),
        "2D NIfTI": (nifti_upload(tmp_path, np.zeros((5, 6), np.int16), dims=2)[1], "nifti"),
        "not NIfTI": (b"not a nifti", "nifti"),
    }


@pytest.mark.parametrize("case", ["corrupt zip", "MR series", "path escape", "2D NIfTI", "not NIfTI"])
def test_bad_upload_rejected_with_400(server, tmp_path, case):
    upload, file_type = bad_uploads(tmp_path)[case]
    response = server.post(upload, file_type)
    assert_error(response, 400, "unreadable_scan")
    assert not (tmp_path / "jobs").exists()


def test_over_voxel_limit_rejected_with_413(server, tmp_path, monkeypatch):
    monkeypatch.setenv("HOLO_MAX_VOXELS", "479")
    response = server.post(nifti(tmp_path))
    assert_error(response, 413, "scan_too_large")
    assert response.json()["detail"] == "The scan has 480 voxels, over this server's limit of 479."
    assert not (tmp_path / "jobs").exists()


def test_dicom_series_used_kept_in_run_json(server, tmp_path):
    write_series(tmp_path / "scan", n=6, tags={"0008|103e": "Chest 1.5", "0018|0050": "1.5"})
    job_id = server.post(zip_upload(tmp_path / "scan"), "dicom").json()["id"]
    wait(server, job_id, "done")
    run = json.loads((folder_of(job_id, tmp_path) / "run.json").read_text())
    assert (run["series"]["description"], run["series"]["thickness"], run["series"]["files"]) == ("Chest 1.5", 1.5, 6)


def test_read_corrections_kept_in_run_json_warnings(server, tmp_path):
    write_series(tmp_path / "scan", n=5, gaps=[2.5, 2.5, 5.0, 2.5])
    job_id = server.post(zip_upload(tmp_path / "scan"), "dicom").json()["id"]
    wait(server, job_id, "done")
    run = json.loads((folder_of(job_id, tmp_path) / "run.json").read_text())
    assert run["warnings"][0].startswith("1 missing or unevenly spaced slice filled in by interpolation")


def test_dicom_over_voxel_limit_rejected_with_413(server, tmp_path, monkeypatch):
    write_series(tmp_path / "scan", n=6)  # 5 x 4 x 6 = 120 voxels
    monkeypatch.setenv("HOLO_MAX_VOXELS", "119")
    assert_error(server.post(zip_upload(tmp_path / "scan"), "dicom"), 413, "scan_too_large")


def test_upload_over_size_limit_rejected_with_413(server, tmp_path, monkeypatch):
    monkeypatch.setenv("HOLO_MAX_UPLOAD_MB", "1")
    response = server.post(io.BytesIO(bytes(2**20)))
    assert_error(response, 413, "upload_too_large")
    assert response.json()["detail"] == "The upload is over this server's limit of 1 MB."
    assert not (tmp_path / "jobs").exists()


def test_upload_without_length_cut_off_at_size_limit(server, tmp_path, monkeypatch):
    """A chunked upload has no Content-Length: refused once the limit has arrived."""
    monkeypatch.setenv("HOLO_MAX_UPLOAD_MB", "1")
    pieces = (bytes(2**18) for _ in range(8))  # 2 MB
    response = server.client.post(
        "/new-job", content=pieces, headers={"content-type": "multipart/form-data; boundary=x"}
    )
    assert_error(response, 413, "upload_too_large")
    assert not (tmp_path / "jobs").exists()


def test_upload_under_size_limit_accepted(server, tmp_path, monkeypatch):
    monkeypatch.setenv("HOLO_MAX_UPLOAD_MB", "1")
    assert server.post(nifti(tmp_path)).status_code == 200


def test_zip_over_file_limit_rejected_with_413(server, tmp_path, monkeypatch):
    write_series(tmp_path / "s", n=6)
    monkeypatch.setenv("HOLO_MAX_ZIP_FILES", "5")
    response = server.post(zip_upload(tmp_path / "s"), "dicom")
    assert_error(response, 413, "upload_too_large")
    assert response.json()["detail"] == "The ZIP has 6 files, over this server's limit of 5"


@pytest.mark.parametrize(
    "data",
    [{"addons": ["lung"]}, {"model": "ts-specialist-kidney"}, {"file_type": "mz3"}],  # mz3: an output type
)
def test_unknown_model_addon_or_upload_type_rejected(server, tmp_path, data):
    assert server.post(nifti(tmp_path), **data).status_code == 422


# ---------------------------------------------------------------- failures inside a job


@pytest.mark.parametrize(
    ("error", "message"),
    [
        (RuntimeError("Out of memory\nat some C++ frame"), "Out of memory"),
        (
            RuntimeError("Exception thrown in SimpleITK: /x/sitkReader.cxx:97:\nsitk::ERROR: Unable to read"),
            "Unable to read",
        ),
        (ValueError(), "ValueError"),
        (ValueError("\n\n  second line  "), "second line"),
        (ValueError("x" * 500), "x" * (199) + "…"),
    ],
)
def test_engine_error_ends_job_with_short_message(start_server, tmp_path, error, message):
    server = start_server(engine=Engine(error))
    job_id = server.post(nifti(tmp_path)).json()["id"]
    assert wait(server, job_id, "error").msg == message
    folder = folder_of(job_id, tmp_path)
    record = json.loads((folder / "run.json").read_text(encoding="utf-8"))
    assert record["status"] == "error" and record["error"] == str(error)
    assert type(error).__name__ in record["traceback"]
    assert not (folder / "labels.nii").exists()


def test_meshing_error_fails_job_after_labels(server, tmp_path):
    def broken(folder):
        raise OSError("mesh failed")

    server.mesh = broken
    job_id = server.post(nifti(tmp_path)).json()["id"]
    assert wait(server, job_id, "error").msg == "mesh failed"
    assert (folder_of(job_id, tmp_path) / "labels.nii").exists()


@pytest.mark.parametrize(
    ("ready", "expected"),
    [
        ({"kidney": AddOn("fail"), "liver": AddOn("vessels")}, {"failed": {"kidney": "nnU-Net crashed"}, "ran": True}),
        ({"liver": AddOn("skip")}, {"unavailable": ["kidney"], "skipped": ["liver"], "ran": False}),
    ],
)
@pytest.mark.parametrize("sent", [["liver", "", "kidney", "liver"], ["liver,kidney", "liver"]])  # curl; Swagger UI
def test_addon_outcomes_recorded_and_job_continues(start_server, tmp_path, ready, expected, sent):
    server = start_server(addons=ready)
    job_id = server.post(nifti(tmp_path), addons=sent).json()["id"]
    wait(server, job_id, "done")
    folder = folder_of(job_id, tmp_path)
    outcome = json.loads((folder / "run.json").read_text(encoding="utf-8"))["addons"]
    assert outcome["requested"] == ["liver", "kidney"]  # split on commas; repeats and empty values dropped
    assert outcome["failed"] == expected.get("failed", {})
    assert outcome["unavailable"] == expected.get("unavailable", [])
    assert outcome["skipped"] == expected.get("skipped", [])
    assert (outcome["run"] == [{"addon": "vessels"}]) == expected["ran"]
    table = json.loads((folder / "labels.json").read_text(encoding="utf-8"))
    assert (str(VESSEL) in table) == expected["ran"]
    if expected["ran"]:
        assert (table[str(VESSEL)]["name"], table[str(VESSEL)]["parent"]) == ("hepatic vessel", LIVER)


@pytest.mark.parametrize(("sent", "handed_back"), [("liver", True), ("", False)])
def test_second_labels_lose_the_structures_an_addon_replaced(start_server, tmp_path, monkeypatch, sent, handed_back):
    seen = []
    clean_up = pipeline._clean_up
    monkeypatch.setattr(pipeline, "_clean_up", lambda *args: seen.append(args[2]) or clean_up(*args))
    server = start_server(engine=Engine(second=True), addons={"liver": AddOn("vessels")})
    wait(server, server.post(nifti(tmp_path), addons=sent).json()["id"], "done")
    (second,) = seen
    assert set(np.unique(sitk.GetArrayViewFromImage(second))) == {LIVER if handed_back else VESSEL}


@pytest.mark.parametrize("data", [{}, {"addons": ""}])  # Swagger UI sends one empty item by default
def test_addons_only_when_requested(server, tmp_path, data):
    job_id = server.post(nifti(tmp_path), **data).json()["id"]
    wait(server, job_id, "done")
    outcome = json.loads((folder_of(job_id, tmp_path) / "run.json").read_text(encoding="utf-8"))["addons"]
    assert outcome == {"requested": [], "run": [], "skipped": [], "unavailable": [], "failed": {}}


# ---------------------------------------------------------------- the runner


def test_jobs_run_one_at_a_time_in_order(server, tmp_path):
    ids = [server.post(nifti(tmp_path)).json()["id"] for _ in range(3)]
    for job_id in ids:
        wait(server, job_id, "done")
    assert server.engine.most_at_once == 1
    finished = [json.loads((folder_of(i, tmp_path) / "run.json").read_text(encoding="utf-8"))["started"] for i in ids]
    assert finished == sorted(finished)


def test_job_waits_in_queue_while_engine_loads(start_server, tmp_path):
    loaded = threading.Event()
    server = start_server(load_hook=lambda n: loaded.wait(5))
    response = server.post(nifti(tmp_path))
    assert response.status_code == 200  # answered while loading
    job_id = response.json()["id"]
    time.sleep(0.1)
    found = server.client.get("/job-status", params={"job_id": job_id}).json()
    assert found == {"status": "in_queue", "msg": None, "queue_position": 0, "eta_seconds": None}  # no rates yet
    loaded.set()
    wait(server, job_id, "done")


def test_failed_load_fails_waiting_jobs_then_next_job_retries(start_server, tmp_path):
    first_load = threading.Event()

    def hook(n):
        if n == 1:
            first_load.wait(5)
            raise RuntimeError("no internet")

    server = start_server(load_hook=hook)
    waiting = [server.post(nifti(tmp_path)).json()["id"] for _ in range(2)]
    first_load.set()
    for job_id in waiting:
        assert wait(server, job_id, "error").msg == "The segmentation engine could not start: no internet"
    retried = server.post(nifti(tmp_path)).json()["id"]
    wait(server, retried, "done")
    assert server.loads == 2


def test_status_estimates_the_running_job_and_the_ones_waiting(start_server, tmp_path, monkeypatch):
    stopped = eta.clock()
    monkeypatch.setattr(eta, "clock", lambda: stopped)  # the estimates' clock stands still: exact answers
    engine = Engine(hold=True)
    server = start_server(engine=engine)
    running = server.post(nifti(tmp_path)).json()["id"]
    assert engine.halfway.wait(5)
    waiting = server.post(nifti(tmp_path), addons="liver").json()["id"]

    first, second = (server.client.get("/job-status", params={"job_id": i}).json() for i in (running, waiting))
    rates = eta.DEFAULTS["cpu"]
    after_inference = rates.finishing * WORK  # halfway in no time: this job's pace says the rest takes none either
    assert (first["status"], first["queue_position"], first["eta_seconds"]) == (
        "in_progress", 0, math.ceil(after_inference),
    )  # fmt: skip
    whole = eta.full(WORK, ["liver"], rates)  # after the running one
    assert (second["status"], second["queue_position"], second["eta_seconds"]) == (
        "in_queue", 1, math.ceil(after_inference + whole),
    )  # fmt: skip

    engine.release.set()
    for job_id in (running, waiting):
        found = wait(server, job_id, "done")
        assert (found.queue_position, found.eta_seconds) == (None, None)


class Unsized(Engine):
    def work(self, ct):
        raise ValueError("odd CT")


def test_jobs_still_run_when_their_size_cannot_be_worked_out(start_server, tmp_path):
    """The estimate is left out (null), never the job."""
    engine = Unsized(hold=True)
    server = start_server(engine=engine)
    running = server.post(nifti(tmp_path)).json()["id"]
    assert engine.halfway.wait(5)
    waiting = server.post(nifti(tmp_path)).json()["id"]

    first, second = (server.client.get("/job-status", params={"job_id": i}).json() for i in (running, waiting))
    assert (first["status"], first["queue_position"], first["eta_seconds"]) == ("in_progress", 0, None)
    assert (second["status"], second["queue_position"], second["eta_seconds"]) == ("in_queue", 1, None)
    engine.release.set()
    for job_id in (running, waiting):
        wait(server, job_id, "done")


def test_a_device_type_without_default_rates_still_runs_jobs(start_server, tmp_path, monkeypatch):
    """No estimates on it (null), but the runner carries on."""
    monkeypatch.setattr(eta, "DEFAULTS", {})
    engine = Engine(hold=True)
    server = start_server(engine=engine)
    job_id = server.post(nifti(tmp_path)).json()["id"]
    assert engine.halfway.wait(5)
    found = server.client.get("/job-status", params={"job_id": job_id}).json()
    assert (found["status"], found["queue_position"], found["eta_seconds"]) == ("in_progress", 0, None)
    engine.release.set()
    wait(server, job_id, "done")


def test_jobs_keep_their_place_while_a_failed_load_is_retried(start_server, tmp_path):
    retrying = threading.Event()

    def hook(n):
        if n == 1:
            raise RuntimeError("no internet")
        retrying.wait(5)

    server = start_server(load_hook=hook)
    end = time.monotonic() + 5
    while server.loads < 1 and time.monotonic() < end:
        time.sleep(0.01)
    first, second = (server.post(nifti(tmp_path)).json()["id"] for _ in range(2))
    while server.loads < 2 and time.monotonic() < end:  # the first job makes it load again
        time.sleep(0.01)

    statuses = [server.client.get("/job-status", params={"job_id": i}).json() for i in (first, second)]
    assert [(s["status"], s["queue_position"], s["eta_seconds"]) for s in statuses] == [
        ("in_queue", 0, None),  # no estimate before a load has worked
        ("in_queue", 1, None),
    ]
    retrying.set()
    for job_id in (first, second):
        wait(server, job_id, "done")


def test_each_add_on_is_reported_to_the_estimate_whatever_its_outcome(start_server, tmp_path, monkeypatch):
    finished = []
    monkeypatch.setattr(eta.Progress, "addon_finished", lambda self, name: finished.append(name))
    server = start_server(addons={"kidney": AddOn("fail"), "liver": AddOn("skip")})
    wait(server, server.post(nifti(tmp_path), addons=["kidney", "liver"]).json()["id"], "done")
    assert finished == ["kidney", "liver"]


def test_rates_learned_from_each_finished_job(server, tmp_path):
    wait(server, server.post(nifti(tmp_path)).json()["id"], "done")
    end = time.monotonic() + 5
    while runner._rates == eta.DEFAULTS["cpu"] and time.monotonic() < end:  # learned just after the status is saved
        time.sleep(0.01)
    assert runner._rates is not None
    assert runner._rates.inference < eta.DEFAULTS["cpu"].inference  # the stand-in's inference takes 0.05 s


class TensorEngine(Engine):
    """Holds a tensor while it segments, like the real engine's buffers. `fail`: raises a fresh error from inside;
    `cycle`: the tensor sits in a reference cycle, which only the garbage collector frees."""

    def __init__(self, fail=False, cycle=False):
        super().__init__()
        self.fail, self.cycle, self.tensors = fail, cycle, []

    def segment(self, ct, timer, progress=None):
        scores = torch.zeros(1000)
        self.tensors.append(weakref.ref(scores))
        if self.cycle:
            holder = {"scores": scores}
            holder["itself"] = holder
            del scores, holder
        if self.fail:
            raise RuntimeError("out of memory")
        return super().segment(ct, timer, progress)


@pytest.fixture
def cache_test(monkeypatch):
    """For the device-cache tests: the garbage collector off, so only the runner's own gc.collect() frees a cycle;
    and the runner logging to a logger of its own, outside pytest's capture: that keeps each record, so a logged
    error's traceback and the tensors it holds (the server's own handlers write it and let go)."""
    quiet = logging.Logger("runner, outside pytest's capture")  # noqa: LOG001 (getLogger's would reach pytest)
    quiet.addHandler(logging.NullHandler())
    monkeypatch.setattr(runner, "log", quiet)
    was_enabled = gc.isenabled()
    gc.disable()
    yield
    if was_enabled:
        gc.enable()


def wait_for(calls, n, timeout=5.0):
    """The job's status is saved before the runner empties the cache: wait for the calls to arrive."""
    end = time.monotonic() + timeout
    while len(calls) < n and time.monotonic() < end:
        time.sleep(0.01)


@pytest.mark.parametrize(
    ("fail", "cycle"), [(False, False), (True, False), (False, True)], ids=["done", "error", "cycle"]
)
def test_device_cache_emptied_after_loading_and_each_job(start_server, tmp_path, monkeypatch, cache_test, fail, cycle):
    """After a job, once its tensors are gone: a failed job's only when its traceback is, a cycle's after gc."""
    engine = TensorEngine(fail, cycle)
    calls = []

    def empty_cache_on(device):
        tensor = engine.tensors[-1]() if engine.tensors else None
        calls.append((len(engine.tensors), tensor is None))

    monkeypatch.setattr(devices, "empty_cache_on", empty_cache_on)
    server = start_server(engine=engine)
    job_id = server.post(nifti(tmp_path)).json()["id"]
    wait(server, job_id, "error" if fail else "done")
    wait_for(calls, 2)
    assert calls == [(0, True), (1, True)]  # after loading, before any job; after the job, its tensor freed


def test_device_cache_emptied_after_a_failed_load(start_server, monkeypatch, cache_test):
    """What a load had put on the device before it failed goes too: on the device a load picks (there's no Loaded)."""
    weights, calls = [], []
    monkeypatch.setattr(devices, "empty_cache_on", lambda device: calls.append((device, weights[0]() is None)))

    def hook(n):
        engine_weights = torch.zeros(1000)  # an engine loaded before a later one fails
        weights.append(weakref.ref(engine_weights))
        raise RuntimeError("no internet")

    start_server(load_hook=hook)
    wait_for(calls, 1)
    assert calls == [(devices.detect(), True)]


def test_runner_carries_on_when_emptying_the_cache_fails(server, tmp_path, monkeypatch):
    def broken(device):
        raise RuntimeError("driver error")

    monkeypatch.setattr(devices, "empty_cache_on", broken)
    for _ in range(2):
        wait(server, server.post(nifti(tmp_path)).json()["id"], "done")


# ---------------------------------------------------------------- contract


def test_contract_is_regenerated():
    from holo import main

    assert json.loads(OPENAPI.read_text(encoding="utf-8")) == main.app.openapi()


def assert_error(response, status_code: int, code: str) -> None:
    """An error reply as the contract has it: the status, a `detail` for people and a `code` for clients."""
    assert response.status_code == status_code
    body = response.json()
    assert body["code"] == code and isinstance(body["detail"], str) and body["detail"]
