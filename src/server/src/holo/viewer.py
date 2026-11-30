"""Standalone viewer for local iteration."""

import json

from fastapi import APIRouter, HTTPException, status
from fastapi.responses import HTMLResponse

from holo.jobs import store

router = APIRouter(include_in_schema=False)


@router.get("/")
async def viewer() -> HTMLResponse:
    return HTMLResponse(VIEWER_HTML)


@router.get("/viewer/labels/{job_id}")
async def viewer_labels(job_id: str) -> dict[str, dict[str, str | int | None]]:
    """The job's labels.json: names for the label ids, shown when hovering a label."""
    if (folder := store.folder(job_id)) is None or not (path := folder / store.LABEL_TABLE).is_file():
        raise HTTPException(status.HTTP_404_NOT_FOUND, f"No labels for job {job_id}.")
    return json.loads(path.read_text(encoding="utf-8"))


VIEWER_HTML = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>HoloRepository Viewer</title>
<style>
  :root {
    --bg: #0e1116; --panel: #161b22; --line: #2a313c; --text: #e6e9ee; --muted: #8b95a3;
    --accent: #4f8cff; --ok: #3fb68b; --err: #f0616d; --warn: #e3a948;
  }
  * { box-sizing: border-box; }
  html, body { margin: 0; height: 100%; background: var(--bg); color: var(--text);
    font: 14px/1.4 system-ui, -apple-system, "Segoe UI", sans-serif; }
  body { display: grid; grid-template-columns: 300px 1fr; }
  aside { background: var(--panel); border-right: 1px solid var(--line); padding: 16px; overflow-y: auto;
    display: flex; flex-direction: column; gap: 20px; }
  h1 { font-size: 16px; margin: 0; }
  h2 { font-size: 11px; text-transform: uppercase; letter-spacing: .06em; color: var(--muted); margin: 0 0 8px; }
  label { display: flex; align-items: center; gap: 8px; margin: 6px 0; }
  input[type=file] { width: 100%; color: var(--muted); }
  input[type=range] { flex: 1; }
  button { background: var(--accent); color: #fff; border: 0; border-radius: 6px; padding: 8px 12px;
    font: inherit; cursor: pointer; }
  button:disabled { opacity: .5; cursor: default; }
  .seg { display: flex; border: 1px solid var(--line); border-radius: 6px; overflow: hidden; }
  .seg button { flex: 1; background: transparent; color: var(--muted); border-radius: 0; }
  .seg button.on { background: var(--line); color: var(--text); }
  #status { min-height: 20px; color: var(--muted); }
  #status.done { color: var(--ok); } #status.error { color: var(--err); } #status.busy { color: var(--warn); }
  #records { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; gap: 4px; }
  #records button { width: 100%; text-align: left; background: transparent; color: var(--text);
    border: 1px solid var(--line); font-family: ui-monospace, monospace; font-size: 12px; }
  #records button.on { border-color: var(--accent); }
  .empty { color: var(--muted); }
  main { position: relative; min-width: 0; }
  canvas { width: 100%; height: 100%; display: block; }
  #hover { position: absolute; left: 12px; bottom: 10px; color: var(--muted); font-size: 12px; pointer-events: none; }
  @media (max-width: 700px) {
    body { grid-template-columns: 1fr; grid-template-rows: auto 60vh; }
    aside { border-right: 0; border-bottom: 1px solid var(--line); }
  }
</style>
</head>
<body>
<aside>
  <h1>HoloRepository Viewer</h1>

  <section>
    <h2>New job</h2>
    <form id="upload">
      <input id="file" type="file" accept=".nii,.nii.gz,.zip" required>
      <label><input type="checkbox" name="addons" value="kidney"> Kidney cysts add-on</label>
      <label><input type="checkbox" name="addons" value="liver"> Liver vessels add-on</label>
      <button id="run" type="submit">Segment</button>
    </form>
    <p id="status"></p>
  </section>

  <section>
    <h2>View</h2>
    <div class="seg" id="mode">
      <button data-mode="3d" class="on">3D mesh</button>
      <button data-mode="slices">Slices</button>
    </div>
    <label>Labels <input id="labelOpacity" type="range" min="0" max="1" step="0.05" value="0.5"></label>
    <label>Mesh <input id="meshOpacity" type="range" min="0" max="1" step="0.05" value="1"></label>
  </section>

  <section>
    <h2>Results</h2>
    <ul id="records"><li class="empty">Loading…</li></ul>
  </section>
