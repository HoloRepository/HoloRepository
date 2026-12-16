"""Standalone viewer for local iteration."""

import json
import zlib
from pathlib import Path

from fastapi import APIRouter, HTTPException, status
from fastapi.responses import FileResponse, HTMLResponse
from nibabel.filebasedimages import ImageFileError

from holo.jobs import store
from holo.processing.legacy_mesh_parts import recover_mesh_parts
from holo.processing.texturing import LABELS, TISSUES, Tissue

router = APIRouter(include_in_schema=False)
TEXTURES = Path(__file__).parent / "viewer_textures"


@router.get("/")
async def viewer() -> HTMLResponse:
    return HTMLResponse(VIEWER_HTML)


@router.get("/viewer/textures/{name}.jpg")
async def viewer_texture(name: str) -> FileResponse:
    """One tissue texture for the viewer's mesh shader (tools/make_textures.py)."""
    if name.removesuffix("_normal").removesuffix("_surface") not in Tissue.__members__:
        raise HTTPException(status.HTTP_404_NOT_FOUND, f"No texture {name}.")
    return FileResponse(TEXTURES / f"{name}.jpg", media_type="image/jpeg")


@router.get("/viewer/labels/{job_id}")
async def viewer_labels(job_id: str) -> dict[str, dict[str, str | int | float | None]]:
    """The job's labels.json: names and volumes for the label ids, shown in the organ list and when hovering."""
    if (folder := store.folder(job_id)) is None or not (path := folder / store.LABEL_TABLE).is_file():
        raise HTTPException(status.HTTP_404_NOT_FOUND, f"No labels for job {job_id}.")
    return json.loads(path.read_text(encoding="utf-8"))


@router.get("/viewer/mesh-parts/{job_id}")
def viewer_mesh_parts(job_id: str) -> list[dict[str, int]]:
    """Per-label vertex and face ranges, recovered from older meshes when possible."""
    if (folder := store.folder(job_id)) is not None:
        path = folder / store.MESH_PARTS
        if path.is_file():
            return json.loads(path.read_text(encoding="utf-8"))
        mesh = store.file_path(f"{job_id}-mesh-coloured")
        labels = store.file_path(f"{job_id}-labels")
        table = folder / store.LABEL_TABLE
        if mesh and labels and table.is_file():
            try:
                expected = sorted(map(int, json.loads(table.read_text(encoding="utf-8"))))
                if parts := recover_mesh_parts(mesh, labels, expected):
                    return parts
            except OSError, EOFError, ValueError, ImageFileError, zlib.error:
                pass
    raise HTTPException(status.HTTP_404_NOT_FOUND, f"No mesh parts for job {job_id}.")


VIEWER_HTML = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>HoloRepository Viewer</title>
<style>
  :root {
    color-scheme: light dark;
    --bg: light-dark(#ececee, #0b0b0d);
    --panel: light-dark(#ffffffe6, #1c1c20e6);
    --line: light-dark(#00000014, #ffffff1a);
    --text: light-dark(#18181b, #f4f4f5);
    --muted: light-dark(#65656e, #a1a1aa);
    --accent: light-dark(#2563eb, #60a5fa);
    --err: light-dark(#bc2334, #ff929e);
    --shadow: 0 1px 2px #0001, 0 8px 28px light-dark(#0002, #0008);
  }
  * { box-sizing: border-box; }
  [hidden], #status:empty { display: none !important; }
  body { margin: 0; background: var(--bg); color: var(--text);
    font: 14px/1.4 "Instrument Sans", system-ui, sans-serif; }
  .float { background: var(--panel); box-shadow: var(--shadow); border-radius: 20px;
    backdrop-filter: blur(20px) saturate(1.4); }
  button, input { font: inherit; color: inherit; accent-color: var(--text); }
  button { border: 0; background: transparent; padding: 0 14px; height: 32px;
    border-radius: 16px; cursor: pointer; font-weight: 500; }
  button:disabled { opacity: .5; cursor: default; }
  button.float { height: 40px; }
  #topbar { position: fixed; top: 12px; left: 12px; display: flex; gap: 8px; align-items: center; }
  #toolbar, .seg, label { display: flex; align-items: center; gap: 8px; }
  #toolbar { height: 40px; padding: 0 14px; color: var(--muted); }
  #toolbar input { width: 110px; margin: 0; }
  .seg { gap: 2px; }
  button:hover, button.on { background-color: var(--line); color: var(--text); }
  #scans, #organ-sidebar { position: fixed; inset: 12px 12px 12px auto; width: min(340px, 100% - 24px);
    overflow: auto; border-radius: 24px; }
  #scans { inset: 60px auto auto 12px; margin: 0; max-height: calc(100% - 72px);
    border: 0; padding: 18px; color: inherit; }
  h2 { font-size: 14px; margin: 0 0 10px; }
  #scans section + section { margin-top: 20px; }
  #upload { display: grid; gap: 10px; }
  .addon-group summary { display: flex; align-items: center; gap: 8px; cursor: pointer; list-style: none; }
  .addon-group summary::-webkit-details-marker { display: none; }
  .addon-group summary::after { content: "▸"; margin-left: auto; color: var(--muted); }
  .addon-group[open] summary::after { content: "▾"; }
  .addon-count { color: var(--muted); font-size: 12px; }
  .addon-list { display: grid; gap: 6px; margin: 8px 0 0 24px; }
  .hint { margin: 0; color: var(--muted); font-size: 12px; }
  input[type=file] { width: 100%; color: var(--muted); }
  #run { background: var(--text); color: var(--bg); }
  #status { position: fixed; bottom: 12px; left: 12px; margin: 0; padding: 8px 14px;
    max-width: calc(100% - 24px); overflow-wrap: anywhere; }
  #status.error { color: var(--err); }
  #records { list-style: none; margin: 0; padding: 0; display: flex; flex-direction: column; gap: 4px; }
  #records li { display: flex; gap: 4px; }
  #records button { background: transparent; color: var(--text); border: 1px solid var(--line); font-size: 12px; }
  #records button.open { flex: 1; min-width: 0; text-align: left; overflow: hidden; text-overflow: ellipsis;
    white-space: nowrap; }
  #records button.open.id { font-family: ui-monospace, monospace; }
  #records button.on { border-color: var(--accent); }
  #records button.icon { flex: none; width: 32px; padding: 0; color: var(--muted); }
  #records button.icon:hover { color: var(--text); }
  #records button.danger { color: var(--err); }
  #records input { flex: 1; min-width: 0; height: 32px; padding: 0 12px; border: 1px solid var(--line);
    border-radius: 16px; background: var(--bg); font-size: 12px; }
  #records .ask { flex: 1; align-self: center; font-size: 12px; color: var(--err); }
  #organ-sidebar > header { position: sticky; top: 0; z-index: 1; display: flex; flex-wrap: wrap; align-items: center;
    justify-content: space-between; gap: 12px; padding: 10px 12px; border-bottom: 1px solid var(--line);
    background: var(--panel); }
  #organ-title { margin: 0; color: var(--text); font-size: 14px; letter-spacing: normal; text-transform: none; }
  #organ-search { width: 100%; padding: 6px 8px; border: 1px solid var(--line); border-radius: 6px;
    background: var(--bg); color: var(--text); font: inherit; }
  #organ-panel { padding: 12px; }
  #organ-list { margin-top: 12px; }
  .organ-group { position: relative; }
  .organ-group + .organ-group { border-top: 1px solid var(--line); }
  .organ-group .organ-group { margin-left: 14px; }
  .organ-group.partial > .organ-group-toggle, .organ-group.partial > details > .organ-opacity { display: none; }
  .organ-group summary { padding: 9px 32px 9px 4px; font-size: 12px; font-weight: 600; cursor: pointer; }
  .organ-group-toggle { position: absolute; top: 0; right: 0; display: grid; place-items: center end;
    width: 30px; height: 35px; padding-right: 4px; margin: 0; cursor: pointer; }
  .organ-row { padding: 6px 4px; border-radius: 4px; }
  .organ-name { display: grid; grid-template-columns: 20px minmax(0, 1fr) auto; gap: 9px; margin: 0; cursor: pointer; }
  .organ-ml { margin-left: 6px; color: var(--muted); font-size: 12px; white-space: nowrap; }
  .organ-opacity { margin: 2px 0 0; padding-left: 29px; color: var(--muted); font-size: 11px; }
  .organ-opacity input { min-width: 0; height: 14px; }
  .organ-opacity output { width: 36px; text-align: right; }
  .organ-group details > .organ-opacity { padding: 0 4px 6px; }
  .organ-row:hover, .organ-row:focus-within, .organ-row.selected { background: var(--line); }
  .organ-row.selected { box-shadow: inset 3px 0 0 var(--accent); }
  .organ-row input, .organ-group-toggle input { margin: 0; accent-color: var(--accent); }
  .organ-swatch { width: 20px; height: 20px; border: 1px solid #ffffff30; border-radius: 4px;
    background-position: center; background-size: cover; }
  .empty { color: var(--muted); }
  main { position: fixed; inset: 0; }
  canvas { width: 100%; height: 100%; display: block; touch-action: none; }
  #hover { position: absolute; left: 12px; bottom: 10px; color: var(--muted); font-size: 12px; pointer-events: none; }
  #open-organs { position: fixed; right: 12px; top: 12px; }
  #meshHover { position: fixed; bottom: 16px; left: 50%; transform: translateX(-50%);
    padding: 6px 12px; pointer-events: none; white-space: nowrap; }
  @media (min-width: 721px) { body.panel-open main { right: 352px; } }
  @media (max-width: 960px) {
    #organ-sidebar { top: 108px; }
  }
  @media (max-width: 720px) {
    #topbar { flex-wrap: wrap; right: 12px; }
    #toolbar { flex-basis: 100%; }
    #toolbar label, #toolbar input { flex: 1; }
    button { padding: 0 10px; }
    #organ-sidebar { width: auto; inset: 52% 12px 12px; }
    body.panel-open main { bottom: 48%; }
  }
