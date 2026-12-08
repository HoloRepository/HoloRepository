import json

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