</aside>

<main>
  <canvas id="gl"></canvas>
  <div id="hover"></div>
</main>

<script type="module">
import { Niivue, NVMesh, SLICE_TYPE, SHOW_RENDER } from "https://cdn.jsdelivr.net/npm/@niivue/niivue@0.69.0/dist/index.js";

const $ = (id) => document.getElementById(id);
const nv = new Niivue({ backColor: [0.055, 0.067, 0.086, 1], show3Dcrosshair: false, isColorbar: false,
                        multiplanarShowRender: SHOW_RENDER.NEVER });
await nv.attachTo("gl");
window.nv = nv; // for poking at the scene from the browser console
let names = {}; // label id → {name, parent}, from the job's labels.json
nv.onLocationChange = (data) => {
  const id = Math.round(data.values?.[1]?.value ?? 0);
  $("hover").textContent = `${data.string}${id ? ` · ${names[id]?.name ?? `label ${id}`}` : ""}`;
};

let mode = "3d";
let current = null;

// NiiVue 0.69 ray-casts every loaded volume in the 3D view even at opacity 0: ~90 ms a frame for a 768×768×90 CT,
// against ~4 ms for a 3.9 M-triangle mesh alone. 3D mode hides the volumes, so skip that pass.
nv.drawImage3D = () => {};

// Softer than NiiVue's default Phong (one hard light, a broad plastic highlight): a wrapped key light from above and
// in front, a weak cool fill from below, sky/ground ambient so nothing goes black, a small moist sheen, and slightly
// darker silhouettes so overlapping organs read apart. View space: the camera looks along z, front faces have n.z < 0.
const SOFT_SHADER = nv.setCustomMeshShader(`#version 300 es
precision highp int;
precision highp float;
uniform float opacity;
in vec4 vClr;
in vec3 vN;
out vec4 color;
void main() {
  vec3 n = normalize(vN);
  vec3 key = normalize(vec3(0.3, 10.0, -6.0));
  vec3 fill = normalize(vec3(-0.5, -0.6, -1.0));
  float k = max((dot(n, key) + 0.4) / 1.4, 0.0);
  float f = max((dot(n, fill) + 0.5) / 1.5, 0.0);
  vec3 ambient = mix(vec3(0.55, 0.52, 0.52), vec3(0.85, 0.85, 0.88), dot(n, vec3(0.0, 1.0, 0.0)) * 0.5 + 0.5);
  vec3 lit = vClr.rgb * (0.35 * ambient + 0.5 * k + 0.18 * f * vec3(0.9, 0.95, 1.05));
  float sheen = 0.08 * pow(max(dot(reflect(key, n), vec3(0.0, 0.0, 1.0)), 0.0), 24.0);
  float rim = 1.0 - abs(n.z);
  color = vec4(lit * (1.0 - 0.25 * rim * rim) + sheen, opacity);
}`, "Soft");

function setStatus(text, kind = "") {
  $("status").textContent = text;
  $("status").className = kind;
}

// 3D: only the mesh (a CT volume rendering would hide it). Slices: CT with the label overlay.
function applyMode() {
  document.querySelectorAll("#mode button").forEach((b) => b.classList.toggle("on", b.dataset.mode === mode));
  if (!nv.volumes.length) return;
  const slices = mode === "slices";
  nv.setOpacity(0, slices ? 1 : 0);
  if (nv.volumes[1]) nv.setOpacity(1, slices ? Number($("labelOpacity").value) : 0);
  // NiiVue draws meshes on 2D slices too, where they would cover the CT
  if (nv.meshes[0]) nv.setMeshProperty(nv.meshes[0].id, "opacity", slices ? 0 : Number($("meshOpacity").value));
  nv.setSliceType(slices ? SLICE_TYPE.MULTIPLANAR : SLICE_TYPE.RENDER);
}

// Loads run one at a time (NiiVue can't cancel one halfway); a load that's no longer wanted when its turn comes, or
// partway through, stops, so its late files don't land on top of the result now selected.
let loading = Promise.resolve();
function show(record) {
  current = record.id;
  renderRecords(lastRecords);
  // a failed load was already reported by its caller; the next one still runs
  loading = loading.catch(() => {}).then(() => (current === record.id ? load(record) : undefined));
  return loading;
}