</style>
</head>
<body>
<main>
  <canvas id="gl"></canvas>
  <div id="hover"></div>
  <div class="float" id="meshHover" hidden></div>
</main>
<aside class="float" id="scans" popover aria-label="Scans">
  <section>
    <h2>New job</h2>
    <form id="upload">
      <!-- .gz too: macOS file pickers match only the last extension, so .nii.gz alone greys out .nii.gz files -->
      <input id="file" type="file" accept=".nii,.nii.gz,.gz,.zip" required>
      <label><input type="checkbox" name="addons" value="kidney"> Kidney cysts add-on</label>
      <!-- Dropdowns: the box ticks every add-on in the list; the rest of the line opens the list to pick some. -->
      <details class="addon-group" id="circulatory-addons">
        <summary>
          <label><input class="addon-all" type="checkbox" aria-label="All circulatory system add-ons"></label>
          <span>Circulatory system add-ons</span> <span class="addon-count">(none)</span>
        </summary>
        <div class="addon-list" id="circulatory-list">
        <label><input type="checkbox" name="addons" value="heart_chambers"> Cardiac anatomy: chambers, myocardium, pulmonary artery *</label>
        <label><input type="checkbox" name="addons" value="coronary_arteries"> Coronary arteries *</label>
        <label><input type="checkbox" name="addons" value="lung_vessels"> Lung arteries and veins</label>
        <label><input type="checkbox" name="addons" value="neck_vessels"> Neck arteries and veins</label>
        <label><input type="checkbox" name="addons" value="abdominal_arteries"> Abdominal arteries *</label>
        <label><input type="checkbox" name="addons" value="liver"> Liver vessels</label>
        <label><input type="checkbox" name="addons" value="venous_sinuses"> Brain venous sinuses *</label>
        <p class="hint">* Needs a TotalSegmentator licence on the server.</p>
        </div>
      </details>
      <details class="addon-group" id="structure-addons">
        <summary>
          <label><input class="addon-all" type="checkbox" aria-label="All other structure add-ons"></label>
          <span>Other structure add-ons</span> <span class="addon-count">(none)</span>
        </summary>
        <div class="addon-list" id="structure-list">
        <label><input type="checkbox" name="addons" value="brain_regions"> Brain regions *</label>
        <label><input type="checkbox" name="addons" value="larynx"> Larynx, hyoid and cartilages</label>
        <label><input type="checkbox" name="addons" value="airway_wall"> Airway wall</label>
        <label><input type="checkbox" name="addons" value="head_glands"> Eyes, optic nerves, glands and cavities</label>
        <p class="hint">* Needs a TotalSegmentator licence on the server.</p>
        </div>
      </details>
      <button id="run" type="submit">Segment</button>
    </form>

  </section>

  <section>
    <h2>Results</h2>
    <ul id="records"><li class="empty">Loading…</li></ul>
  </section>
</aside>

<p class="float" id="status" role="status"></p>
<div id="topbar">
  <button class="float" popovertarget="scans">Scans</button>
  <div class="float seg" id="mode">
    <button data-mode="3d" class="on">3D mesh</button>
    <button data-mode="slices">Slices</button>
  </div>
  <div class="float" id="toolbar">
    <label hidden>Labels <input id="labelOpacity" type="range" min="0" max="1" step="0.05" value="0.5"></label>
    <label title="Model opacity">
      <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true">
        <path d="M12 22a7 7 0 0 0 7-7c0-2-1-3.9-3-5.5s-3.5-4-4-6.5c-.5 2.5-2 4.9-4 6.5-2 1.6-3 3.5-3 5.5a7 7 0 0 0 7 7z"/>
      </svg>
      <input id="meshOpacity" type="range" min="0" max="1" step="0.05" value="1" aria-label="Model opacity">
    </label>
  </div>
</div>
<button class="float" id="open-organs" aria-controls="organ-sidebar" aria-expanded="false">Organs</button>
<section class="float" id="organ-sidebar" aria-labelledby="organ-title" hidden>
  <header>
    <h2 id="organ-title">Organs</h2>
    <button id="close-organs" type="button" aria-label="Close organs sidebar">Close</button>
    <input id="organ-search" type="search" placeholder="Search organs" aria-label="Search organs" hidden>
  </header>
  <div id="organ-panel">
    <div id="organ-controls" hidden>
      <div class="seg">
        <button id="show-organs">Show all</button>
        <button id="hide-organs">Hide all</button>
      </div>
      <div id="organ-list"></div>
      <p id="organ-no-match" class="empty" hidden>No organs match.</p>
    </div>
    <div id="organ-note" class="empty">Select a result to see its organs.</div>
  </div>
</section>

<script type="module">
import { Niivue, NVMesh, SLICE_TYPE, SHOW_RENDER } from "https://cdn.jsdelivr.net/npm/@niivue/niivue@0.69.0/dist/index.js";

const $ = (id) => document.getElementById(id);
function setOrganSidebar(open, focus = true) {
  document.body.classList.toggle("panel-open", open);
  $("organ-sidebar").hidden = !open;
  const button = $("open-organs");
  button.hidden = open;
  button.setAttribute("aria-expanded", String(open));
  if (focus) (open ? $("close-organs") : button).focus();
}
$("open-organs").onclick = () => setOrganSidebar(true);
$("close-organs").onclick = () => setOrganSidebar(false);

const dark = matchMedia("(prefers-color-scheme: dark)");
const background = () => dark.matches ? [0.043, 0.043, 0.051, 1] : [0.925, 0.925, 0.933, 1];
const nv = new Niivue({ backColor: background(), loadingText: "", show3Dcrosshair: false, isColorbar: false,
                        multiplanarShowRender: SHOW_RENDER.NEVER });
await nv.attachTo("gl");
dark.onchange = () => { nv.opts.backColor = background(); nv.drawScene(); };
window.nv = nv; // for poking at the scene from the browser console
let names = {}; // label id → {name, parent, ml}, from the job's labels.json
let parts = [];
const hiddenLabels = new Set();
const organAlpha = new Map(); // label id → 0..1; missing means opaque
const alphaOf = (label) => organAlpha.get(label) ?? 1;
const organName = (id) => (names[id]?.name ?? `Label ${id}`)
  .replace(/(^|[ -])[a-z]/g, (letter) => letter.toUpperCase());
// "1,739 mL", "4.5 mL", "< 0.1 mL"; "" when the job's labels.json has no volume
function organVolume(id) {
  const ml = names[id]?.ml;
  if (typeof ml !== "number") return "";
  if (ml < 0.1) return "< 0.1 mL";
  return `${ml.toLocaleString("en-GB", { maximumFractionDigits: ml < 10 ? 1 : 0 })} mL`;
}
const organLabel = (id) => [organName(id), organVolume(id)].filter(Boolean).join(" · ");
nv.onLocationChange = (data) => {
  const id = Math.round(data.values?.[1]?.value ?? 0);
  $("hover").textContent = `${data.string}${id ? ` · ${organLabel(id)}` : ""}`;
};

