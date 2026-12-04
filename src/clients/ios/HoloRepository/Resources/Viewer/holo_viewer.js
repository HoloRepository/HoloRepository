// HoloRepository viewer for the mobile apps: NiiVue draws surface meshes (.mz3), such as the HoloRepository
// server's. Cases without meshes, and devices where NiiVue can't start (no WebGL 2), use the placeholder viewer
// (holo_viewer_placeholder.js), so the apps' calls work the same either way.
//
// App -> page:  HoloViewer.loadCase(case), HoloViewer.setVisible(ids), HoloViewer.resetView(),
//               HoloViewer.setOpacity(group, value)
// Page -> app:  {type: "ready"}                      once, when the page can take calls
//               {type: "tap", id}                     id is null when tapping empty space
//               {type: "loaded", id, renderer}        after each loadCase; renderer is "meshes" or "placeholder"
//               {type: "error", message}              a case's meshes could not be shown
//
// case = { id, region, structures: [{ id, name, group, colorHex, volumeML, mesh? }], visible: [ids], mesh? }
//   case.mesh:      one whole mesh, e.g. the server's coloured mesh with every organ in it, drawn in its own colours.
//                   It isn't a structure, so it can't be hidden, faded or tapped on its own.
//   structure.mesh: that structure's own mesh, for when meshes come one per organ: shown, hidden, faded and tapped.
//   Mesh paths are relative to this page, e.g. "server/<name>.mz3"; the app serves them. Meshes are in RAS mm.
(function () {
  "use strict";

  // Front view, turned a little to show depth. NiiVue's azimuth 180 looks at the patient's front.
  var DEFAULT_AZIMUTH = 200, DEFAULT_ELEVATION = 10;
  var MIN_ZOOM = 0.6, MAX_ZOOM = 3.0;
  // A tap counts when the finger moves less than this (CSS pixels) and lifts within this time (ms).
  var TAP_SLOP = 8, TAP_TIME = 500;

  var glCanvas = document.getElementById("gl");
  var nv = null; // null until NiiVue starts, and if it can't
  var renderer = "placeholder";
  var loadCount = 0;
  var structures = {}; // structure id -> { structure, mesh }
  var visible = {};
  var opacity = { lesions: 1, organs: 1, vessels: 1, bones: 1, muscles: 1 };

  function post(message) {
    try { window.webkit.messageHandlers.holoViewer.postMessage(message); } catch (e) { /* not in the app */ }
  }

  function clamp(value, min, max) { return Math.min(max, Math.max(min, value)); }

  function rgba255(hex, alpha) {
    var value = parseInt(String(hex || "#888888").replace("#", ""), 16);
    return [(value >> 16) & 255, (value >> 8) & 255, value & 255, Math.round(alpha * 255)];
  }

  function opacityFor(structure) {
    return structure.group === "lesions" ? 1 : clamp(opacity[structure.group] == null ? 1 : opacity[structure.group], 0, 1);
  }

  function usePlaceholder(viewerCase) {
    renderer = "placeholder";
    glCanvas.style.display = "none";
    window.HoloPlaceholder.show(true);
    window.HoloPlaceholder.loadCase(viewerCase);
    Object.keys(opacity).forEach(function (group) { window.HoloPlaceholder.setOpacity(group, opacity[group]); });
  }

  // ---- Meshes ---------------------------------------------------------------------------------------------------

  function applyMeshProperties() {
    Object.keys(structures).forEach(function (id) {
      var entry = structures[id];
      var alpha = opacityFor(entry.structure);
      entry.mesh.visible = !!visible[id] && alpha > 0.01;
      entry.mesh.opacity = alpha;
    });
    nv.drawScene(); // visibility and opacity are read when drawing; nothing is uploaded again
  }

  async function loadMeshes(viewerCase, load) {
    while (nv.meshes.length > 0) { nv.removeMesh(nv.meshes[0]); }
    structures = {};
    // NiiVue reads the format from the name, so each mesh is named after its file.
    var fileName = function (path) { return String(path).split("/").pop(); };
    var withMeshes = viewerCase.structures.filter(function (s) { return s.mesh; });
    var list = withMeshes.map(function (s) {
      return { url: s.mesh, name: fileName(s.mesh), rgba255: rgba255(s.colorHex, 1) };
    });
    if (viewerCase.mesh) {
      // White, so the mesh's own per-vertex colours show unchanged.
      list.push({ url: viewerCase.mesh, name: fileName(viewerCase.mesh), rgba255: [255, 255, 255, 255] });
    }
    await nv.loadMeshes(list);
    if (load !== loadCount) { return false; } // a newer case was loaded meanwhile
    var byName = {};
    withMeshes.forEach(function (s) { byName[fileName(s.mesh)] = s; });
    nv.meshes.forEach(function (mesh) {
      var structure = byName[mesh.name];
      if (structure) { structures[structure.id] = { structure: structure, mesh: mesh }; }
    });
    return true;
  }

  function clampZoom() {
    if (!nv || renderer !== "meshes") { return; }
    var zoom = nv.scene.volScaleMultiplier;
    if (zoom < MIN_ZOOM || zoom > MAX_ZOOM) {
      nv.scene.volScaleMultiplier = clamp(zoom, MIN_ZOOM, MAX_ZOOM);
      nv.drawScene();
    }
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
    if (tap && nv && renderer === "meshes") { post({ type: "tap", id: structureAt(e.clientX, e.clientY) }); }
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
      opacity = { lesions: 1, organs: 1, vessels: 1, bones: 1, muscles: 1 };

      var hasMeshes = !!viewerCase.mesh || viewerCase.structures.some(function (s) { return s.mesh; });
      if (!nv && viewerCase.mesh) {
        post({ type: "error", message: "This phone can't show 3D meshes (WebGL 2 is not available)." });
      }
      if (!nv || !hasMeshes) {
        usePlaceholder(viewerCase);
        post({ type: "loaded", id: viewerCase.id || null, renderer: "placeholder" });
        return;
      }
      renderer = "meshes";
      window.HoloPlaceholder.show(false);
      glCanvas.style.display = "block";
      loadMeshes(viewerCase, load).then(function (current) {
        if (!current) { return; }
        applyMeshProperties();
        window.HoloViewer.resetView();
        post({ type: "loaded", id: viewerCase.id || null, renderer: "meshes" });
      }).catch(function (error) {
        if (load !== loadCount) { return; }
        post({ type: "error", message: "Could not show the meshes: " + (error && error.message ? error.message : error) });
        usePlaceholder(viewerCase);
        post({ type: "loaded", id: viewerCase.id || null, renderer: "placeholder" });
      });
    },
    setVisible: function (ids) {
      visible = {};
      (ids || []).forEach(function (id) { visible[id] = true; });
      if (renderer === "meshes") { applyMeshProperties(); } else { window.HoloPlaceholder.setVisible(ids); }
    },
    resetView: function () {
      if (renderer !== "meshes") { window.HoloPlaceholder.resetView(); return; }
      nv.scene.volScaleMultiplier = 1;
      nv.scene.pan2Dxyzmm = [0, 0, 0, 1];
      nv.setRenderAzimuthElevation(DEFAULT_AZIMUTH, DEFAULT_ELEVATION);
    },
    setOpacity: function (group, value) {
      if (group === "lesions") { return; } // lesions always stay fully visible
      opacity[group] = clamp(Number(value), 0, 1);
      if (renderer === "meshes") { applyMeshProperties(); } else { window.HoloPlaceholder.setOpacity(group, value); }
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
        dragAndDropEnabled: false
      });
      await instance.attachTo("gl");
      instance.setSliceType(instance.sliceTypeRender);
      glCanvas.addEventListener("webglcontextlost", function (e) {
        // The GPU was reset or ran out of memory: carry on with the placeholder.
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
