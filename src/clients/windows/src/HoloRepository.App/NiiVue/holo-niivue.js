// Bridge between the HoloRepository Windows client and NiiVue.
// The app calls window.holo.* through WebView2 and receives "ready" / "loaded" / "error:..." messages back.
(async () => {
  const post = (m) => window.chrome && window.chrome.webview && window.chrome.webview.postMessage(m);
  try {
    const nv = new niivue.Niivue({
      backColor: [0.016, 0.039, 0.098, 1],
      show3Dcrosshair: false,
      isColorbar: false,
      loadingText: ''
    });
    await nv.attachTo('gl');
    nv.setSliceType(nv.sliceTypeRender);

    // The loaded scene's label colours and which label each mesh shows, so organs can be shown and hidden on the
    // GPU (mesh visibility and label transparency) without loading any file again.
    let labelColours = null;
    let meshLabels = new Map(); // mesh name → label id
    let hidden = new Set();

    const applyHidden = () => {
      for (const mesh of nv.meshes) {
        const label = meshLabels.get(mesh.name);
        mesh.visible = label === undefined || !hidden.has(label);
      }
      if (labelColours && nv.volumes.length > 1) {
        const c = labelColours;
        const alpha = c.a.map((a, i) => (hidden.has(i) ? 0 : a));
        nv.volumes[1].setColormapLabel({ R: c.r, G: c.g, B: c.b, A: alpha, I: c.i, labels: c.labels });
        nv.updateGLVolume();
      } else {
        nv.drawScene();
      }
    };

    window.holo = {
      // scene: NiiVueSceneDescription serialised by the app; folder: URL prefix of the scene's files.
      async load(scene, folder) {
        try {
          // Meshes first, with no volume loaded: NiiVue re-uploads the whole volume to the GPU for every mesh it
          // adds, so with the scan already loaded 70 organ meshes took over a minute instead of a few seconds.
          while (nv.meshes.length > 0) nv.removeMesh(nv.meshes[0]);
          while (nv.volumes.length > 0) nv.removeVolume(nv.volumes[0]);
          meshLabels = new Map(scene.meshes.map((m) => [m.url, m.label]));
          if (scene.meshes.length > 0) {
            await nv.loadMeshes(scene.meshes.map((m) => ({
              // NiiVue infers the file format from the name, so use the file name (e.g. mesh-1.mz3).
              url: folder + m.url, name: m.url, rgba255: m.rgba255, opacity: m.rgba255[3] / 255
            })));
          }
          // No volume when only organ surfaces are shown: NiiVue ray-casts every loaded volume each frame.
          const volumes = [];
          if (scene.volumeUrl) volumes.push({ url: folder + scene.volumeUrl, colormap: 'gray', cal_min: scene.calMin, cal_max: scene.calMax });
          if (scene.volumeUrl && scene.labelsUrl) volumes.push({ url: folder + scene.labelsUrl, colormap: 'gray', opacity: 0.6 });
          if (volumes.length > 0) await nv.loadVolumes(volumes);
          labelColours = scene.labelsUrl && scene.labelColours ? scene.labelColours : null;
          hidden = new Set(scene.hiddenLabels || []);
          applyHidden();
          nv.setSliceType(nv.sliceTypeRender);
          post('loaded');
        } catch (e) {
          post('error:' + (e && e.message ? e.message : e));
        }
      },
      // Shows every organ except these label ids, in the overlay and as surfaces.
      setHidden(labels) {
        hidden = new Set(labels);
        applyHidden();
      },
      setWindow(min, max) {
        if (nv.volumes.length === 0) return;
        nv.volumes[0].cal_min = min;
        nv.volumes[0].cal_max = max;
        nv.updateGLVolume();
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
      },
      setView(kind) {
        nv.setSliceType(kind === 'slices' ? nv.sliceTypeMultiplanar : nv.sliceTypeRender);
      }
    };
    post('ready');
  } catch (e) {
    post('error:' + (e && e.message ? e.message : e));
  }
})();