let preferredMode = "3d";
let mode = preferredMode;
let current = null;
const hasFile = (record, kind) => record.files.some((f) => f.id === `${record.id}-${kind}`);

// NiiVue 0.69 ray-casts every loaded volume in the 3D view even at opacity 0: ~90 ms a frame for a 768×768×90 CT,
// against ~4 ms for a 3.9 M-triangle mesh alone. 3D mode hides the volumes, so skip that pass.
nv.drawImage3D = () => {};

// Use NiiVue's mesh VAO (position at attribute 0) and camera matrix. Every face's vertices
// belong to the same organ, so a flat vertex ID identifies the part even if indices are filtered.
function createMeshPicker(gl) {
  const program = gl.createProgram();
  const sources = [
    [gl.VERTEX_SHADER, `#version 300 es
      layout(location = 0) in vec3 position;
      uniform mat4 mvp;
      flat out highp uint vertex;
      out highp vec3 mm;
      void main() {
        vertex = uint(gl_VertexID) + 1u;
        mm = position;
        gl_Position = mvp * vec4(position, 1.0);
      }`],
    [gl.FRAGMENT_SHADER, `#version 300 es
      flat in highp uint vertex;
      in highp vec3 mm;
      out highp uvec4 hit;
      void main() { hit = uvec4(vertex, floatBitsToUint(mm)); }`],
  ];
  for (const [type, source] of sources) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
    gl.deleteShader(shader);
  }
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    console.warn("Mesh picking shader could not link:", gl.getProgramInfoLog(program));
    gl.deleteProgram(program);
    return null;
  }

  const framebuffer = gl.createFramebuffer();
  const previousDraw = gl.getParameter(gl.DRAW_FRAMEBUFFER_BINDING);
  const previousBuffer = gl.getParameter(gl.RENDERBUFFER_BINDING);
  gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, framebuffer);
  const buffers = [
    [gl.COLOR_ATTACHMENT0, gl.RGBA32UI],
    [gl.DEPTH_ATTACHMENT, gl.DEPTH_COMPONENT24],
  ].map(([attachment, format]) => {
    const buffer = gl.createRenderbuffer();
    gl.bindRenderbuffer(gl.RENDERBUFFER, buffer);
    gl.renderbufferStorage(gl.RENDERBUFFER, format, 3, 3);
    gl.framebufferRenderbuffer(gl.DRAW_FRAMEBUFFER, attachment, gl.RENDERBUFFER, buffer);
    return buffer;
  });
  const complete = gl.checkFramebufferStatus(gl.DRAW_FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE;
  gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, previousDraw);
  gl.bindRenderbuffer(gl.RENDERBUFFER, previousBuffer);
  if (!complete) {
    buffers.forEach((buffer) => gl.deleteRenderbuffer(buffer));
    gl.deleteFramebuffer(framebuffer);
    gl.deleteProgram(program);
    return null;
  }
  return { program, framebuffer, mvp: gl.getUniformLocation(program, "mvp") };
}

const meshPicker = createMeshPicker(nv.gl);
const pickPixels = new Uint32Array(3 * 3 * 4);
const pickMM = new Float32Array(pickPixels.buffer);
const emptyPick = new Uint32Array(4);
const pickOrder = [4, 1, 3, 5, 7, 0, 2, 6, 8]; // centre, then nearest pixels for antialiased edges

function pickOrgan(mesh, x, y) {
  const gl = nv.gl;
  const { width, height } = gl.canvas;
  const [mvp] = nv.calculateMvpMatrix(null, [0, 0, width, height], nv.scene.renderAzimuth, nv.scene.renderElevation);
  const draw = gl.getParameter(gl.DRAW_FRAMEBUFFER_BINDING);
  const read = gl.getParameter(gl.READ_FRAMEBUFFER_BINDING);
  const viewport = gl.getParameter(gl.VIEWPORT);
  const program = gl.getParameter(gl.CURRENT_PROGRAM);
  const vao = gl.getParameter(gl.VERTEX_ARRAY_BINDING);
  const depthFunc = gl.getParameter(gl.DEPTH_FUNC);
  const depthMask = gl.getParameter(gl.DEPTH_WRITEMASK);
  const capabilities = [gl.BLEND, gl.SCISSOR_TEST, gl.DEPTH_TEST, gl.CULL_FACE];
  const enabled = capabilities.map((capability) => gl.isEnabled(capability));

  // Shift the viewport so the cursor lands at the centre of the picking framebuffer.
  // The depth test resolves overlapping organs without drawing to the visible canvas.
  gl.bindFramebuffer(gl.FRAMEBUFFER, meshPicker.framebuffer);
  gl.viewport(1 - x, 1 - y, width, height);
  gl.disable(gl.BLEND);
  gl.disable(gl.SCISSOR_TEST);
  gl.enable(gl.DEPTH_TEST);
  gl.enable(gl.CULL_FACE);
  gl.depthMask(true);
  gl.depthFunc(gl.LEQUAL);
  gl.clearBufferuiv(gl.COLOR, 0, emptyPick);
  gl.clearBufferfv(gl.DEPTH, 0, [1]);
  gl.useProgram(meshPicker.program);
  gl.uniformMatrix4fv(meshPicker.mvp, false, mvp);
  gl.bindVertexArray(mesh.vao);
  if (parts.length) {
    // Faint organs first, then the others over a fresh depth buffer: hovering looks through a faint organ to a more
    // solid one behind it, and still names the faint one where there is nothing else.
    const visible = visibleParts();
    visible.filter(({ label }) => alphaOf(label) < 0.5).forEach(drawPart);
    gl.clearBufferfv(gl.DEPTH, 0, [1]);
    visible.filter(({ label }) => alphaOf(label) >= 0.5).forEach(drawPart);
  } else {
    gl.drawElements(gl.TRIANGLES, mesh.indexCount, gl.UNSIGNED_INT, 0);
  }
  gl.readPixels(0, 0, 3, 3, gl.RGBA_INTEGER, gl.UNSIGNED_INT, pickPixels);

  gl.bindVertexArray(vao);
  gl.useProgram(program);
  gl.depthFunc(depthFunc);
  gl.depthMask(depthMask);
  capabilities.forEach((capability, i) => (enabled[i] ? gl.enable(capability) : gl.disable(capability)));
  gl.viewport(...viewport);
  gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, draw);
  gl.bindFramebuffer(gl.READ_FRAMEBUFFER, read);

  for (const pixel of pickOrder) {
    const offset = pixel * 4;
    if (!pickPixels[offset]) continue;
    const label = labelAtPick(offset);
    if (label) return label;
  }
  return 0;
}

function labelAtPick(offset) {
  if (parts.length) {
    const vertex = pickPixels[offset] - 1;
    return parts.find(({ first_vertex, vertex_count }) =>
      vertex >= first_vertex && vertex < first_vertex + vertex_count)?.label ?? 0;
  }
  const labels = nv.volumes[1];
  if (!labels) return 0;
  const voxel = labels.mm2vox(pickMM.subarray(offset + 1, offset + 4));
  if (!voxel.every((v, axis) => v >= 0 && v < labels.dimsRAS[axis + 1])) return 0;
  return Math.round(labels.getValue(...voxel));
}

const meshHover = $("meshHover");
let hoverFrame = 0;
let pointer;
function clearMeshHover() {
  cancelAnimationFrame(hoverFrame);
  hoverFrame = 0;
  meshHover.hidden = true;
}

// The organ shown under the pointer in the 3D view, or 0.
function organAt({ clientX, clientY }) {
  const mesh = nv.meshes[0];
  if (!meshPicker || !mesh?.visible || mesh.opacity <= 0 || mesh.indexCount < 3) return 0;
  const { left, top, width, height } = $("gl").getBoundingClientRect();
  const x = Math.floor((clientX - left) * nv.gl.canvas.width / width);
  const y = nv.gl.canvas.height - 1 - Math.floor((clientY - top) * nv.gl.canvas.height / height);
  const inside = x >= 0 && y >= 0 && x < nv.gl.canvas.width && y < nv.gl.canvas.height;
  const label = inside ? pickOrgan(mesh, x, y) : 0;
  return hiddenLabels.has(label) || alphaOf(label) <= 0 ? 0 : label;
}

