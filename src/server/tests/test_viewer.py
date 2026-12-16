import json
import re
import shutil
import subprocess

import pytest
from fastapi.testclient import TestClient

from holo.jobs import store
from holo.main import app


def test_viewer_serves_mesh_parts_and_returns_404_for_older_jobs(tmp_path, monkeypatch):
    monkeypatch.setenv("HOLO_DATA_DIR", str(tmp_path))
    job_id, folder = store.new_job_folder()
    client = TestClient(app)
    url = f"/viewer/mesh-parts/{job_id}"

    response = client.get(url)
    assert response.status_code == 404
    assert response.json() == {"detail": f"No mesh parts for job {job_id}."}

    parts = [{"label": 6, "first_vertex": 0, "vertex_count": 3, "first_face": 0, "face_count": 1}]
    (folder / "mesh-parts.json").write_text(json.dumps(parts), encoding="utf-8")

    response = client.get(url)
    assert response.status_code == 200
    assert response.json() == parts

    invalid_folder = folder.parent / "invalid"
    invalid_folder.mkdir()
    (invalid_folder / "mesh-parts.json").write_text(json.dumps(parts), encoding="utf-8")
    assert client.get("/viewer/mesh-parts/invalid").status_code == 404


def test_viewer_serves_the_label_table_with_volumes(tmp_path, monkeypatch):
    monkeypatch.setenv("HOLO_DATA_DIR", str(tmp_path))
    job_id, folder = store.new_job_folder()
    client = TestClient(app)
    assert client.get(f"/viewer/labels/{job_id}").status_code == 404

    table = {
        "1": {"name": "liver", "parent": None, "ml": 1532.4},
        "116": {"name": "left kidney cyst", "parent": 14, "ml": 2.5},
    }
    (folder / "labels.json").write_text(json.dumps(table), encoding="utf-8")
    assert client.get(f"/viewer/labels/{job_id}").json() == table


def test_viewer_offers_every_addon_and_groups_the_circulatory_ones_and_the_rest():
    import re

    from holo.segmentation.addons import ADDONS, CIRCULATORY, STRUCTURES
    from holo.viewer import VIEWER_HTML

    boxes = re.findall(r'name="addons" value="([a-z_]+)"', VIEWER_HTML)
    assert sorted(boxes) == sorted(ADDONS)
    for group, names in (
        ("circulatory-list", CIRCULATORY),
        ("structure-list", STRUCTURES),
    ):  # what each list's box ticks
        listed = VIEWER_HTML.split(f'<div class="addon-list" id="{group}">')[1].split("</div>")[0]
        assert re.findall(r'value="([a-z_]+)"', listed) == list(names)


def test_viewer_renames_and_deletes_with_the_records_endpoints():
    """The results list's ✎ and 🗑 call the same routes the API offers, so a route change shows up here."""
    from holo.main import app
    from holo.viewer import VIEWER_HTML

    routes = {(method, route.path) for route in app.routes for method in getattr(route, "methods", ())}
    assert {("PATCH", "/records/{id}"), ("DELETE", "/records/{id}")} <= routes
    assert 'fetch(`/records/${record.id}`, {\n    method: "PATCH"' in VIEWER_HTML
    assert 'fetch(`/records/${record.id}`, { method: "DELETE" })' in VIEWER_HTML


# ---------------------------------------------------------------- the viewer's script, run in Node

NODE = shutil.which("node")


def viewer_functions(*names: str) -> str:
    """The viewer script's top-level functions of these names, as source: each runs against the test's stubs."""
    from holo.viewer import VIEWER_HTML

    found = []
    for name in names:
        start = re.search(rf"^(?:async )?function {name}\(", VIEWER_HTML, re.MULTILINE)
        assert start, name
        depth, opening = 0, VIEWER_HTML.index("{", VIEWER_HTML.index(")", start.end()))
        for end in range(opening, len(VIEWER_HTML)):  # braces balance in this script, template literals included
            depth += {"{": 1, "}": -1}.get(VIEWER_HTML[end], 0)
            if depth == 0:
                break
        found.append(VIEWER_HTML[start.start() : end + 1])
    return "\n".join(found)


def run_in_node(script: str) -> dict:
    """Runs `script` (an async module body that sets `result`) and returns `result`."""
    if NODE is None:
        pytest.skip("Node isn't installed")
    module = f"let result;\n{script}\nconsole.log(JSON.stringify(result));"
    done = subprocess.run(
        [NODE, "--input-type=module", "-e", module], capture_output=True, text=True, timeout=30, check=False
    )
    assert done.returncode == 0, done.stderr
    return json.loads(done.stdout)


