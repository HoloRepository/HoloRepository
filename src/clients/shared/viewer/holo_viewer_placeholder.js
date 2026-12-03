// Fallback viewer for cases without meshes (and for devices without WebGL 2): draws each structure as a shaded
// sphere or tube at a rough anatomical position, sized by volume. Self-contained, no libraries.
// holo_viewer.js decides which viewer a case uses; this file only defines window.HoloPlaceholder.
(function () {
  "use strict";

  var MIN_ZOOM = 0.6, MAX_ZOOM = 3.0;
  var DEFAULT_VIEW = { yaw: 0.35, pitch: -0.12, zoom: 1.0 };
  var CAMERA_DISTANCE = 3.0;

  // Rough positions (x right, y up, z away from the viewer), in units of about half a torso,
  // per body region and keyed by NV-Segment-CT label name (the structure id).
  // A point is a sphere; {from, to} is a tube. Unknown ids are placed on a ring.
  var LAYOUT = {
    abdomen: {
      "liver":                        [-0.45, 0.45, 0.0],
      "spleen":                       [0.55, 0.40, 0.25],
      "pancreas":                     [0.10, 0.15, 0.10],
      "right kidney":                 [-0.40, -0.05, 0.45],
      "left kidney":                  [0.40, 0.00, 0.45],
      "kidney mass":                  [-0.52, -0.20, 0.38],
      "aorta":                        { from: [0.06, 0.60, 0.35], to: [0.06, -0.60, 0.35] },
      "inferior vena cava":           { from: [-0.12, 0.60, 0.30], to: [-0.12, -0.60, 0.30] },
      "portal vein and splenic vein": { from: [-0.25, 0.25, 0.10], to: [0.45, 0.30, 0.20] },
      "vertebrae L1":                 [0.0, 0.05, 0.62],
      "vertebrae L2":                 [0.0, -0.25, 0.62],
      "right rib 12":                 { from: [-0.20, 0.25, 0.65], to: [-0.60, 0.05, 0.45] },
      "right iliopsoas":              { from: [-0.15, -0.10, 0.50], to: [-0.25, -0.85, 0.30] },
      "left iliopsoas":               { from: [0.15, -0.10, 0.50], to: [0.25, -0.85, 0.30] }
    },
    chest: {
      "right lung upper lobe":  [-0.42, 0.40, 0.05],
      "right lung middle lobe": [-0.45, 0.02, -0.12],
      "right lung lower lobe":  [-0.45, -0.18, 0.25],
      "left lung upper lobe":   [0.42, 0.35, 0.05],
      "left lung lower lobe":   [0.45, -0.12, 0.25],
      "lung tumor":             [0.40, 0.55, -0.05],
      "heart":                  [0.12, -0.15, -0.10],
      "spleen":                 [0.45, -0.72, 0.25],
      "aorta":                  { from: [0.05, 0.45, 0.15], to: [0.08, -0.75, 0.40] },
      "pulmonary vein":         { from: [0.05, -0.05, 0.00], to: [0.32, 0.10, 0.10] },
      "sternum":                { from: [0.0, 0.45, -0.45], to: [0.0, -0.35, -0.50] },
      "vertebrae T5":           [0.0, 0.15, 0.60],
      "vertebrae T9":           [0.0, -0.35, 0.62],
      "vertebrae T10":          [0.0, -0.55, 0.62],
      "left rib 8":             { from: [0.15, -0.22, 0.70], to: [0.98, -0.40, -0.10] },
      "left rib 9":             { from: [0.15, -0.38, 0.70], to: [1.00, -0.56, -0.05] },
      "left rib 10":            { from: [0.15, -0.54, 0.68], to: [0.98, -0.72, 0.00] },
      "left rib 11":            { from: [0.15, -0.70, 0.66], to: [0.88, -0.88, 0.20] },
      "left autochthon":        { from: [0.12, 0.10, 0.75], to: [0.12, -0.85, 0.75] }
    }
  };

  var canvas = document.getElementById("placeholder");
  var ctx = canvas.getContext("2d");
  var state = {
    structures: [], region: null, center: [0, 0, 0], visible: {}, selectedId: null,
    opacity: { lesions: 1, organs: 1, vessels: 1, bones: 1, muscles: 1 },
    yaw: DEFAULT_VIEW.yaw, pitch: DEFAULT_VIEW.pitch, zoom: DEFAULT_VIEW.zoom
  };
  var projected = []; // last frame's drawn shapes, for tap hit-testing

  function post(message) {
    try { window.webkit.messageHandlers.holoViewer.postMessage(message); } catch (e) { /* not in the app */ }
  }

  function clamp(value, min, max) { return Math.min(max, Math.max(min, value)); }

  // Sphere radius from volume, so a 1.5 l liver is big and a 0.1 ml nodule is still tappable.
  function radiusFor(structure) {
    return 0.05 + 0.035 * Math.cbrt(Math.max(structure.volumeML || 0, 0.01));
  }

  function shapeFor(structure, index, count) {
    var regionLayout = LAYOUT[state.region] || {};
    var layout = regionLayout[structure.id] || LAYOUT.abdomen[structure.id] || LAYOUT.chest[structure.id];
    if (layout) { return layout; }
    var angle = index / Math.max(count, 1) * Math.PI * 2;
    return [Math.cos(angle) * 0.6, Math.sin(angle) * 0.6, 0];
  }

  // Middle of all the case's shapes, so a one-sided case (e.g. left ribs only) is still centred.
  // Uses every structure, not just visible ones, so hiding structures doesn't move the model.
  function caseCenter() {
    var points = [];
    state.structures.forEach(function (s, i) {
      var shape = shapeFor(s, i, state.structures.length);
      if (Array.isArray(shape)) { points.push(shape); } else { points.push(shape.from, shape.to); }
    });
    if (points.length === 0) { return [0, 0, 0]; }
    var min = [Infinity, Infinity, Infinity], max = [-Infinity, -Infinity, -Infinity];
    points.forEach(function (p) {
      for (var k = 0; k < 3; k++) { min[k] = Math.min(min[k], p[k]); max[k] = Math.max(max[k], p[k]); }
    });
    return [(min[0] + max[0]) / 2, (min[1] + max[1]) / 2, (min[2] + max[2]) / 2];
  }

  function rotate(point) {
    point = [point[0] - state.center[0], point[1] - state.center[1], point[2] - state.center[2]];
    var cy = Math.cos(state.yaw), sy = Math.sin(state.yaw);
    var cp = Math.cos(state.pitch), sp = Math.sin(state.pitch);
    var x = point[0] * cy + point[2] * sy;
    var z = -point[0] * sy + point[2] * cy;
    var y = point[1] * cp - z * sp;
    return [x, y, point[1] * sp + z * cp];
  }

  function project(point) {
    var r = rotate(point);
    var width = canvas.clientWidth, height = canvas.clientHeight;
    var scale = Math.min(width, height) * 0.38 * state.zoom;
    var f = CAMERA_DISTANCE / (CAMERA_DISTANCE + r[2]);
    return { x: width / 2 + r[0] * scale * f, y: height / 2 - r[1] * scale * f, z: r[2], f: f, scale: scale };
  }

  function rgb(hex) {
    var value = parseInt(String(hex || "#888888").replace("#", ""), 16);
    return [(value >> 16) & 255, (value >> 8) & 255, value & 255];
  }

  function rgba(c, alpha, lighten) {
    var k = lighten || 0;
    var mix = function (v) { return Math.round(k >= 0 ? v + (255 - v) * k : v * (1 + k)); };
    return "rgba(" + mix(c[0]) + "," + mix(c[1]) + "," + mix(c[2]) + "," + alpha + ")";
  }

  function draw() {
    var width = canvas.clientWidth, height = canvas.clientHeight;
    ctx.clearRect(0, 0, width, height);

    var count = state.structures.length;
    projected = state.structures
      .map(function (s, i) { return { s: s, shape: shapeFor(s, i, count) }; })
      .filter(function (item) { return state.visible[item.s.id]; })
      .map(function (item) {
        var r = radiusFor(item.s);
        if (Array.isArray(item.shape)) {
          var c = project(item.shape);
          return { s: item.s, kind: "sphere", c: c, r: r * c.scale * c.f, z: c.z };
        }
        var a = project(item.shape.from), b = project(item.shape.to);
        return { s: item.s, kind: "tube", a: a, b: b, w: r * a.scale * (a.f + b.f) * 0.3, z: (a.z + b.z) / 2 };
      })
      .sort(function (p, q) { return q.z - p.z; }); // far to near

    projected.forEach(function (p) {
      var color = rgb(p.s.colorHex);
      var alpha = p.s.group === "lesions" ? 1 : clamp(state.opacity[p.s.group] == null ? 1 : state.opacity[p.s.group], 0, 1);
      if (alpha <= 0.01) { return; }
      var selected = p.s.id === state.selectedId;

      if (p.kind === "sphere") {
        var g = ctx.createRadialGradient(p.c.x - p.r * 0.35, p.c.y - p.r * 0.35, p.r * 0.1, p.c.x, p.c.y, p.r);
        g.addColorStop(0, rgba(color, alpha, 0.45));
        g.addColorStop(0.7, rgba(color, alpha, 0));
        g.addColorStop(1, rgba(color, alpha, -0.45));
        ctx.beginPath();
        ctx.arc(p.c.x, p.c.y, p.r, 0, Math.PI * 2);
        ctx.fillStyle = g;
        ctx.fill();
        if (selected) { ctx.lineWidth = 3; ctx.strokeStyle = "rgba(255,255,255,0.9)"; ctx.stroke(); }
      } else {
        ctx.lineCap = "round";
        ctx.beginPath();
        ctx.moveTo(p.a.x, p.a.y);
        ctx.lineTo(p.b.x, p.b.y);
        if (selected) { ctx.lineWidth = p.w + 6; ctx.strokeStyle = "rgba(255,255,255,0.9)"; ctx.stroke(); }
        ctx.lineWidth = p.w;
        ctx.strokeStyle = rgba(color, alpha, 0);
        ctx.stroke();
        ctx.lineWidth = Math.max(p.w * 0.35, 1);
        ctx.strokeStyle = rgba(color, alpha * 0.8, 0.4);
        ctx.stroke();
      }
    });
  }

  function distanceToSegment(px, py, a, b) {
    var dx = b.x - a.x, dy = b.y - a.y;
    var t = clamp(((px - a.x) * dx + (py - a.y) * dy) / (dx * dx + dy * dy || 1), 0, 1);
    return Math.hypot(px - (a.x + t * dx), py - (a.y + t * dy));
  }

  // Front-most visible structure under the point, or null.
  function hitTest(x, y) {
    for (var i = projected.length - 1; i >= 0; i--) {
      var p = projected[i];
      var alpha = p.s.group === "lesions" ? 1 : state.opacity[p.s.group];
      if (alpha != null && alpha <= 0.01) { continue; }
      var slop = 6;
      var hit = p.kind === "sphere"
        ? Math.hypot(x - p.c.x, y - p.c.y) <= p.r + slop
        : distanceToSegment(x, y, p.a, p.b) <= p.w / 2 + slop;
      if (hit) { return p.s.id; }
    }
    return null;
  }

  function resize() {
    var ratio = window.devicePixelRatio || 1;
    canvas.width = Math.round(canvas.clientWidth * ratio);
    canvas.height = Math.round(canvas.clientHeight * ratio);
    ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
    draw();
  }

  // Gestures: one finger rotates, two fingers pinch-zoom, a short tap selects.
  var pointers = {};
  var gesture = null;

  function pointerList() { return Object.keys(pointers).map(function (k) { return pointers[k]; }); }

  canvas.addEventListener("pointerdown", function (e) {
    canvas.setPointerCapture(e.pointerId);
    pointers[e.pointerId] = { x: e.clientX, y: e.clientY };
    var list = pointerList();
    if (list.length === 1) {
      gesture = { type: "rotate", startX: e.clientX, startY: e.clientY, lastX: e.clientX, lastY: e.clientY, moved: 0 };
    } else if (list.length === 2) {
      gesture = { type: "pinch", startDistance: Math.hypot(list[0].x - list[1].x, list[0].y - list[1].y), startZoom: state.zoom, moved: 99 };
    }
  });

  canvas.addEventListener("pointermove", function (e) {
    if (!pointers[e.pointerId] || !gesture) { return; }
    pointers[e.pointerId] = { x: e.clientX, y: e.clientY };
    if (gesture.type === "rotate") {
      var dx = e.clientX - gesture.lastX, dy = e.clientY - gesture.lastY;
      gesture.lastX = e.clientX; gesture.lastY = e.clientY;
      gesture.moved = Math.max(gesture.moved, Math.hypot(e.clientX - gesture.startX, e.clientY - gesture.startY));
      state.yaw += dx * 0.01;
      state.pitch = clamp(state.pitch + dy * 0.01, -1.2, 1.2);
      draw();
    } else if (gesture.type === "pinch") {
      var list = pointerList();
      if (list.length < 2) { return; }
      var distance = Math.hypot(list[0].x - list[1].x, list[0].y - list[1].y);
      state.zoom = clamp(gesture.startZoom * distance / (gesture.startDistance || 1), MIN_ZOOM, MAX_ZOOM);
      draw();
    }
  });

  function endPointer(e) {
    if (!pointers[e.pointerId]) { return; }
    delete pointers[e.pointerId];
    if (gesture && gesture.type === "rotate" && gesture.moved < 8 && e.type === "pointerup") {
      state.selectedId = hitTest(e.clientX, e.clientY);
      post({ type: "tap", id: state.selectedId });
      draw();
    }
    if (pointerList().length === 0) { gesture = null; }
  }
  canvas.addEventListener("pointerup", endPointer);
  canvas.addEventListener("pointercancel", endPointer);

  canvas.addEventListener("wheel", function (e) {
    e.preventDefault();
    state.zoom = clamp(state.zoom * Math.exp(-e.deltaY * 0.002), MIN_ZOOM, MAX_ZOOM);
    draw();
  }, { passive: false });

  window.addEventListener("resize", resize);

  // Same calls as HoloViewer; holo_viewer.js forwards to these when a case has no meshes.
  window.HoloPlaceholder = {
    show: function (on) {
      canvas.style.display = on ? "block" : "none";
      if (on) { resize(); }
    },
    loadCase: function (viewerCase) {
      state.structures = (viewerCase && viewerCase.structures) || [];
      state.region = (viewerCase && viewerCase.region) || null;
      state.center = caseCenter();
      var ids = (viewerCase && viewerCase.visible) || state.structures.map(function (s) { return s.id; });
      state.visible = {};
      ids.forEach(function (id) { state.visible[id] = true; });
      state.selectedId = null;
      state.opacity = { lesions: 1, organs: 1, vessels: 1, bones: 1, muscles: 1 };
      this.resetView();
    },
    setVisible: function (ids) {
      state.visible = {};
      (ids || []).forEach(function (id) { state.visible[id] = true; });
      if (state.selectedId && !state.visible[state.selectedId]) { state.selectedId = null; }
      draw();
    },
    resetView: function () {
      state.yaw = DEFAULT_VIEW.yaw; state.pitch = DEFAULT_VIEW.pitch; state.zoom = DEFAULT_VIEW.zoom;
      draw();
    },
    setOpacity: function (group, value) {
      if (group === "lesions") { return; } // lesions always stay fully visible
      state.opacity[group] = clamp(Number(value), 0, 1);
      draw();
    }
  };

})();