// Highlights the organ's row in the sidebar and scrolls to it; label 0 clears the highlight.
function selectOrgan(label) {
  const list = $("organ-list");
  list.querySelector(".organ-row.selected")?.classList.remove("selected");
  const row = list.querySelector(`.organ-row input[value="${label}"]`)?.closest(".organ-row");
  if (!row) return;
  row.classList.add("selected");
  if (row.hidden) {
    $("organ-search").value = ""; // the clicked organ wins over the search
    filterOrgans();
  }
  for (let group = row.closest("details"); group; group = group.parentElement.closest("details")) group.open = true;
  row.scrollIntoView({ block: "center" });
}

// A press and release in the same place is a click; anything further is rotating the view.
let press = null;
$("gl").addEventListener("pointerdown", (event) => { press = event.button === 0 ? event : null; });
for (const type of ["pointerleave", "pointercancel"]) $("gl").addEventListener(type, () => { press = null; });
$("gl").addEventListener("pointerup", (event) => {
  const clicked = press && event.button === 0
    && Math.hypot(event.clientX - press.clientX, event.clientY - press.clientY) < 5;
  press = null;
  if (clicked && mode === "3d" && !$("organ-sidebar").hidden) selectOrgan(organAt(event));
});

$("gl").addEventListener("pointerleave", clearMeshHover);
$("gl").addEventListener("pointerdown", clearMeshHover);
$("gl").addEventListener("pointermove", (event) => {
  if (mode !== "3d" || event.pointerType === "touch" || event.buttons) return;
  pointer = event;
  if (hoverFrame) return;
  hoverFrame = requestAnimationFrame(() => {
    hoverFrame = 0;
    const label = organAt(pointer);
    meshHover.hidden = !label;
    if (label) meshHover.textContent = organLabel(label);
  });
});

// Mesh shading, softer than NiiVue's default Phong (one hard light, a broad plastic highlight). View space: the camera
// looks along z, front faces have n.z < 0. Lighting uses a key light from above and in front, a weak cool fill from
// below and sky/ground ambient.
// Each vertex encodes ambient light in red (occlusion by surrounding tissue and creases)
//   and the tissue's index in green. Its colour, normal and surface maps are drawn per pixel, projected along the three
//   mesh axes in mm (no UVs needed; on the side faces the texture's horizontal runs head to foot, along most muscles'
//   fibres), with a second, larger and rotated sample of the colour varying it so the repeats don't show. Lit in linear
//   light like wet living tissue: light wraps past the terminator and comes back red where it scattered under the
//   surface (translucency), a sharp wet highlight with Fresnel plus a broad sheen (wetness from the surface map), and
//   the texture's own pits and grooves darker (cavity).
const SOFT_SHADER = nv.setCustomMeshShader(`#version 300 es
precision highp int;
precision highp float;
precision highp sampler2DArray;
uniform float opacity;
uniform mat4 normMtx;
uniform sampler2DArray tissueColour;   // sRGB, decoded to linear when sampled
uniform sampler2DArray tissueNormal;
uniform sampler2DArray tissueSurface;  // R wetness, G cavity, B height
uniform float texturesReady;

in vec4 vClr;
in vec3 vN;
in vec4 vP;
out vec4 color;
__TISSUE_GLSL__
const vec3 KEY = normalize(vec3(0.3, 10.0, -6.0));
const vec3 FILL = normalize(vec3(-0.5, -0.6, -1.0));
const vec3 VIEW = vec3(0.0, 0.0, -1.0);  // towards the camera
const mat2 MACRO_TURN = mat2(0.8, -0.6, 0.6, 0.8);
const float MACRO_SCALE = 0.23;  // the second colour sample's repeat, relative to the tissue's tile

vec3 triplanar(sampler2DArray maps, vec2 ux, vec2 uy, vec2 uz, float layer, vec3 w) {
  return texture(maps, vec3(ux, layer)).rgb * w.x + texture(maps, vec3(uy, layer)).rgb * w.y
       + texture(maps, vec3(uz, layer)).rgb * w.z;
}

vec4 shadeTextured(vec3 n) {
  int t = clamp(int(vClr.g * 255.0 + 0.5), 0, TISSUE_COUNT - 1);
  float ao = vClr.r;  // ambient light reaching the surface (enclosing tissue, creases)
  vec3 albedo = pow(TINT[t], vec3(2.2));
  float wetness = 0.7, cavity = 1.0;
  if (texturesReady > 0.5) {
    vec3 nObj = normalize(inverse(mat3(normMtx)) * n);  // back to mesh space, where the projections are fixed
    vec3 w = pow(abs(nObj), vec3(4.0));
    w /= w.x + w.y + w.z;
    vec3 p = vP.xyz / TILE_MM[t];
    float layer = float(t);
    vec2 ux = p.zy, uy = p.zx, uz = p.xy;
    albedo = triplanar(tissueColour, ux, uy, uz, layer, w);
    vec3 average = textureLod(tissueColour, vec3(0.5, 0.5, layer), 16.0).rgb;
    vec3 macro = triplanar(tissueColour, MACRO_TURN * ux * MACRO_SCALE, MACRO_TURN * uy * MACRO_SCALE,
                           MACRO_TURN * uz * MACRO_SCALE, layer, w);
    albedo *= mix(vec3(1.0), macro / max(average, vec3(0.002)), 0.35);
    vec3 surface = triplanar(tissueSurface, ux, uy, uz, layer, w);
    wetness = surface.r;
    cavity = surface.g;
    // whiteout blend of the three projected normal maps (Golus), then back to view space
    vec3 nx = texture(tissueNormal, vec3(ux, layer)).xyz * 2.0 - 1.0;
    vec3 ny = texture(tissueNormal, vec3(uy, layer)).xyz * 2.0 - 1.0;
    vec3 nz = texture(tissueNormal, vec3(uz, layer)).xyz * 2.0 - 1.0;
    nx.xy *= RELIEF[t]; ny.xy *= RELIEF[t]; nz.xy *= RELIEF[t];
    nx = vec3(nx.xy + nObj.zy, abs(nx.z) * nObj.x);
    ny = vec3(ny.xy + nObj.zx, abs(ny.z) * nObj.y);
    nz = vec3(nz.xy + nObj.xy, abs(nz.z) * nObj.z);
    n = normalize(mat3(normMtx) * normalize(nx.zyx * w.x + ny.yzx * w.y + nz.xyz * w.z));
  }
  float occlusion = ao * mix(1.0, cavity, 0.8);
  // light that scattered under the surface wraps further round, red most (blood absorbs green and blue first)
  vec3 wrap = TRANSLUCENCY[t] * vec3(0.6, 0.25, 0.18);
  float nl = dot(n, KEY);
  vec3 key = clamp((nl + wrap) / (1.0 + wrap), 0.0, 1.0);
  key *= mix(vec3(1.0), vec3(1.0, 0.55, 0.45), TRANSLUCENCY[t] * (1.0 - clamp(nl * 2.0, 0.0, 1.0)));  // red terminator
  float fill = max((dot(n, FILL) + 0.3) / 1.3, 0.0);
  vec3 sky = mix(vec3(0.20, 0.17, 0.17), vec3(0.62, 0.62, 0.66), dot(n, vec3(0.0, 1.0, 0.0)) * 0.5 + 0.5);
  vec3 lit = albedo * (sky * occlusion * 0.4 + 1.45 * key * mix(1.0, occlusion, 0.55)
                       + 0.12 * fill * occlusion * vec3(0.85, 0.92, 1.05));
  // wet surface: a sharp highlight and a broad sheen, both stronger at grazing angles (Schlick, water F0 0.02)
  vec3 h = normalize(KEY + VIEW);
  float nh = max(dot(n, h), 0.0);
  float fresnel = 0.02 + 0.98 * pow(1.0 - max(dot(n, VIEW), 0.0), 5.0);
  float gloss = GLOSS[t] * wetness;
  float sharp = mix(60.0, 600.0, wetness);
  float highlight = (sharp + 8.0) / 25.0 * pow(nh, sharp) * 0.2 + 0.5 * pow(nh, 18.0);
  float spec = gloss * highlight * mix(0.25, 1.0, fresnel) * max(nl, 0.0) * mix(1.0, occlusion, 0.7);
  vec3 c = lit + spec;
  float rim = 1.0 - abs(vN.z);
  c *= 1.0 - 0.2 * rim * rim;
  return vec4(pow(c / (1.0 + 0.12 * c), vec3(1.0 / 2.2)), opacity);  // gentle highlight roll-off, back to display
}

void main() {
  vec3 n = normalize(vN);
  color = shadeTextured(n);
}`, "Soft");