# A NiiVue whose loads finish later (as a download does) and only then add their volumes; fetch answers empty.
VIEWER_STUBS = """
const later = (ms) => new Promise((done) => setTimeout(done, ms));
const nv = {
  meshes: [], volumes: [],
  async loadVolumes(volumes) { await later(30); this.volumes = [...volumes]; },  // replaces, as NiiVue does
  removeMesh(m) { this.meshes.splice(this.meshes.indexOf(m), 1); },
  removeVolume(v) { this.volumes.splice(this.volumes.indexOf(v), 1); },
  updateGLVolume() {},
  addMesh(m) { this.meshes.push(m); },
  setMeshShader() {},
};
let NVMesh = { async loadFromUrl({ url }) { await later(10); return { url, pts: [] }; } };  // a mesh, downloaded
const SOFT_SHADER = 0, partCentre = () => [0, 0, 0];
let current = null, parts = [], names = {}, mode = "3d", preferredMode = "3d", editing = null, lastRecords = [];
const element = () => ({ hidePopover() {}, showPopover() {}, disabled: false });
const $ = element, document = { querySelector: element };
const hiddenLabels = new Set(), organAlpha = new Map(), statuses = [];
const fetch = async () => ({ ok: true, json: async () => ({}) });
const hasFile = () => true, clearMeshHover = () => {}, renderRecords = () => {}, renderOrgans = () => {};
const applyMode = () => {}, loadRecords = async () => [];
const statusKinds = [];
const setStatus = (text, kind = "") => { statuses.push(text); statusKinds.push(kind); };
const failure = async () => "failed";
let loading = Promise.resolve(), uploads = 0;
"""


def test_deleting_the_last_result_while_it_loads_leaves_nothing_on_screen():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "remove")
        + """
const scan = { id: "a" };
show(scan);  // its volumes are still downloading
await later(5);
await remove(scan);
await loading;
await later(50);  // past the load's own finish, wherever it was queued
result = { volumes: nv.volumes.length, current };
"""
    )
    assert run_in_node(script) == {"volumes": 0, "current": None}


def test_a_result_chosen_after_deleting_the_last_one_stays_on_screen():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "remove")
        + """
const scan = { id: "a" };
show(scan);
await later(5);
const removed = remove(scan);
await later(1);
await show({ id: "b" });  // chosen before the clearing's turn (a new upload, say)
await removed;
await loading;
await later(50);
result = { volumes: nv.volumes.map((v) => v.url), current };
"""
    )
    assert run_in_node(script) == {"volumes": ["/files/b-ct", "/files/b-labels"], "current": "b"}


def test_a_mesh_that_fails_to_load_leaves_the_slices_and_says_so():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "loadMesh")
        + """
NVMesh = { async loadFromUrl() { throw new Error("bad mz3"); } };
await show({ id: "a" });
result = { volumes: nv.volumes.map((v) => v.url), mode, status: statuses.at(-1), kind: statusKinds.at(-1) };
"""
    )
    assert run_in_node(script) == {
        "volumes": ["/files/a-ct", "/files/a-labels"],
        "mode": "slices",
        "status": "The 3D model couldn't be loaded (bad mz3): showing slices.",
        "kind": "error",
    }


def test_the_mesh_shows_before_the_slices_download():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "loadMesh")
        + """
const order = [];
NVMesh = { async loadFromUrl({ url }) { order.push(url); return { url, pts: [] }; } };
const loadVolumes = nv.loadVolumes.bind(nv);
nv.loadVolumes = async (volumes) => { order.push(nv.meshes.length ? "volumes, mesh up" : "volumes, no mesh"); await loadVolumes(volumes); };
await show({ id: "a" });
result = { order, mode, status: statuses.at(-1) };
"""
    )
    assert run_in_node(script) == {"order": ["/files/a-mesh-textured", "volumes, mesh up"], "mode": "3d", "status": ""}


def test_an_uploaded_nifti_shows_as_slices_until_its_result_replaces_it():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "loadMesh", "previewUpload", "showPreview")
        + """
nv.meshes = [{ id: "old mesh" }];
const file = new Blob(["not read by the stub"]);
file.name = "scan.nii.gz";
await previewUpload(file);
const during = { volumes: nv.volumes.map((v) => [v.url.slice(0, 5), v.name]), meshes: nv.meshes.length, mode };
await show({ id: "a" });  // the job is done
result = { during, after: nv.volumes.map((v) => v.url), mode };
"""
    )
    assert run_in_node(script) == {
        "during": {"volumes": [["blob:", "scan.nii.gz"]], "meshes": 0, "mode": "slices"},
        "after": ["/files/a-ct", "/files/a-labels"],
        "mode": "3d",
    }


