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