// The tissue textures as three texture arrays (colour, normal, surface) on units NiiVue leaves alone (11-15 are only
// its drawing tools' graph cut). Until they load, textured meshes draw in each tissue's flat tint.
const COLOUR_UNIT = 13, NORMAL_UNIT = 14, SURFACE_UNIT = 15;
const TISSUES = __TISSUES__;
const LABEL_TISSUES = __LABEL_TISSUES__;
const TISSUE_COLOURS = __TISSUE_COLOURS__;
{
  const gl = nv.gl;
  const program = nv.meshShaders[SOFT_SHADER].shader.program;
  gl.useProgram(program);
  gl.uniform1i(gl.getUniformLocation(program, "tissueColour"), COLOUR_UNIT);
  gl.uniform1i(gl.getUniformLocation(program, "tissueNormal"), NORMAL_UNIT);
  gl.uniform1i(gl.getUniformLocation(program, "tissueSurface"), SURFACE_UNIT);
}
// `srgb`: colour maps, stored as sRGB so the GPU filters them and hands the shader linear values
async function textureArray(unit, files, srgb = false) {
  const gl = nv.gl;
  const images = await Promise.all(files.map(async (file) => {
    const r = await fetch(`/viewer/textures/${file}`);
    if (!r.ok) throw new Error(`${file}: ${r.status}`);
    return createImageBitmap(await r.blob(), { premultiplyAlpha: "none", colorSpaceConversion: "none" });
  }));
  const size = images[0].width;
  gl.activeTexture(gl.TEXTURE0 + unit);
  gl.bindTexture(gl.TEXTURE_2D_ARRAY, gl.createTexture());
  gl.texStorage3D(gl.TEXTURE_2D_ARRAY, Math.log2(size) + 1, srgb ? gl.SRGB8_ALPHA8 : gl.RGBA8, size, size, images.length);
  const flip = gl.getParameter(gl.UNPACK_FLIP_Y_WEBGL), premultiply = gl.getParameter(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL);
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
  images.forEach((image, i) => gl.texSubImage3D(gl.TEXTURE_2D_ARRAY, 0, 0, 0, i, size, size, 1, gl.RGBA, gl.UNSIGNED_BYTE, image));
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, flip);
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, premultiply);
  gl.generateMipmap(gl.TEXTURE_2D_ARRAY);
  gl.texParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
  gl.texParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_WRAP_S, gl.REPEAT);
  gl.texParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_WRAP_T, gl.REPEAT);
  const aniso = gl.getExtension("EXT_texture_filter_anisotropic");
  if (aniso) gl.texParameterf(gl.TEXTURE_2D_ARRAY, aniso.TEXTURE_MAX_ANISOTROPY_EXT, 8);
  gl.activeTexture(gl.TEXTURE0);
}
async function loadTissueTextures() {
  await textureArray(COLOUR_UNIT, TISSUES.map((t) => `${t}.jpg`), true);
  await textureArray(NORMAL_UNIT, TISSUES.map((t) => `${t}_normal.jpg`));
  await textureArray(SURFACE_UNIT, TISSUES.map((t) => `${t}_surface.jpg`));
  const gl = nv.gl;
  const program = nv.meshShaders[SOFT_SHADER].shader.program;
  gl.useProgram(program);
  gl.uniform1f(gl.getUniformLocation(program, "texturesReady"), 1.0);
  nv.drawScene();
}
loadTissueTextures().catch((e) => console.warn("Tissue textures not loaded; textured meshes stay flat:", e));

function setStatus(text, kind = "") {
  $("status").textContent = text;
  $("status").className = `float ${kind}`;
}

const visibleParts = () => parts.filter(({ label }) => !hiddenLabels.has(label) && alphaOf(label) > 0);

// One organ's triangles, from the mesh VAO already bound.
function drawPart({ first_face, face_count }) {
  nv.gl.drawElements(nv.gl.TRIANGLES, face_count * 3, nv.gl.UNSIGNED_INT, first_face * 12); // 3 uint32 per face
}

function partCentre(points, { first_vertex, vertex_count }) {
  const sum = [0, 0, 0];
  for (let i = first_vertex * 3; i < (first_vertex + vertex_count) * 3; i++) sum[i % 3] += points[i];
  return sum.map((total) => total / vertex_count);
}

// NiiVue has one opacity per mesh and all organs share a mesh, so draw it organ by organ: opaque ones first, then the
// see-through ones from far to near, blended and without writing depth so that they don't hide each other. Their
// triangles aren't in depth order (folds of one organ, organs wrapped round each other), so a surface at the back can
// land on top of one in front. The front-most see-through surface is therefore found and drawn once more over the rest:
// without that, whole sections seem to vanish as soon as an organ is a little less than opaque.
const drawWholeMeshes = nv.drawMesh3D.bind(nv);
nv.drawMesh3D = (...args) => {
  const [isDepthTest = true, globalAlpha = 1, mvp, , normal] = args;
  const mesh = nv.meshes[0];
  // A global alpha or no depth test (NiiVue's x-ray pass) isn't handled here: NiiVue draws those itself.
  if (!mesh || !parts.length || !mvp || !isDepthTest || globalAlpha !== 1) return drawWholeMeshes(...args);
  if (!mesh.visible || mesh.opacity <= 0) return;
  const gl = nv.gl;
  const picking = nv.uiData.mouseDepthPicker; // NiiVue finding what was clicked
  const shader = picking ? nv.pickingMeshShader : nv.meshShaders[SOFT_SHADER].shader;
  const alpha = (part) => (picking ? 1 : mesh.opacity * alphaOf(part.label));
  const depth = ({ centre: [x, y, z] }) => mvp[2] * x + mvp[6] * y + mvp[10] * z + mvp[14];
  const visible = visibleParts();
  const solid = visible.filter((part) => alpha(part) >= 1);
  const clear = visible.filter((part) => alpha(part) < 1).sort((a, b) => depth(b) - depth(a));

  shader.use(gl);
  gl.uniformMatrix4fv(shader.uniforms.mvpMtx, false, mvp);
  gl.uniformMatrix4fv(shader.uniforms.normMtx, false, normal);
  gl.enable(gl.DEPTH_TEST);
  gl.depthFunc(gl.LEQUAL);
  gl.enable(gl.CULL_FACE);
  gl.cullFace(gl.BACK);
  gl.bindVertexArray(mesh.vao);

  gl.disable(gl.BLEND);
  gl.depthMask(true);
  gl.uniform1f(shader.uniforms.opacity, 1);
  solid.forEach(drawPart);

  gl.enable(gl.BLEND);
  gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA); // canvas stays opaque
  const blend = (strength) => (part) => {
    gl.uniform1f(shader.uniforms.opacity, strength(alpha(part)));
    drawPart(part);
  };
  gl.depthMask(false);
  clear.forEach(blend((a) => a / 2));
  gl.colorMask(false, false, false, false); // depth only: where the front-most see-through surface is
  gl.depthMask(true);
  clear.forEach(drawPart);
  gl.colorMask(true, true, true, true);
  gl.depthMask(false);
  // Passes the depth test on that surface alone. With the half above, it ends up exactly as opaque as its slider says.
  clear.forEach(blend((a) => a / (2 - a)));

  gl.disable(gl.BLEND);
  gl.depthMask(true);
  gl.bindVertexArray(nv.unusedVAO);
  nv.readyForSync = true;
};

const organGroups = ["Internal Organs", "Blood Vessels", "Bones", "Muscles", "Nervous System", "Other Structures"];
const tissueGroups = {
  artery: "Blood Vessels", vein: "Blood Vessels", bone: "Bones", muscle: "Muscles",
  nerve: "Nervous System", brain: "Nervous System", other: "Other Structures",
};
const organOrder = new Intl.Collator(undefined, { numeric: true });
const organSubgroups = {
  "Bones": [
    { name: "Vertebrae", pattern: /^vertebrae [ctls][0-9]+$/i, compare: compareVertebrae },
    { name: "Ribs", pattern: /^(left|right) rib [0-9]+$/i },
  ],
  "Internal Organs": [
    { name: "Lung Lobes", pattern: /^(left|right) lung .+ lobe$/i },
    // the Cardiac anatomy add-on's parts of the heart, shown and hidden together
    { name: "Heart", pattern: /^(heart|myocardium|(left|right) (atrium|ventricle))$/i, min: 2 },
  ],
};

