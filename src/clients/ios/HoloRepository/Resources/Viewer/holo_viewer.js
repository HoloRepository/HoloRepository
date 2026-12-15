// HoloRepository viewer for the mobile apps: NiiVue draws the HoloRepository server's surface meshes (.mz3) in 3D,
// and its CT and label map on 2D slices. A device where NiiVue can't start (no WebGL 2) reports an error instead.
//
// App -> page:  HoloViewer.loadCase(case), HoloViewer.setVisible(ids), HoloViewer.resetView(),
//               HoloViewer.setOpacity(group, value), HoloViewer.setStructureOpacity(id, value),
//               HoloViewer.loadSlices(slices), HoloViewer.setView(view), HoloViewer.setSlicePosition(value),
//               HoloViewer.highlight(id), HoloViewer.setTool(tool), HoloViewer.setMeasurements(list),
//               HoloViewer.setPins(pins), HoloViewer.goTo(mm), HoloViewer.setWindow(min, max),
//               HoloViewer.setLabelOpacity(value), HoloViewer.setCamera(side)
// Page -> app:  {type: "ready"}                      once, when the page can take calls
//               {type: "tap", id}                     id is null when tapping empty space (3D) or background (slices)
//               {type: "loaded", id}                  after each loadCase that could be shown
//               {type: "error", message}              a case's meshes could not be shown
//               {type: "slicesLoaded", id}            the CT (and label map) of the case are ready for 2D views
//               {type: "slicesError", message}        they could not be shown (3D still works)
//               {type: "slice", value, mm, structure} the 2D view's slice position changed, 0...1 (null in "all");
//                                                     mm: the crosshair, structure: the structure under it (label
//                                                     map), or null
//               {type: "measured", measurement}       a distance was measured on a slice (see setMeasurements)
//               {type: "pinTapped", id}               a pin's marker was tapped
//
// case = { id, structures: [{ id, name, group, colorHex, volumeML, mesh? }], visible: [ids], mesh?, meshTextured? }
//   case.mesh:      one whole mesh, e.g. the server's mesh with every organ in it, drawn in its own colours (with the
//                   tissue shader when case.meshTextured is true). It isn't a structure, so it can't be hidden, faded
//                   or tapped on its own.
//   structure.mesh: that structure's own mesh, for when meshes come one per organ: shown, hidden, faded and tapped.
//   structure.textured: true when that mesh is the server's textured style (tissue data in its vertex colours): it is
//                   drawn with the server's tissue shader and textures (holo_tissue.js) instead of in colorHex.
//   Mesh paths are relative to this page, e.g. "server/<name>.mz3"; the app serves them. Meshes are in RAS mm.
//
// slices = { ct: "server/<name>.nii", labels: "server/<name>.nii" or null, labelValues: { structureId: value } }
//   The CT is shown in grey (window -160...240 HU until setWindow) with the label map over it, each structure in its
//   colour (setLabelOpacity: how strongly, 0 = the plain CT). Hidden structures are clear on the slices too; a
//   highlighted structure stays bright while the rest dim.
// view = "3d" (the meshes), "axial", "coronal" or "sagittal" (one CT slice), or "all" (the three slices and the
//   meshes in a grid). Meshes show only in 3D; the CT never shows in 3D.
// opacity: setOpacity sets a whole group; setStructureOpacity one structure (null goes back to its group's).
// side (setCamera) = "front", "back", "left", "right" (the patient's), "top" or "bottom".
// tool = "measure" (one finger draws a line on the slice and measures it) or "none" (one finger moves the crosshair).
// measurement = { startMM: [x, y, z], endMM, distance (mm), sliceType, slicePosition, sliceIndex }, as NiiVue keeps
//   its own measurements, so NiiVue draws each one, with its length, on the slice it was made on.
// pin = { id, number, mm: [x, y, z] }: a numbered marker, shown in 3D and on slices within a voxel of it.
(function () {
  "use strict";

  // Front view, turned a little to show depth. NiiVue's azimuth 180 looks at the patient's front.
  var DEFAULT_AZIMUTH = 200, DEFAULT_ELEVATION = 10;
  var MIN_ZOOM = 0.6, MAX_ZOOM = 3.0;
  // A tap counts when the finger moves less than this (CSS pixels) and lifts within this time (ms).
  var TAP_SLOP = 8, TAP_TIME = 500;

  var glCanvas = document.getElementById("gl");
  var nv = null; // null until NiiVue starts, and if it can't
  var renderer = "none"; // "meshes" once a case's meshes are showing
  var loadCount = 0;
  var structures = {}; // structure id -> { structure, mesh }
  var visible = {};
  var opacity = { lesions: 1, organs: 1, vessels: 1, bones: 1, muscles: 1, nervousSystem: 1, other: 1 };
  var structureOpacity = {}; // structure id -> its own opacity, over its group's
  // The CT's window in HU (soft tissue: centre 40, width 400), as the macOS app's presets.
  var DEFAULT_WINDOW = { min: -160, max: 240 };
  var ctWindow = { min: DEFAULT_WINDOW.min, max: DEFAULT_WINDOW.max };
  // NiiVue camera angles for each side, from the macOS app: azimuth 180 looks at the front, 90 at the patient's
  // left; from the top and bottom, the front of the body is at the top of the screen, as on the axial slices.
  var CAMERA = { front: [180, 0], back: [0, 0], left: [90, 0], right: [270, 0], top: [0, 90], bottom: [180, -90] };
  var caseStructures = []; // the last case's structures, with or without meshes
  var view = "3d";
  var highlighted = null; // structure id
  var labelValues = {}; // structure id -> label value in the label map
  var meshesReady = Promise.resolve();
  var tissueShader = null; // the tissue shader, added to NiiVue the first time a textured mesh is shown
  var DEFAULT_LABEL_OPACITY = 0.5, DIMMED = 0.15;
  var labelOpacity = DEFAULT_LABEL_OPACITY;
  var AXIS = { sagittal: 0, coronal: 1, axial: 2 }; // which crosshair coordinate a 2D view steps through
  var tool = "none";
  var measurements = []; // shown once the CT is loaded (NiiVue needs it to place them)
  var MIN_MEASURE_MM = 1; // shorter drags are taken as slips, not measurements
  var measureLayer = document.getElementById("measure");
  var pinLayer = document.getElementById("pins");
  var pins = [];
  var pinElements = {}; // pin id -> its marker
  var pinsQueued = false;

  function post(message) {
    try { window.webkit.messageHandlers.holoViewer.postMessage(message); } catch (e) { /* not in the app */ }
  }

  function clamp(value, min, max) { return Math.min(max, Math.max(min, value)); }

  function rgba255(hex, alpha) {
    var value = parseInt(String(hex || "#888888").replace("#", ""), 16);
    return [(value >> 16) & 255, (value >> 8) & 255, value & 255, Math.round(alpha * 255)];
  }

  function opacityFor(structure) {
    if (structure.group === "lesions") { return 1; }
    var own = structureOpacity[structure.id];
    if (own != null) { return clamp(own, 0, 1); }
    return clamp(opacity[structure.group] == null ? 1 : opacity[structure.group], 0, 1);
  }

  // Meshes show in 3D and in the 3D tile of "all".
  function showsMeshes() { return view === "3d" || view === "all"; }

  // ---- Meshes ---------------------------------------------------------------------------------------------------

  function applyMeshProperties() {
    Object.keys(structures).forEach(function (id) {
      var entry = structures[id];
      var alpha = opacityFor(entry.structure);
      if (highlighted && highlighted !== id) { alpha = Math.min(alpha, DIMMED); }
      entry.mesh.visible = showsMeshes() && !!visible[id] && alpha > 0.01;
      entry.mesh.opacity = alpha;
    });
    // A case shown as one whole mesh: only in 3D (NiiVue would draw it over the slices).
    nv.meshes.forEach(function (mesh) {
      if (!isStructureMesh(mesh)) { mesh.visible = showsMeshes(); }
    });
    nv.drawScene(); // visibility and opacity are read when drawing; nothing is uploaded again
  }

  function isStructureMesh(mesh) {
    return Object.keys(structures).some(function (id) { return structures[id].mesh === mesh; });
  }

  // ---- Slices (CT and label map) ---------------------------------------------------------------------------------

  function removeVolumes() {
    while (nv && nv.volumes.length > 0) { nv.removeVolume(nv.volumes[0]); }
  }

  function structureById(id) {
    for (var i = 0; i < caseStructures.length; i++) { if (caseStructures[i].id === id) { return caseStructures[i]; } }
    return null;
  }

  // The label map's colours: each structure in its colour, hidden ones and the background (0) clear.
  function applyLabelColours() {
    var vol = nv && nv.volumes[1];
    if (!vol) { return; }
    var ids = Object.keys(labelValues);
    var max = 1;
    ids.forEach(function (id) { max = Math.max(max, labelValues[id]); });
    var n = max + 1, R = new Array(n).fill(0), G = new Array(n).fill(0), B = new Array(n).fill(0), A = new Array(n).fill(0);
    ids.forEach(function (id) {
      var structure = structureById(id), value = labelValues[id];
      if (!structure) { return; }
      var rgba = rgba255(structure.colorHex, 1);
      R[value] = rgba[0]; G[value] = rgba[1]; B[value] = rgba[2];
      A[value] = !visible[id] ? 0 : (highlighted && highlighted !== id ? 60 : 255);
    });
    vol.setColormapLabel({ R: R, G: G, B: B, A: A });
  }

  // Volumes show only on the 2D views: a CT volume rendering would hide the meshes in 3D (and in "all", NiiVue's
  // volume rendering is skipped: see start()).
  function applyVolumeOpacity() {
    if (!nv || nv.volumes.length === 0) { return; }
    nv.volumes[0].opacity = view === "3d" ? 0 : 1;
    if (nv.volumes[1]) { nv.volumes[1].opacity = view === "3d" ? 0 : labelOpacity; }
    nv.updateGLVolume();
  }

  function applyWindow() {
    var ct = nv && nv.volumes[0];
    if (!ct) { return; }
    ct.cal_min = ctWindow.min;
    ct.cal_max = ctWindow.max;
    nv.updateGLVolume();
  }

  function applyView() {
    if (!nv) { return; }
    applyVolumeOpacity();
    nv.setSliceType(view === "3d" ? nv.sliceTypeRender : view === "all" ? nv.sliceTypeMultiplanar
      : view === "axial" ? nv.sliceTypeAxial : view === "coronal" ? nv.sliceTypeCoronal : nv.sliceTypeSagittal);
    if (renderer === "meshes") { applyMeshProperties(); }
    postSlice();
  }

  function postSlice() {
    if (!nv || view === "3d" || nv.volumes.length === 0) { return; }
    post({ type: "slice", value: view === "all" ? null : nv.scene.crosshairPos[AXIS[view]],
           mm: Array.from(nv.frac2mm(nv.scene.crosshairPos)).slice(0, 3),
           structure: structureAtCrosshair() });
  }

  // The structure in the label map under the crosshair, or null.
  function structureAtCrosshair() {
    var vol = nv.volumes[1];
    if (!vol) { return null; }
    var vox = vol.mm2vox(nv.frac2mm(nv.scene.crosshairPos));
    var value = Math.round(vol.getValue(vox[0], vox[1], vox[2]));
    var found = null;
    Object.keys(labelValues).forEach(function (id) { if (labelValues[id] === value && visible[id]) { found = id; } });
    return found;
  }

  // Moves the 2D views to the middle of a structure's mesh.
  function centreOn(id) {
    var entry = structures[id];
    if (!entry || !nv || nv.volumes.length === 0) { return; }
    var pts = entry.mesh.pts, sum = [0, 0, 0], count = pts.length / 3;
    if (!count) { return; }
    for (var i = 0; i < pts.length; i += 3) { sum[0] += pts[i]; sum[1] += pts[i + 1]; sum[2] += pts[i + 2]; }
    var frac = nv.mm2frac([sum[0] / count, sum[1] / count, sum[2] / count]);
    nv.scene.crosshairPos = [clamp(frac[0], 0, 1), clamp(frac[1], 0, 1), clamp(frac[2], 0, 1)];
    nv.drawScene();
    postSlice();
  }

  async function loadMeshes(viewerCase, load) {
    while (nv.meshes.length > 0) { nv.removeMesh(nv.meshes[0]); }
    structures = {};
    // NiiVue reads the format from the name, so each mesh is named after its file.
    var fileName = function (path) { return String(path).split("/").pop(); };
    var withMeshes = viewerCase.structures.filter(function (s) { return s.mesh; });
    var list = withMeshes.map(function (s) {
      // A textured mesh in white, so its vertex colours (the tissue data) reach the shader unchanged.
      return { url: s.mesh, name: fileName(s.mesh), rgba255: s.textured ? [255, 255, 255, 255] : rgba255(s.colorHex, 1) };
    });
    if (viewerCase.mesh) {
      // White, so the mesh's own per-vertex colours show unchanged.
      list.push({ url: viewerCase.mesh, name: fileName(viewerCase.mesh), rgba255: [255, 255, 255, 255] });
    }
    await nv.loadMeshes(list);
    if (load !== loadCount) { return false; } // a newer case was loaded meanwhile
    var byName = {};
    withMeshes.forEach(function (s) { byName[fileName(s.mesh)] = s; });
    var texturedMeshes = [];
    nv.meshes.forEach(function (mesh) {
      var structure = byName[mesh.name];
      if (structure) {
        structures[structure.id] = { structure: structure, mesh: mesh };
        if (structure.textured) { texturedMeshes.push(mesh); }
      } else if (viewerCase.mesh && viewerCase.meshTextured && mesh.name === fileName(viewerCase.mesh)) {
        texturedMeshes.push(mesh);
      }
    });
    applyTissueShader(texturedMeshes);
    return true;
  }

  // Draws the textured meshes with the server's tissue shader; the textures load once, in the background.
  function applyTissueShader(texturedMeshes) {
    if (texturedMeshes.length === 0 || !window.HoloTissue) { return; }
    try {
      if (!tissueShader) { tissueShader = window.HoloTissue.addTissueShader(nv); }
      tissueShader.setTextured(true);
      texturedMeshes.forEach(function (mesh) { nv.setMeshShader(mesh.id, tissueShader.index); });
      tissueShader.loadTextures().catch(function (error) {
        // The shader then draws each tissue in its flat colour.
        console.warn("Tissue textures not loaded: " + (error && error.message ? error.message : error));
      });
    } catch (error) {
      console.warn("Tissue shader not available: " + (error && error.message ? error.message : error));
    }
  }

  function clampZoom() {
    if (!nv || renderer !== "meshes" || view !== "3d") { return; }
    var zoom = nv.scene.volScaleMultiplier;
    if (zoom < MIN_ZOOM || zoom > MAX_ZOOM) {
      nv.scene.volScaleMultiplier = clamp(zoom, MIN_ZOOM, MAX_ZOOM);
      nv.drawScene();
    }
  }

  // ---- Measuring (2D) --------------------------------------------------------------------------------------------
  // While the tool is on, a layer over the canvas takes one-finger drags (NiiVue's own touch measuring needs a
  // double tap first). The finished line goes into NiiVue's measurements, which NiiVue draws with its length.

  function applyMeasurements() {
    if (!nv) { return; }
    nv.document.completedMeasurements = nv.volumes.length === 0 ? [] : measurements.map(function (m) {
      return { startMM: m.startMM.slice(), endMM: m.endMM.slice(), distance: m.distance,
               sliceType: m.sliceType, slicePosition: m.slicePosition, sliceIndex: m.sliceIndex };
    });
    nv.drawScene();
    requestAnimationFrame(function () { if (nv) { nv.drawScene(); } }); // the first draw can be missed
  }

  function applyTool() {
    var on = tool === "measure" && !!nv && AXIS[view] !== undefined && nv.volumes.length > 0; // one slice only
    measureLayer.style.pointerEvents = on ? "auto" : "none";
    if (!on) { clearMeasureLayer(); measureDrag = null; }
  }

  function layerPoint(e) {
    var rect = measureLayer.getBoundingClientRect();
    return [e.clientX - rect.left, e.clientY - rect.top];
  }

  // Millimetres under a point of the layer (CSS pixels), or null off the slice.
  function mmAt(point) {
    var dpr = nv.uiData.dpr || 1;
    var frac = nv.canvasPos2frac([point[0] * dpr, point[1] * dpr]);
    return frac && frac[0] >= 0 ? Array.from(nv.frac2mm(frac)).slice(0, 3) : null;
  }

  function lengthMM(a, b) { return Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]); }

  function clearMeasureLayer() {
    var context = measureLayer.getContext("2d");
    context.setTransform(1, 0, 0, 1, 0, 0);
    context.clearRect(0, 0, measureLayer.width, measureLayer.height);
  }

  // The line being drawn, with its length, until the finger lifts.
  function drawMeasureDrag(drag) {
    var dpr = window.devicePixelRatio || 1, rect = measureLayer.getBoundingClientRect();
    if (measureLayer.width !== Math.round(rect.width * dpr)) { measureLayer.width = Math.round(rect.width * dpr); }
    if (measureLayer.height !== Math.round(rect.height * dpr)) { measureLayer.height = Math.round(rect.height * dpr); }
    clearMeasureLayer();
    var context = measureLayer.getContext("2d");
    context.setTransform(dpr, 0, 0, dpr, 0, 0);
    context.strokeStyle = "rgba(255, 204, 51, 1)"; // as NiiVue draws finished measurements
    context.lineWidth = 2;
    context.beginPath();
    context.moveTo(drag.start[0], drag.start[1]);
    context.lineTo(drag.end[0], drag.end[1]);
    context.stroke();
    if (drag.endMM) {
      var text = lengthMM(drag.startMM, drag.endMM).toFixed(1) + " mm";
      context.font = "600 15px -apple-system, sans-serif";
      context.fillStyle = "rgba(255, 255, 255, 1)";
      context.strokeStyle = "rgba(0, 0, 0, 0.8)";
      context.lineWidth = 3;
      context.strokeText(text, drag.end[0] + 10, drag.end[1] - 10);
      context.fillText(text, drag.end[0] + 10, drag.end[1] - 10);
    }
  }

  var measureDrag = null;
  measureLayer.addEventListener("pointerdown", function (e) {
    if (!nv || measureDrag) { return; }
    var point = layerPoint(e), startMM = mmAt(point);
    if (!startMM) { return; }
    measureDrag = { id: e.pointerId, start: point, end: point, startMM: startMM, endMM: startMM };
    try { measureLayer.setPointerCapture(e.pointerId); } catch (error) { /* already lifted */ }
    drawMeasureDrag(measureDrag);
  });
  measureLayer.addEventListener("pointermove", function (e) {
    if (!measureDrag || e.pointerId !== measureDrag.id) { return; }
    measureDrag.end = layerPoint(e);
    measureDrag.endMM = mmAt(measureDrag.end) || measureDrag.endMM;
    drawMeasureDrag(measureDrag);
  });
  measureLayer.addEventListener("pointerup", function (e) {
    if (!measureDrag || e.pointerId !== measureDrag.id) { return; }
    var drag = measureDrag;
    measureDrag = null;
    clearMeasureLayer();
    var distance = lengthMM(drag.startMM, drag.endMM);
    if (!nv || distance < MIN_MEASURE_MM) { return; }
    var dpr = nv.uiData.dpr || 1;
    nv.uiData.dragStart[0] = drag.start[0] * dpr; // NiiVue finds the slice under the start of a drag
    nv.uiData.dragStart[1] = drag.start[1] * dpr;
    var info = nv.getCurrentSliceInfo();
    var measurement = { startMM: drag.startMM, endMM: drag.endMM, distance: Math.round(distance * 10) / 10,
                        sliceType: info.sliceType, slicePosition: info.slicePosition, sliceIndex: info.sliceIndex };
    measurements.push(measurement);
    applyMeasurements();
    post({ type: "measured", measurement: measurement });
  });
  measureLayer.addEventListener("pointercancel", function () { measureDrag = null; clearMeasureLayer(); });

  // ---- Pins -----------------------------------------------------------------------------------------------------
  // Numbered markers over the canvas, placed again after every NiiVue draw (turning, zooming, changing slice).

  // Where a pin goes on screen (CSS pixels), or null if it isn't on the view showing.
  function pinPosition(pin) {
    if (!nv || renderer !== "meshes") { return null; }
    var rect = glCanvas.getBoundingClientRect();
    if (view === "3d") {
      var m = nv.calculateMvpMatrix(null, [0, 0, glCanvas.width, glCanvas.height],
        nv.scene.renderAzimuth, nv.scene.renderElevation)[0];
      var p = pin.mm, clip = [0, 1, 2, 3].map(function (r) { return m[r] * p[0] + m[4 + r] * p[1] + m[8 + r] * p[2] + m[12 + r]; });
      if (clip[3] <= 0) { return null; }
      return [(clip[0] / clip[3] + 1) / 2 * rect.width, (1 - clip[1] / clip[3]) / 2 * rect.height];
    }
    if (nv.volumes.length === 0 || AXIS[view] === undefined) { return null; } // not in "all"'s small tiles
    var frac = Array.from(nv.mm2frac(pin.mm)), axis = AXIS[view];
    var dims = nv.volumes[0].dimsRAS || [3, 1, 1, 1];
    if (Math.abs(frac[axis] - nv.scene.crosshairPos[axis]) * (dims[axis + 1] || 1) > 1) { return null; } // > 1 voxel off
    frac[axis] = nv.scene.crosshairPos[axis];
    var at = nv.frac2canvasPos(frac);
    if (!at) { return null; }
    var dpr = nv.uiData.dpr || 1;
    return [at[0] / dpr, at[1] / dpr];
  }

  function layoutPins() {
    pinsQueued = false;
    var keep = {};
    pins.forEach(function (pin) {
      keep[pin.id] = true;
      var element = pinElements[pin.id];
      if (!element) {
        element = document.createElement("button");
        element.className = "pin";
        element.addEventListener("click", function () { post({ type: "pinTapped", id: pin.id }); });
        pinLayer.appendChild(element);
        pinElements[pin.id] = element;
      }
      if (!element.firstChild) { element.appendChild(document.createElement("span")); }
      element.firstChild.textContent = String(pin.number);
      element.setAttribute("aria-label", "Pin " + pin.number);
      var at = pinPosition(pin);
      element.style.display = at ? "block" : "none";
      if (at) { element.style.transform = "translate(" + (at[0] - 22) + "px," + (at[1] - 22) + "px)"; }
    });
    Object.keys(pinElements).forEach(function (id) {
      if (!keep[id]) { pinElements[id].remove(); delete pinElements[id]; }
    });
  }

  function schedulePins() {
    if (pinsQueued) { return; }
    pinsQueued = true;
    requestAnimationFrame(layoutPins);
  }

  // ---- Tapping a structure ---------------------------------------------------------------------------------------

  // 4 x 4 matrix inverse, column-major (gl-matrix layout, as NiiVue uses).
  function invert(m) {
    var a00 = m[0], a01 = m[1], a02 = m[2], a03 = m[3], a10 = m[4], a11 = m[5], a12 = m[6], a13 = m[7];
    var a20 = m[8], a21 = m[9], a22 = m[10], a23 = m[11], a30 = m[12], a31 = m[13], a32 = m[14], a33 = m[15];
    var b00 = a00 * a11 - a01 * a10, b01 = a00 * a12 - a02 * a10, b02 = a00 * a13 - a03 * a10;
    var b03 = a01 * a12 - a02 * a11, b04 = a01 * a13 - a03 * a11, b05 = a02 * a13 - a03 * a12;
    var b06 = a20 * a31 - a21 * a30, b07 = a20 * a32 - a22 * a30, b08 = a20 * a33 - a23 * a30;
    var b09 = a21 * a32 - a22 * a31, b10 = a21 * a33 - a23 * a31, b11 = a22 * a33 - a23 * a32;
    var det = b00 * b11 - b01 * b10 + b02 * b09 + b03 * b08 - b04 * b07 + b05 * b06;
    if (!det) { return null; }
    det = 1 / det;
    return [
      (a11 * b11 - a12 * b10 + a13 * b09) * det, (a02 * b10 - a01 * b11 - a03 * b09) * det,
      (a31 * b05 - a32 * b04 + a33 * b03) * det, (a22 * b04 - a21 * b05 - a23 * b03) * det,
      (a12 * b08 - a10 * b11 - a13 * b07) * det, (a00 * b11 - a02 * b08 + a03 * b07) * det,
      (a32 * b02 - a30 * b05 - a33 * b01) * det, (a20 * b05 - a22 * b02 + a23 * b01) * det,
      (a10 * b10 - a11 * b08 + a13 * b06) * det, (a01 * b08 - a00 * b10 - a03 * b06) * det,
      (a30 * b04 - a31 * b02 + a33 * b00) * det, (a21 * b02 - a20 * b04 - a23 * b00) * det,
      (a11 * b07 - a10 * b09 - a12 * b06) * det, (a00 * b09 - a01 * b07 + a02 * b06) * det,
      (a31 * b01 - a30 * b03 - a32 * b00) * det, (a20 * b03 - a21 * b01 + a22 * b00) * det
    ];
  }

  // The line through the scene under (x, y) in CSS pixels, in millimetres: from the near plane to the far plane.
  // Uses NiiVue's own camera matrix, so it matches what is drawn.
  function rayAt(x, y) {
    var rect = glCanvas.getBoundingClientRect();
    var mvp = nv.calculateMvpMatrix(null, [0, 0, glCanvas.width, glCanvas.height],
      nv.scene.renderAzimuth, nv.scene.renderElevation)[0];
    var inverse = invert(mvp);
    if (!inverse) { return null; }
    var nx = 2 * (x - rect.left) / (rect.width || 1) - 1, ny = 1 - 2 * (y - rect.top) / (rect.height || 1);
    function at(nz) {
      var m = inverse, v = [nx, ny, nz, 1];
      var p = [0, 1, 2, 3].map(function (r) { return m[r] * v[0] + m[4 + r] * v[1] + m[8 + r] * v[2] + m[12 + r] * v[3]; });
      return [p[0] / p[3], p[1] / p[3], p[2] / p[3]];
    }
    var near = at(-1), far = at(1);
    return { origin: near, direction: [far[0] - near[0], far[1] - near[1], far[2] - near[2]] };
  }

  // The front-most visible structure the line hits (Moller-Trumbore on every triangle), or null. Structures faded
  // below half opacity are tapped through, so a lesion can be picked inside a faded organ; they only count when
  // nothing more solid is under the finger.
  function structureAt(x, y) {
    var ray = rayAt(x, y);
    if (!ray) { return null; }
    var o = ray.origin, d = ray.direction;
    var solid = { id: null, t: Infinity }, faded = { id: null, t: Infinity };
    Object.keys(structures).forEach(function (id) {
      var mesh = structures[id].mesh;
      if (!mesh.visible) { return; }
      var best = mesh.opacity >= 0.5 ? solid : faded;
      var pts = mesh.pts, tris = mesh.tris;
      for (var i = 0; i < tris.length; i += 3) {
        var a = tris[i] * 3, b = tris[i + 1] * 3, c = tris[i + 2] * 3;
        var e1x = pts[b] - pts[a], e1y = pts[b + 1] - pts[a + 1], e1z = pts[b + 2] - pts[a + 2];
        var e2x = pts[c] - pts[a], e2y = pts[c + 1] - pts[a + 1], e2z = pts[c + 2] - pts[a + 2];
        var px = d[1] * e2z - d[2] * e2y, py = d[2] * e2x - d[0] * e2z, pz = d[0] * e2y - d[1] * e2x;
        var det = e1x * px + e1y * py + e1z * pz;
        if (Math.abs(det) < 1e-12) { continue; }
        var inv = 1 / det;
        var tx = o[0] - pts[a], ty = o[1] - pts[a + 1], tz = o[2] - pts[a + 2];
        var u = (tx * px + ty * py + tz * pz) * inv;
        if (u < 0 || u > 1) { continue; }
        var qx = ty * e1z - tz * e1y, qy = tz * e1x - tx * e1z, qz = tx * e1y - ty * e1x;
        var v = (d[0] * qx + d[1] * qy + d[2] * qz) * inv;
        if (v < 0 || u + v > 1) { continue; }
        var t = (e2x * qx + e2y * qy + e2z * qz) * inv;
        if (t > 0 && t < best.t) { best.t = t; best.id = id; }
      }
    });
    return solid.id || faded.id;
  }

  var press = null;
  glCanvas.addEventListener("pointerdown", function (e) {
    press = press ? { cancelled: true } : { x: e.clientX, y: e.clientY, time: Date.now(), id: e.pointerId };
  });
  glCanvas.addEventListener("pointermove", function (e) {
    if (press && !press.cancelled && e.pointerId === press.id
        && Math.hypot(e.clientX - press.x, e.clientY - press.y) > TAP_SLOP) {
      press.cancelled = true;
    }
  });
  glCanvas.addEventListener("pointerup", function (e) {
    var tap = press && !press.cancelled && e.pointerId === press.id && Date.now() - press.time < TAP_TIME;
    press = null;
    // In "all", a tap moves the crosshair instead (onLocationChange).
    if (tap && nv && renderer === "meshes" && view === "3d") { post({ type: "tap", id: structureAt(e.clientX, e.clientY) }); }
  });
  glCanvas.addEventListener("pointercancel", function () { press = null; });
  ["wheel", "touchmove", "touchend", "mouseup"].forEach(function (name) {
    glCanvas.addEventListener(name, function () { requestAnimationFrame(clampZoom); }, { passive: true });
  });

  // ---- Public API ------------------------------------------------------------------------------------------------

  window.HoloViewer = {
    loadCase: function (viewerCase) {
      var load = ++loadCount;
      viewerCase = viewerCase || { structures: [] };
      viewerCase.structures = viewerCase.structures || [];
      visible = {};
      (viewerCase.visible || viewerCase.structures.map(function (s) { return s.id; }))
        .forEach(function (id) { visible[id] = true; });
      opacity = { lesions: 1, organs: 1, vessels: 1, bones: 1, muscles: 1, nervousSystem: 1, other: 1 };
      structureOpacity = {};
      caseStructures = viewerCase.structures;
      highlighted = null;
      labelValues = {};
      measurements = [];
      pins = [];
      schedulePins();
      if (nv) { removeVolumes(); applyMeasurements(); }
      applyTool();

      var hasMeshes = !!viewerCase.mesh || viewerCase.structures.some(function (s) { return s.mesh; });
      if (!nv || !hasMeshes) {
        renderer = "none";
        if (nv) { while (nv.meshes.length > 0) { nv.removeMesh(nv.meshes[0]); } structures = {}; nv.drawScene(); }
        post({ type: "error", message: !nv ? "This phone can't show 3D pictures (WebGL 2 is not available)."
                                           : "This scan has no 3D model." });
        return;
      }
      renderer = "meshes";
      meshesReady = loadMeshes(viewerCase, load).then(function (current) {
        if (!current) { return; }
        applyView();
        window.HoloViewer.resetView();
        if (highlighted) { centreOn(highlighted); }
        post({ type: "loaded", id: viewerCase.id || null });
      }).catch(function (error) {
        if (load !== loadCount) { return; }
        renderer = "none";
        post({ type: "error", message: "Could not show the meshes: " + (error && error.message ? error.message : error) });
      });
    },
    setVisible: function (ids) {
      visible = {};
      (ids || []).forEach(function (id) { visible[id] = true; });
      if (renderer !== "meshes") { return; }
      applyMeshProperties();
      if (nv.volumes[1]) { applyLabelColours(); nv.updateGLVolume(); }
    },
    resetView: function () {
      if (renderer !== "meshes") { return; }
      nv.scene.pan2Dxyzmm = [0, 0, 0, 1];
      if (!showsMeshes()) { nv.drawScene(); return; }
      nv.scene.volScaleMultiplier = 1;
      nv.setRenderAzimuthElevation(DEFAULT_AZIMUTH, DEFAULT_ELEVATION);
    },
    loadSlices: function (slices) {
      var load = loadCount;
      var fail = function (error) {
        if (load !== loadCount) { return; }
        post({ type: "slicesError", message: "Could not show the CT: " + (error && error.message ? error.message : error) });
      };
      if (!nv || !slices || !slices.ct) { fail("this phone can't show it"); return; }
      var fileName = function (path) { return String(path).split("/").pop(); };
      meshesReady.then(function () {
        if (load !== loadCount) { return null; }
        removeVolumes();
        var list = [{ url: slices.ct, name: fileName(slices.ct), colormap: "gray", cal_min: ctWindow.min, cal_max: ctWindow.max }];
        if (slices.labels) { list.push({ url: slices.labels, name: fileName(slices.labels), colormap: "gray" }); }
        return nv.loadVolumes(list);
      }).then(function () {
        if (load !== loadCount || nv.volumes.length === 0) { return; }
        // Marked as a label map, NiiVue looks each id up exactly and leaves 0 clear. Otherwise it treats the ids as
        // brightness and the background picks up the first organ's colour (as the macOS client found).
        if (nv.volumes[1]) { nv.volumes[1].hdr.intent_code = 1002; } // NIFTI_INTENT_LABEL
        nv.volumes[0].cal_min = ctWindow.min; // NiiVue may set its own window while loading
        nv.volumes[0].cal_max = ctWindow.max;
        labelValues = slices.labelValues || {};
        applyLabelColours();
        nv.scene.crosshairPos = [0.5, 0.5, 0.5];
        applyView();
        applyMeasurements();
        applyTool();
        post({ type: "slicesLoaded", id: null });
        postSlice();
        if (highlighted) { centreOn(highlighted); } // highlighted before the CT arrived
      }).catch(fail);
    },
    setView: function (name) {
      view = name === "all" || AXIS[name] !== undefined ? name : "3d";
      applyView();
      schedulePins();
      applyTool();
      postSlice();
    },
    setSlicePosition: function (value) {
      if (!nv || AXIS[view] === undefined || nv.volumes.length === 0) { return; }
      nv.scene.crosshairPos[AXIS[view]] = clamp(Number(value), 0, 1);
      nv.drawScene();
      postSlice();
    },
    setTool: function (name) {
      tool = name === "measure" ? "measure" : "none";
      applyTool();
    },
    setPins: function (list) {
      pins = (list || []).filter(function (pin) { return pin && pin.id && pin.mm && pin.mm.length >= 3; });
      schedulePins();
    },
    goTo: function (mm) {
      if (!nv || nv.volumes.length === 0 || !mm) { return; }
      var frac = nv.mm2frac(mm);
      nv.scene.crosshairPos = [clamp(frac[0], 0, 1), clamp(frac[1], 0, 1), clamp(frac[2], 0, 1)];
      nv.drawScene();
      postSlice();
    },
    setMeasurements: function (list) {
      measurements = (list || []).filter(function (m) { return m && m.startMM && m.endMM; });
      applyMeasurements();
    },
    highlight: function (id) {
      highlighted = id && structureById(id) ? id : null; // may come before the meshes have loaded
      if (renderer !== "meshes") { return; }
      applyMeshProperties();
      if (nv.volumes[1]) { applyLabelColours(); nv.updateGLVolume(); }
      if (highlighted) { centreOn(highlighted); }
    },
    setOpacity: function (group, value) {
      if (group === "lesions") { return; } // lesions always stay fully visible
      opacity[group] = clamp(Number(value), 0, 1);
      // A group's slider sets every structure in it.
      caseStructures.forEach(function (s) { if (s.group === group) { delete structureOpacity[s.id]; } });
      if (renderer === "meshes") { applyMeshProperties(); }
    },
    setStructureOpacity: function (id, value) {
      var structure = structureById(id);
      if (!structure || structure.group === "lesions") { return; }
      if (value == null) { delete structureOpacity[id]; } else { structureOpacity[id] = clamp(Number(value), 0, 1); }
      if (renderer === "meshes") { applyMeshProperties(); }
    },
    setWindow: function (min, max) {
      min = Number(min); max = Number(max);
      if (!isFinite(min) || !isFinite(max) || max <= min) { min = DEFAULT_WINDOW.min; max = DEFAULT_WINDOW.max; }
      ctWindow = { min: min, max: max };
      applyWindow();
    },
    setLabelOpacity: function (value) {
      labelOpacity = value == null ? DEFAULT_LABEL_OPACITY : clamp(Number(value), 0, 1);
      if (nv && nv.volumes[1] && view !== "3d") { nv.volumes[1].opacity = labelOpacity; nv.updateGLVolume(); }
    },
    setCamera: function (side) {
      var angles = CAMERA[side];
      if (!angles || renderer !== "meshes") { return; }
      nv.setRenderAzimuthElevation(angles[0], angles[1]);
    }
  };

  // ---- Start -----------------------------------------------------------------------------------------------------

  async function start() {
    try {
      if (!window.niivue) { throw new Error("NiiVue is missing"); }
      var instance = new window.niivue.Niivue({
        backColor: [0, 0, 0, 0], // transparent: the app draws the dark viewer background behind the page
        show3Dcrosshair: false,
        isColorbar: false,
        isOrientCube: false,
        loadingText: "",
        dragAndDropEnabled: false,
        // Measurements in yellow with white text, apart from the red crosshair.
        measureLineColor: [1, 0.8, 0.2, 1],
        rulerColor: [1, 0.8, 0.2, 1],
        rulerWidth: 3,
        measureTextColor: [1, 1, 1, 1],
        // "all": the three slices and 3D in a 2 x 2 grid, with a small gap; meshes aren't drawn over the slices.
        multiplanarShowRender: window.niivue.SHOW_RENDER ? window.niivue.SHOW_RENDER.ALWAYS : 1,
        multiplanarLayout: window.niivue.MULTIPLANAR_TYPE ? window.niivue.MULTIPLANAR_TYPE.GRID : 2,
        multiplanarPadPixels: 8,
        meshThicknessOn2D: 0
      });
      await instance.attachTo("gl");
      // Pins follow everything NiiVue draws: wrap its draw to place them again afterwards.
      var draw = instance.drawScene;
      instance.drawScene = function () { var result = draw.apply(instance, arguments); schedulePins(); return result; };
      // The CT is never shown in 3D. NiiVue would still ray-cast it on every frame when transparent, and in "all" it
      // can't be made clear in the 3D tile only, so its volume rendering is skipped whenever meshes are showing.
      var drawImage3D = instance.drawImage3D;
      instance.drawImage3D = function () {
        if (renderer === "meshes" && showsMeshes()) { return; }
        return drawImage3D.apply(instance, arguments);
      };
      instance.setSliceType(instance.sliceTypeRender);
      // Touching a 2D view moves the crosshair there: report the slice, and name the structure under it.
      instance.onLocationChange = function () {
        if (view === "3d" || instance.volumes.length === 0) { return; }
        postSlice();
        post({ type: "tap", id: structureAtCrosshair() });
      };
      glCanvas.addEventListener("webglcontextlost", function (e) {
        // The GPU was reset or ran out of memory.
        e.preventDefault();
        nv = null;
        post({ type: "error", message: "The 3D view stopped (WebGL context lost)." });
      });
      nv = instance;
    } catch (error) {
      nv = null;
      glCanvas.style.display = "none";
      post({ type: "error", message: "NiiVue could not start: " + (error && error.message ? error.message : error) });
    }
    post({ type: "ready" });
  }

  start();
})();