def test_a_result_chosen_while_an_upload_is_previewed_stays_on_screen():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "loadMesh", "previewUpload", "showPreview")
        + """
const file = new Blob(["x"]);
file.name = "scan.nii";
previewUpload(file);
await show({ id: "b" });  // chosen from the list before the preview's turn
await loading;
await later(50);
result = { volumes: nv.volumes.map((v) => v.url), current };
"""
    )
    assert run_in_node(script) == {"volumes": ["/files/b-ct", "/files/b-labels"], "current": "b"}


def test_an_upload_shows_its_slices_at_once_even_while_a_result_is_still_loading():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "loadMesh", "previewUpload", "showPreview")
        + """
show({ id: "a" });  // its CT still downloading
await later(5);
const file = new Blob(["x"]);
file.name = "scan.nii";
const done = previewUpload(file);
await later(35);  // the preview is in, the result's CT not yet
const early = nv.volumes.map((v) => v.name);
await done;  // the result's CT landed, then the preview came back
result = { early, after: nv.volumes.map((v) => v.name), mode, current: current.startsWith("upload") };
"""
    )
    assert run_in_node(script) == {"early": ["scan.nii"], "after": ["scan.nii"], "mode": "slices", "current": True}


def test_a_file_the_browser_cant_read_is_tried_once():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "loadMesh", "previewUpload", "showPreview")
        + """
let reads = 0;
nv.loadVolumes = async () => { reads++; throw new Error("not a NIfTI"); };
const file = new Blob(["x"]);
file.name = "broken.nii";
await previewUpload(file);
result = { reads };
"""
    )
    assert run_in_node(script) == {"reads": 1}


def test_an_upload_opens_in_3d_when_its_job_is_done_after_its_slices():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "loadMesh", "previewUpload", "showPreview", "showFinished")
        + """
const file = new Blob(["x"]);
file.name = "scan.nii";
await previewUpload(file);
preferredMode = "slices";  // Slices chosen while it segments
const during = mode;
await showFinished({ id: "a" });
result = { during, after: mode };
"""
    )
    assert run_in_node(script) == {"during": "slices", "after": "3d"}


def test_an_upload_that_fails_brings_back_the_result_shown_before():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "loadMesh", "previewUpload", "showPreview", "endPreview")
        + """
await show({ id: "a" });
const file = new Blob(["x"]);
file.name = "scan.nii";
previewUpload(file);
const preview = current;
await endPreview(preview, { id: "a" });  // the server rejected it
result = { volumes: nv.volumes.map((v) => v.url), current };
"""
    )
    assert run_in_node(script) == {"volumes": ["/files/a-ct", "/files/a-labels"], "current": "a"}


def test_an_upload_that_fails_with_no_result_before_leaves_nothing_on_screen():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "loadMesh", "previewUpload", "showPreview", "endPreview")
        + """
const file = new Blob(["x"]);
file.name = "scan.nii";
previewUpload(file);
await endPreview(current, undefined);
result = { volumes: nv.volumes.length, meshes: nv.meshes.length, current };
"""
    )
    assert run_in_node(script) == {"volumes": 0, "meshes": 0, "current": None}


def test_a_failed_upload_leaves_a_result_chosen_meanwhile_on_screen():
    script = (
        VIEWER_STUBS
        + viewer_functions("show", "load", "loadMesh", "previewUpload", "showPreview", "endPreview")
        + """
const file = new Blob(["x"]);
file.name = "scan.nii";
previewUpload(file);
const preview = current;
await show({ id: "b" });
await endPreview(preview, { id: "a" });
result = { volumes: nv.volumes.map((v) => v.url), current };
"""
    )
    assert run_in_node(script) == {"volumes": ["/files/b-ct", "/files/b-labels"], "current": "b"}


def test_show_all_makes_every_organ_visible_and_solid_again():
    script = (
        VIEWER_STUBS
        + viewer_functions("setOrganAlpha", "setOrgansVisible", "showAllOrgans")
        + """
let redraws = 0;
const redrawOrgans = () => { redraws++; };
parts = [{ label: 1 }, { label: 2 }, { label: 3 }];
setOrganAlpha([parts[0]], 0);
setOrganAlpha([parts[1]], 0.4);
setOrgansVisible([parts[2]], false);
redraws = 0;
showAllOrgans();
result = { hidden: [...hiddenLabels], alphas: [...organAlpha], redraws };
"""
    )
    assert run_in_node(script) == {"hidden": [], "alphas": [], "redraws": 1}