function compareVertebrae(a, b) {
  const level = ({ label }) => organName(label).split(" ").at(-1);
  const left = level(a);
  const right = level(b);
  const regions = "CTLS"; // cervical, thoracic, lumbar, sacral
  return regions.indexOf(left[0]) - regions.indexOf(right[0]) || organOrder.compare(left, right);
}

function updateOrganSwatches() {
  const list = $("organ-list");
  const rgba = nv.meshes[0]?.rgba255;
  for (const swatch of list.querySelectorAll(".organ-swatch")) {
    const offset = Number(swatch.dataset.vertex) * 4;
    const bakedTissue = TISSUES[rgba?.[offset + 1]];
    const tissue = bakedTissue ?? LABEL_TISSUES[swatch.dataset.label] ?? "other";
    const colour = TISSUE_COLOURS[tissue];
    swatch.style.backgroundColor = `rgb(${colour.join(", ")})`;
    swatch.style.backgroundImage = `url("/viewer/textures/${tissue}.jpg")`;
  }
}

function renderOrgans(note = "Organ visibility is unavailable for this result.") {
  const list = $("organ-list");
  list.replaceChildren();
  $("organ-controls").hidden = !parts.length;
  $("organ-search").hidden = !parts.length;
  $("organ-note").hidden = !!parts.length;
  $("organ-note").textContent = note;
  const groups = new Map(organGroups.map((name) => [name, []]));
  for (const part of [...parts].sort((a, b) => organOrder.compare(organName(a.label), organName(b.label)))) {
    const tissue = LABEL_TISSUES[part.label] ?? "other";
    groups.get(tissueGroups[tissue] ?? "Internal Organs").push(part);
  }
  for (const [name, members] of groups) {
    if (!members.length) continue;
    list.append(organGroup(name, members, organGroupRows(name, members), !list.firstElementChild));
  }
  syncOrganControls();
  updateOrganSwatches();
  filterOrgans();
}

// Lists the organs where each word typed starts a word of the organ's name or of its groups' names ("left rib", "bones").
function filterOrgans() {
  const list = $("organ-list");
  const typed = $("organ-search").value.toLowerCase().split(/\\s+/).filter(Boolean);
  for (const row of list.querySelectorAll(".organ-row")) {
    // the name alone: the row's text also holds the volume, with no space before it
    const names = [organName(Number(row.querySelector("input[type=checkbox]").value))];
    for (let group = row.closest("details"); group; group = group.parentElement.closest("details")) {
      names.push(group.querySelector("summary").textContent);
    }
    const words = names.join(" ").toLowerCase().split(/[\\s-]+/);
    row.hidden = !typed.every((start) => words.some((word) => word.startsWith(start)));
  }
  for (const section of list.querySelectorAll(".organ-group")) {
    const rows = [...section.querySelectorAll(".organ-row")];
    const shown = rows.filter((row) => !row.hidden).length;
    section.hidden = !shown;
    // A group's checkbox and slider change every organ in it, so they are offered only while all of those are listed.
    section.classList.toggle("partial", shown < rows.length);
    // Matches are shown unfolded; clearing the search puts the groups back as they were.
    const group = section.querySelector(":scope > details");
    if (typed.length) {
      group.dataset.wasOpen ??= group.open;
      group.open = true;
    } else if (group.dataset.wasOpen) {
      group.open = group.dataset.wasOpen === "true" || !!group.querySelector(".organ-row.selected");
      delete group.dataset.wasOpen;
    }
  }
  $("organ-no-match").hidden = !parts.length || !!list.querySelector(".organ-row:not([hidden])");
}

$("organ-search").oninput = filterOrgans;

function organGroupRows(name, members) {
  const remaining = new Set(members);
  const rows = [];
  for (const rule of organSubgroups[name] ?? []) {
    const matching = Array.from(remaining).filter(({ label }) => rule.pattern.test(organName(label)));
    if (matching.length < (rule.min ?? 1)) continue;  // a lone heart (no chambers) stays a row of its own
    if (rule.compare) matching.sort(rule.compare);
    for (const part of matching) remaining.delete(part);
    rows.push(organGroup(rule.name, matching, matching.map(organRow)));
  }
  return [...rows, ...Array.from(remaining, organRow)];
}

function organGroup(name, members, rows, open = false) {
  const section = document.createElement("div");
  section.className = "organ-group";
  const toggle = document.createElement("label");
  toggle.className = "organ-group-toggle";
  const box = document.createElement("input");
  box.type = "checkbox";
  box.setAttribute("aria-label", `${name} visibility`);
  box.onchange = () => setOrgansVisible(members, box.checked);
  toggle.append(box);
  const group = document.createElement("details");
  group.open = open;
  const heading = document.createElement("summary");
  heading.textContent = name;
  group.append(heading, opacityControl(name, members), ...rows);
  section.append(toggle, group);
  return section;
}

function organRow(part) {
  const { label, first_vertex } = part;
  const row = document.createElement("div");
  row.className = "organ-row";
  const toggle = document.createElement("label");
  toggle.className = "organ-name";
  const swatch = document.createElement("span");
  swatch.className = "organ-swatch";
  swatch.dataset.label = label;
  swatch.dataset.vertex = first_vertex;
  swatch.setAttribute("aria-hidden", "true");
  const box = document.createElement("input");
  box.type = "checkbox";
  box.value = label;
  box.onchange = () => setOrgansVisible([part], box.checked);
  const name = document.createElement("span");
  name.textContent = organName(label);
  if (organVolume(label)) {
    const volume = document.createElement("span");
    volume.className = "organ-ml";
    volume.textContent = organVolume(label);
    name.append(volume);
  }
  toggle.append(swatch, name, box);
  row.append(toggle, opacityControl(organName(label), [part]));
  return row;
}

// An opacity slider for one organ, or for every organ of a group.
function opacityControl(name, members) {
  const control = document.createElement("label");
  control.className = "organ-opacity";
  control.dataset.labels = members.map(({ label }) => label).join();
  const slider = document.createElement("input");
  slider.type = "range";
  slider.min = 0;
  slider.max = 1;
  slider.step = 0.05;
  slider.setAttribute("aria-label", `${name} opacity`);
  slider.oninput = () => setOrganAlpha(members, Number(slider.value));
  control.append(slider, document.createElement("output"));
  return control;
}

function syncOrganControls() {
  const list = $("organ-list");
  for (const group of list.querySelectorAll(".organ-group")) {
    const members = group.querySelectorAll(".organ-row input[type=checkbox]");
    let visibleCount = 0;
    for (const box of members) {
      box.checked = !hiddenLabels.has(Number(box.value));
      if (box.checked) visibleCount++;
    }
    const toggle = group.querySelector(":scope > .organ-group-toggle input");
    toggle.checked = visibleCount === members.length;
    toggle.indeterminate = visibleCount > 0 && !toggle.checked;
  }
  for (const control of list.querySelectorAll(".organ-opacity")) {
    const labels = control.dataset.labels.split(",").map(Number);
    const values = labels.map(alphaOf);
    const average = values.reduce((sum, value) => sum + value, 0) / values.length;
    const slider = control.querySelector("input");
    slider.value = average;
    slider.disabled = labels.every((label) => hiddenLabels.has(label));
    control.querySelector("output").textContent =
      values.every((value) => value === values[0]) ? `${Math.round(average * 100)}%` : "Mixed";
  }
}

function setOrgansVisible(members, visible) {
  for (const { label } of members) {
    if (visible) hiddenLabels.delete(label);
    else hiddenLabels.add(label);
  }
  redrawOrgans();
}

function showAllOrgans() {
  organAlpha.clear();  // solid again, as well as shown
  setOrgansVisible(parts, true);
}

function setOrganAlpha(members, alpha) {
  for (const { label } of members) organAlpha.set(label, alpha);
  redrawOrgans();
}

function redrawOrgans() {
  clearMeshHover();
  syncOrganControls();
  nv.drawScene();
}

$("show-organs").onclick = showAllOrgans;
$("hide-organs").onclick = () => setOrgansVisible(parts, false);

