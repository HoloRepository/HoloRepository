// Bridge between the HoloRepository Windows client and NiiVue.
// The app calls window.holo.* through WebView2 and receives "ready" / "loaded" / "error:..." messages back.
// The view follows the server's own viewer (src/server/src/holo/viewer.py): a "3D mesh" mode showing only the organ
// surfaces, a "Slices" mode showing the scan with the organ labels, opacity sliders for both, the organ name under
// the cursor, and the same soft mesh lighting.
(async () => {
  const post = (m) => window.chrome && window.chrome.webview && window.chrome.webview.postMessage(m);
  try {
    const nv = new niivue.Niivue({
      backColor: [0.055, 0.067, 0.086, 1],
      show3Dcrosshair: false,
      isColorbar: false,
      loadingText: '',
      // Slices mode shows the three planes only, without a 3D tile (the 3D mesh mode is the 3D view).
      ...(niivue.SHOW_RENDER ? { multiplanarShowRender: niivue.SHOW_RENDER.NEVER } : {})
    });
    await nv.attachTo('gl');
    nv.setSliceType(nv.sliceTypeRender);

    // NiiVue 0.69 ray-casts every loaded volume in the 3D view even at opacity 0. In 3D mesh mode the scan is hidden,
    // so that pass is skipped (as the server's viewer does); it is put back for a scan shown without organs.
    const skipVolumePass = () => {};

    // Softer than NiiVue's default Phong: a wrapped key light from above and in front, a weak cool fill from below,
    // sky/ground ambient so nothing goes black, a small sheen, and slightly darker silhouettes so overlapping organs
    // read apart. The same shader as the server's viewer.
    const softShader = nv.setCustomMeshShader(`#version 300 es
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
}`, 'Soft');

    // The loaded scene and the view settings, which stay as they are when a new scene is loaded.
    let scene = null;
    let labelColours = null;
    let meshLabels = new Map(); // mesh name → label id
    let hidden = new Set();
    let mode = '3d'; // '3d' (organ surfaces) or 'slices' (scan with labels)
    let labelOpacity = 0.5;
    let meshOpacity = 1;

    const hover = document.getElementById('hover');
    nv.onLocationChange = (data) => {
      if (mode !== 'slices') { hover.textContent = ''; return; }
      const id = Math.round(data.values?.[1]?.value ?? 0);
      const name = id && labelColours ? labelColours.labels[id] : '';
      hover.textContent = `${data.string}${id ? ` · ${name || `label ${id}`}` : ''}`;
    };

    const setScanWindow = (min, max) => {
      if (nv.volumes.length === 0) return;
      nv.volumes[0].cal_min = min;
      nv.volumes[0].cal_max = max;
    };

    // Organ labels: the app's colours, with hidden organs and the background transparent.
    const applyLabelColours = () => {
      if (!labelColours || nv.volumes.length < 2) return;
      const c = labelColours;
      const alpha = c.a.map((a, i) => (hidden.has(i) ? 0 : a));
      nv.volumes[1].setColormapLabel({ R: c.r, G: c.g, B: c.b, A: alpha, I: c.i, labels: c.labels });
    };

    const applyView = () => {
      const slices = mode === 'slices';
      // Any organ surface left to show (with every organ hidden, 3D shows the scan instead).
      const surfaces = nv.meshes.some((m) => !hidden.has(meshLabels.get(m.name)));
      // 3D with organ surfaces: the surfaces only. 3D without them: the scan rendered in its 3D window.
      if (!slices && surfaces) nv.drawImage3D = skipVolumePass;
      else delete nv.drawImage3D;
      if (nv.volumes.length > 0) {
        if (slices) setScanWindow(scene.sliceCalMin ?? scene.calMin, scene.sliceCalMax ?? scene.calMax);
        else setScanWindow(scene.calMin, scene.calMax);
        nv.volumes[0].opacity = slices || !surfaces ? 1 : 0;
      }
      if (nv.volumes.length > 1) {
        applyLabelColours();
        // Never drawn in 3D: NiiVue 0.69 draws a label overlay over a mostly transparent scan as a solid block.
        nv.volumes[1].opacity = slices ? labelOpacity : 0;
      }
      for (const mesh of nv.meshes) {
        const label = meshLabels.get(mesh.name);
        mesh.visible = !slices && (label === undefined || !hidden.has(label));
        mesh.opacity = meshOpacity;
      }
      if (nv.volumes.length > 0) nv.updateGLVolume();
      nv.setSliceType(slices ? nv.sliceTypeMultiplanar : nv.sliceTypeRender);
      if (!slices) hover.textContent = '';
      nv.drawScene();
    };

    window.holo = {
      // scene: NiiVueSceneDescription serialised by the app; folder: URL prefix of the scene's files.
      async load(newScene, folder) {
        try {
          // Meshes first, with no volume loaded: NiiVue re-uploads the whole volume to the GPU for every mesh it
          // adds, so with the scan already loaded 70 organ meshes took over a minute instead of a few seconds.
          while (nv.meshes.length > 0) nv.removeMesh(nv.meshes[0]);
          while (nv.volumes.length > 0) nv.removeVolume(nv.volumes[0]);
          scene = newScene;
          meshLabels = new Map(scene.meshes.map((m) => [m.url, m.label]));
          if (scene.meshes.length > 0) {
            await nv.loadMeshes(scene.meshes.map((m) => ({
              // NiiVue infers the file format from the name, so use the file name (e.g. mesh-1.mz3).
              url: folder + m.url, name: m.url, rgba255: m.rgba255, opacity: m.rgba255[3] / 255
            })));
            for (const mesh of nv.meshes) nv.setMeshShader(mesh.id, softShader);
          }
          const volumes = [];
          if (scene.volumeUrl) volumes.push({ url: folder + scene.volumeUrl, colormap: 'gray', cal_min: scene.calMin, cal_max: scene.calMax });
          if (scene.volumeUrl && scene.labelsUrl) volumes.push({ url: folder + scene.labelsUrl, colormap: 'gray', opacity: 0 });
          if (volumes.length > 0) await nv.loadVolumes(volumes);
          labelColours = scene.labelsUrl && scene.labelColours ? scene.labelColours : null;
          hidden = new Set(scene.hiddenLabels || []);
          if (mode === 'slices' && nv.volumes.length === 0) mode = '3d';
          applyView();
          post('loaded');
        } catch (e) {
          post('error:' + (e && e.message ? e.message : e));
        }
      },
      // Shows every organ except these label ids, as surfaces and on the slices.
      setHidden(labels) {
        hidden = new Set(labels);
        applyView();
      },
      // '3d' (organ surfaces) or 'slices' (the scan with the organ labels).
      setMode(newMode) {
        mode = newMode === 'slices' ? 'slices' : '3d';
        if (scene) applyView();
      },
      setLabelOpacity(value) {
        labelOpacity = value;
        if (mode === 'slices' && nv.volumes.length > 1) {
          nv.volumes[1].opacity = value;
          nv.updateGLVolume();
        }
      },
      setMeshOpacity(value) {
        meshOpacity = value;
        if (mode === '3d') {
          for (const mesh of nv.meshes) mesh.opacity = value;
          nv.drawScene();
        }
      },
      setWindow(min, max) {
        if (!scene) return;
        scene.sliceCalMin = min;
        scene.sliceCalMax = max;
        if (mode === 'slices') {
          setScanWindow(min, max);
          nv.updateGLVolume();
        }
      },
      // Frames per second while turning the view on every screen refresh (for checking rotation stays smooth).
      fps(seconds = 3) {
        return new Promise((resolve) => {
          let frames = 0;
          const start = performance.now();
          const step = () => {
            nv.scene.renderAzimuth += 2;
            nv.drawScene();
            frames++;
            if (performance.now() - start < seconds * 1000) requestAnimationFrame(step);
            else resolve(frames / ((performance.now() - start) / 1000));
          };
          requestAnimationFrame(step);
        });
      }
    };
    post('ready');
  } catch (e) {
    post('error:' + (e && e.message ? e.message : e));
  }
})();