async function load(record) {
  const stale = () => current !== record.id;
  setStatus("Loading result…", "busy");
  const has = (kind) => record.files.some((f) => f.id === `${record.id}-${kind}`);
  for (const m of [...nv.meshes]) nv.removeMesh(m);
  const volumes = [{ url: `/files/${record.id}-ct`, name: "ct.nii", colormap: "gray", cal_min: -160, cal_max: 240 }];
  if (has("labels")) volumes.push({ url: `/files/${record.id}-labels`, name: "labels.nii", colormap: "random" });
  await nv.loadVolumes(volumes);
  if (stale()) return;
  names = {};
  if (nv.volumes[1]) {
    // NiiVue's "random" map gives neighbouring ids distinct colours; an overlay is transparent below cal_min, so
    // the background (0) stays clear. (A colormapLabel LUT tinted the whole background in NiiVue 0.69.)
    Object.assign(nv.volumes[1], { cal_min: 0.5, cal_max: 255 });
    nv.updateGLVolume();
    const found = await fetch(`/viewer/labels/${record.id}`).then((r) => (r.ok ? r.json() : {}));
    if (stale()) return;
    names = found;
  }
  if (has("mesh-coloured")) {
    for (const m of [...nv.meshes]) nv.removeMesh(m);
    const mesh = await NVMesh.loadFromUrl({ url: `/files/${record.id}-mesh-coloured`, name: "mesh.mz3", gl: nv.gl });
    if (stale()) return;
    for (const m of [...nv.meshes]) nv.removeMesh(m);
    nv.addMesh(mesh);
    nv.setMeshShader(mesh.id, SOFT_SHADER);
  } else if (mode === "3d") {
    mode = "slices";
  }
  applyMode();
  setStatus(has("mesh-coloured") ? "" : "No mesh for this result: showing slices.");
}

let lastRecords = [];
function renderRecords(records) {
  const list = $("records");
  list.replaceChildren();
  if (!records.length) {
    list.innerHTML = '<li class="empty">No finished jobs yet.</li>';
    return;
  }
  for (const record of records) {
    const li = document.createElement("li");
    const button = document.createElement("button");
    button.textContent = record.id.slice(0, 12);
    button.title = record.id;
    button.classList.toggle("on", record.id === current);
    button.onclick = () => show(record).catch((e) => setStatus(String(e), "error"));
    li.append(button);
    list.append(li);
  }
}

async function loadRecords() {
  lastRecords = await fetch("/records").then((r) => r.json());
  renderRecords(lastRecords);
  return lastRecords;
}

async function poll(jobId) {
  const started = Date.now();
  for (;;) {
    const r = await fetch(`/job-status?job_id=${jobId}`);
    const s = await r.json();
    const secs = Math.round((Date.now() - started) / 1000);
    if (s.status === "done") return;
    if (s.status === "error") throw new Error(s.msg || "The job failed.");
    setStatus(`${s.status === "in_queue" ? "Waiting in queue" : "Segmenting"}… ${secs} s`, "busy");
    await new Promise((resolve) => setTimeout(resolve, 2000));
  }
}

$("upload").onsubmit = async (event) => {
  event.preventDefault();
  const file = $("file").files[0];
  const form = new FormData();
  form.append("file", file);
  form.append("file_type", file.name.toLowerCase().endsWith(".zip") ? "dicom" : "nifti");
  for (const box of document.querySelectorAll("input[name=addons]:checked")) form.append("addons", box.value);
  $("run").disabled = true;
  try {
    setStatus("Uploading…", "busy");
    const r = await fetch("/new-job", { method: "POST", body: form });
    const body = await r.json();
    if (!r.ok) throw new Error(typeof body.detail === "string" ? body.detail : JSON.stringify(body.detail));
    await poll(body.id);
    const records = await loadRecords();
    const record = records.find((rec) => rec.id === body.id);
    if (record) await show(record);
    setStatus("Done.", "done");
  } catch (error) {
    setStatus(error.message, "error");
  } finally {
    $("run").disabled = false;
  }
};

$("mode").onclick = (event) => {
  if (!event.target.dataset.mode) return;
  mode = event.target.dataset.mode;
  applyMode();
};
$("labelOpacity").oninput = () => { if (mode === "slices" && nv.volumes[1]) nv.setOpacity(1, Number($("labelOpacity").value)); };
$("meshOpacity").oninput = () => { if (mode === "3d" && nv.meshes[0]) nv.setMeshProperty(nv.meshes[0].id, "opacity", Number($("meshOpacity").value)); };

const records = await loadRecords();
if (records.length) show(records[0]).catch((e) => setStatus(String(e), "error"));
</script>
</body>
</html>
"""