// 3D: only the mesh (a CT volume rendering would hide it). Slices: CT with the label overlay.
function applyMode() {
  clearMeshHover();
  document.querySelectorAll("#mode button").forEach((b) => b.classList.toggle("on", b.dataset.mode === mode));
  const slices = mode === "slices";
  $("meshOpacity").parentElement.hidden = slices;
  $("labelOpacity").parentElement.hidden = !slices;
  if (!nv.volumes.length && !nv.meshes.length) return;
  if (nv.volumes[0]) nv.setOpacity(0, slices ? 1 : 0);  // the CT loads after the mesh
  if (nv.volumes[1]) nv.setOpacity(1, slices ? Number($("labelOpacity").value) : 0);
  // NiiVue draws meshes on 2D slices too, where they would cover the CT
  if (nv.meshes[0]) nv.setMeshProperty(nv.meshes[0].id, "opacity", slices ? 0 : Number($("meshOpacity").value));
  nv.setSliceType(slices ? SLICE_TYPE.MULTIPLANAR : SLICE_TYPE.RENDER);
}

// Loads run one at a time (NiiVue can't cancel one halfway); a load that's no longer wanted when its turn comes, or
// partway through, stops, so its late files don't land on top of the result now selected.
let loading = Promise.resolve();
function show(record) {
  $("scans").hidePopover();
  clearMeshHover();
  current = record.id;
  renderRecords(lastRecords);
  // a failed load was already reported by its caller; the next one still runs
  loading = loading.catch(() => {}).then(() => (current === record.id ? load(record) : undefined));
  return loading;
}

// A NIfTI being uploaded, shown as slices from the browser's own copy while it uploads and segments; the result
// replaces it when the job is done. (A DICOM ZIP is unpacked on the server only, so it shows nothing until then.)
// It goes on screen at once, not after a result still loading in the queue (its CT can take minutes to download);
// that result's download, landing later, puts it back, so it's shown again once the queue reaches it.
let uploads = 0;
function previewUpload(file) {
  clearMeshHover();
  const id = `upload-${++uploads}`;  // no record has this id, so choosing one stops the preview
  current = id;
  renderRecords(lastRecords);
  const shown = showPreview(id, file);
  loading = loading.catch(() => {}).then(async () => {
    if (!(await shown)) return;  // not read: nothing to put back
    const onScreen = nv.volumes.length === 1 && nv.volumes[0].holoPreview === id;
    if (current === id && !onScreen) await showPreview(id, file);
  });
  return loading;
}

// False if the browser couldn't read the file.
async function showPreview(id, file) {
  if (current !== id) return true;
  parts = [];
  names = {};
  hiddenLabels.clear();
  organAlpha.clear();
  for (const m of [...nv.meshes]) nv.removeMesh(m);
  while (nv.volumes.length) nv.removeVolume(nv.volumes[0]);
  renderOrgans("Organs appear when segmenting finishes.");
  document.querySelector('[data-mode="3d"]').disabled = true;
  mode = "slices";
  applyMode();
  const url = URL.createObjectURL(file);
  try {
    await nv.loadVolumes([{ url, name: file.name, colormap: "gray", cal_min: -160, cal_max: 240 }]);
  } catch {
    return false;  // a file the browser can't read is still sent: the server says what's wrong with it
  } finally {
    URL.revokeObjectURL(url);
  }
  if (current !== id) return true;
  if (nv.volumes[0]) nv.volumes[0].holoPreview = id;
  applyMode();
  return true;
}

// The upload's result when its job is done: in 3D, even if Slices was chosen during the upload.
function showFinished(record) {
  preferredMode = "3d";
  return show(record);
}

// An upload's preview, when the scan won't be segmented (rejected, or the job failed): the result that was on screen
// before comes back, or nothing when there was none. Choosing another result meanwhile already ended it.
function endPreview(id, previous) {
  if (current !== id) return loading;
  if (previous) return show(previous);
  current = null;
  loading = loading.catch(() => {}).then(() => {
    if (current !== null) return;
    parts = [];
    for (const m of [...nv.meshes]) nv.removeMesh(m);
    while (nv.volumes.length) nv.removeVolume(nv.volumes[0]);
    renderOrgans("No result open.");
  });
  return loading;
}

// The mesh first (tens of MB) so the 3D view shows quickly, then the CT and labels for the slices (the CT is hundreds of
// MB on a fine scan, and isn't compressed).
async function load(record) {
  const stale = () => current !== record.id;
  parts = [];
  hiddenLabels.clear();
  organAlpha.clear();
  renderOrgans("Loading organs…");
  setStatus("Loading result…", "busy");
  const has = (kind) => hasFile(record, kind);
  for (const m of [...nv.meshes]) nv.removeMesh(m);
  while (nv.volumes.length) nv.removeVolume(nv.volumes[0]);  // the last result's slices aren't this one's
  const json = (url, empty) => fetch(url).then((r) => (r.ok ? r.json() : empty)).catch(() => empty);
  const textured = has("mesh-textured");
  const [foundNames, foundParts] = await Promise.all([
    has("labels") ? json(`/viewer/labels/${record.id}`, {}) : {},
    textured ? json(`/viewer/mesh-parts/${record.id}`, []) : [],
  ]);
  if (stale()) return;
  names = foundNames;
  parts = Array.isArray(foundParts) ? foundParts : [];
  // a mesh that fails to download or parse leaves the slices to show: they're loaded all the same
  let meshed = false, meshFailed = null;
  if (textured) {
    try {
      meshed = await loadMesh(record, stale);
    } catch (e) {
      meshFailed = `The 3D model couldn't be loaded (${e.message ?? e}): showing slices.`;
    }
  }
  if (stale()) return;
  renderOrgans();
  document.querySelector('[data-mode="3d"]').disabled = !meshed;
  mode = meshed ? preferredMode : "slices";
  if (meshed) {
    applyMode();
    setStatus("Loading slices…", "busy");
  } else if (meshFailed) {
    setStatus(`${meshFailed} Loading them…`, "error");
  }
  const volumes = [{ url: `/files/${record.id}-ct`, name: "ct.nii", colormap: "gray", cal_min: -160, cal_max: 240 }];
  if (has("labels")) volumes.push({ url: `/files/${record.id}-labels`, name: "labels.nii", colormap: "random" });
  await nv.loadVolumes(volumes);
  if (stale()) return;
  if (nv.volumes[1]) {
    // NiiVue's "random" map gives neighbouring ids distinct colours; an overlay is transparent below cal_min, so
    // the background (0) stays clear. (A colormapLabel LUT tinted the whole background in NiiVue 0.69.)
    Object.assign(nv.volumes[1], { cal_min: 0.5, cal_max: 255 });
    nv.updateGLVolume();
  }
  applyMode();
  if (meshFailed) setStatus(meshFailed, "error");
  else setStatus(meshed ? "" : "No textured mesh for this result. Showing slices.");
}

// The result's textured mesh; false if a newer result was chosen meanwhile.
async function loadMesh(record, stale) {
  const mesh = await NVMesh.loadFromUrl({
    url: `/files/${record.id}-mesh-textured`, name: "mesh-textured.mz3", gl: nv.gl,
  });
  if (stale()) return false;
  for (const part of parts) part.centre = partCentre(mesh.pts, part);
  nv.addMesh(mesh);
  nv.setMeshShader(mesh.id, SOFT_SHADER);
  return true;
}

let lastRecords = [];
// The row being renamed or asked about deleting: { id, action: "rename" | "delete" }, or null.
let editing = null;

function iconButton(text, title, onclick, extra = "") {
  const button = document.createElement("button");
  button.type = "button";
  button.className = `icon ${extra}`.trim();
  button.textContent = text;
  button.title = title;
  button.setAttribute("aria-label", title);
  button.onclick = onclick;
  return button;
}

// What the server said went wrong, from a failed fetch.
async function failure(r) {
  const body = await r.json().catch(() => ({}));
  return typeof body.detail === "string" ? body.detail : `The server answered ${r.status}.`;
}

async function rename(record, name) {
  const r = await fetch(`/records/${record.id}`, {
    method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ name }),
  });
  if (!r.ok) throw new Error(await failure(r));
  editing = null;
  await loadRecords();
}

async function remove(record) {
  const r = await fetch(`/records/${record.id}`, { method: "DELETE" });
  if (!r.ok) throw new Error(await failure(r));
  editing = null;
  const records = await loadRecords();
  if (record.id !== current) return;
  if (records.length) return show(records[0]);
  // nothing left to show: a load in progress stops (it's stale now); clearing waits for it, since NiiVue adds its
  // volumes when it finishes, and is skipped if another result was chosen meanwhile
  current = null;
  loading = loading.catch(() => {}).then(() => {
    if (current !== null) return;
    for (const m of [...nv.meshes]) nv.removeMesh(m);
    while (nv.volumes.length) nv.removeVolume(nv.volumes[0]);
    parts = [];
    renderOrgans("No result open.");
  });
  return loading;
}

function recordRow(record) {
  const li = document.createElement("li");
  const reportError = (e) => setStatus(e.message ?? String(e), "error");
  const cancel = () => { editing = null; renderRecords(lastRecords); };
  if (editing?.id === record.id && editing.action === "rename") {
    const input = document.createElement("input");
    input.value = record.name ?? "";
    input.placeholder = record.id.slice(0, 12);
    input.maxLength = 100;
    input.setAttribute("aria-label", "New name");
    const save = () => {
      const name = input.value.trim();
      if (!name) return cancel();
      rename(record, name).catch(reportError);
    };
    input.onkeydown = (event) => {
      if (event.key === "Enter") save();
      if (event.key === "Escape") cancel();
    };
    li.append(input, iconButton("✓", "Save name", save), iconButton("✕", "Cancel", cancel));
    queueMicrotask(() => { input.focus(); input.select(); });
    return li;
  }
  if (editing?.id === record.id && editing.action === "delete") {
    const ask = document.createElement("span");
    ask.className = "ask";
    ask.textContent = `Delete ${record.name ?? record.id.slice(0, 12)}?`;
    li.append(ask, iconButton("✓", "Delete for good", () => remove(record).catch(reportError), "danger"),
      iconButton("✕", "Keep it", cancel));
    return li;
  }
  const open = document.createElement("button");
  open.className = record.name ? "open" : "open id";
  open.textContent = record.name ?? record.id.slice(0, 12);
  open.title = record.name ? `${record.name} (${record.id})` : record.id;
  open.classList.toggle("on", record.id === current);
  open.onclick = () => show(record).catch(reportError);
  const edit = (action) => () => { editing = { id: record.id, action }; renderRecords(lastRecords); };
  li.append(open, iconButton("✎", "Rename", edit("rename")), iconButton("🗑", "Delete", edit("delete")));
  return li;
}

function renderRecords(records) {
  const list = $("records");
  list.replaceChildren();
  if (!records.length) {
    list.innerHTML = '<li class="empty">No finished jobs yet.</li>';
    return;
  }
  for (const record of records) list.append(recordRow(record));
}

async function loadRecords() {
  lastRecords = await fetch("/records").then((r) => r.json());
  renderRecords(lastRecords);
  return lastRecords;
}

function duration(secs) {
  return secs < 60 ? `${secs} s` : `${Math.floor(secs / 60)} min ${String(secs % 60).padStart(2, "0")} s`;
}

// The server's estimate (null while the engine loads or the scan's size is unknown): left out until there is one.
function etaText(eta) {
  if (eta == null) return "";
  return eta > 0 ? ` · about ${duration(eta)} left` : " · almost done";
}

async function poll(jobId) {
  const started = Date.now();
  for (;;) {
    const r = await fetch(`/job-status?job_id=${jobId}`);
    const s = await r.json();
    const secs = Math.round((Date.now() - started) / 1000);
    if (s.status === "done") return;
    if (s.status === "error") throw new Error(s.msg || "The job failed.");
    const ahead = s.queue_position ? ` (${s.queue_position} ${s.queue_position === 1 ? "job" : "jobs"} ahead)` : "";
    const what = s.status === "in_queue" ? `Waiting in queue${ahead}` : "Segmenting";
    setStatus(`${what}… ${duration(secs)}${etaText(s.eta_seconds)}`, "busy");
    await new Promise((resolve) => setTimeout(resolve, 2000));
  }
}

// Each list's box ticks or clears all its add-ons, and shows whether some, all or none are ticked.
for (const group of document.querySelectorAll(".addon-group")) {
  const all = group.querySelector(".addon-all");
  const boxes = [...group.querySelectorAll(".addon-list input[name=addons]")];
  const sync = () => {
    const ticked = boxes.filter((box) => box.checked).length;
    all.checked = ticked === boxes.length;
    all.indeterminate = ticked > 0 && ticked < boxes.length;
    group.querySelector(".addon-count").textContent =
      ticked === boxes.length ? "(all)" : ticked ? `(${ticked} of ${boxes.length})` : "(none)";
  };
  all.onchange = () => {
    for (const box of boxes) box.checked = all.checked;
    sync();
  };
  for (const box of boxes) box.onchange = sync;
}

$("upload").onsubmit = async (event) => {
  event.preventDefault();
  const file = $("file").files[0];
  const form = new FormData();
  form.append("file", file);
  form.append("file_type", file.name.toLowerCase().endsWith(".zip") ? "dicom" : "nifti");
  for (const box of document.querySelectorAll("input[name=addons]:checked")) form.append("addons", box.value);
  $("run").disabled = true;
  const previous = lastRecords.find((rec) => rec.id === current);
  let preview = null;
  try {
    $("scans").hidePopover();
    if (!file.name.toLowerCase().endsWith(".zip")) {
      previewUpload(file);
      preview = current;
    }
    setStatus("Uploading…", "busy");
    const r = await fetch("/new-job", { method: "POST", body: form });
    const body = await r.json();
    if (!r.ok) throw new Error(typeof body.detail === "string" ? body.detail : JSON.stringify(body.detail));
    await poll(body.id);
    const records = await loadRecords();
    const record = records.find((rec) => rec.id === body.id);
    if (record) await showFinished(record);
    setStatus("Done.", "done");
  } catch (error) {
    if (preview) await endPreview(preview, previous).catch(() => {});
    setStatus(error.message, "error");  // after the result that came back has loaded, so it isn't overwritten
  } finally {
    $("run").disabled = false;
  }
};

$("mode").onclick = (event) => {
  if (!event.target.dataset.mode) return;
  preferredMode = event.target.dataset.mode;
  mode = preferredMode;
  applyMode();
};
$("labelOpacity").oninput = () => { if (mode === "slices" && nv.volumes[1]) nv.setOpacity(1, Number($("labelOpacity").value)); };
$("meshOpacity").oninput = () => {
  clearMeshHover();
  if (mode === "3d" && nv.meshes[0]) nv.setMeshProperty(nv.meshes[0].id, "opacity", Number($("meshOpacity").value));
};

const records = await loadRecords();
if (records.length) {
  setOrganSidebar(matchMedia("(min-width: 961px)").matches, false);
  show(records[0]).catch((e) => setStatus(String(e), "error"));
} else {
  $("scans").showPopover();
}
</script>
</body>
</html>
"""


def _tissue_glsl() -> str:
    """Per-tissue shader constants, indexed by the tissue index the textured mesh carries (Tissue order)."""
    looks = [TISSUES[t] for t in Tissue]
    n = len(looks)

    def floats(values: list[float]) -> str:
        return ", ".join(f"{v:.3f}" for v in values)

    tints = ", ".join(f"vec3({floats([c / 255 for c in look.colour])})" for look in looks)
    return "\n".join([
        f"const int TISSUE_COUNT = {n};",
        f"const vec3 TINT[{n}] = vec3[{n}]({tints});",
        f"const float TILE_MM[{n}] = float[{n}]({floats([look.tile_mm for look in looks])});",
        f"const float RELIEF[{n}] = float[{n}]({floats([look.relief for look in looks])});",
        f"const float GLOSS[{n}] = float[{n}]({floats([look.gloss for look in looks])});",
        f"const float TRANSLUCENCY[{n}] = float[{n}]({floats([look.translucency for look in looks])});",
    ])  # fmt: skip


# Use the same tissue assignments, colours and textures for the mesh and the organ sidebar.
VIEWER_HTML = (
    VIEWER_HTML.replace("__TISSUES__", json.dumps([str(t) for t in Tissue]))
    .replace("__TISSUE_GLSL__", _tissue_glsl())
    .replace("__LABEL_TISSUES__", json.dumps(LABELS))
    .replace("__TISSUE_COLOURS__", json.dumps({tissue: look.colour for tissue, look in TISSUES.items()}))
)
