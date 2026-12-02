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
    // The GPU ran out of memory or was reset: NiiVue cannot carry on, so the app reloads the page and the scene.
    document.getElementById('gl').addEventListener('webglcontextlost', (e) => { e.preventDefault(); post('contextlost'); });
    await nv.attachTo('gl');
    nv.setSliceType(nv.sliceTypeRender);

    // NiiVue 0.69 ray-casts every loaded volume in the 3D view even at opacity 0. In 3D mesh mode the scan is hidden,
    // so that pass is skipped (as the server's viewer does); it is put back for a scan shown without organs.
    const skipVolumePass = () => {};

    // Tissue looks, in the order of the server's Tissue enum (src/server/src/holo/processing/texturing.py): the textured
    // mesh's green channel is an index into this list, and the texture arrays hold one layer per tissue.
    // name, flat colour, tile_mm, relief, gloss, translucency
    const TISSUES = [
      ['liver', [150, 60, 50], 90, 0.35, 0.9, 0.45],
      ['spleen', [130, 50, 70], 70, 0.4, 0.7, 0.5],
      ['kidney', [170, 80, 70], 60, 0.4, 0.75, 0.5],
      ['pancreas', [225, 185, 140], 45, 0.9, 0.4, 0.6],
      ['adrenal', [215, 170, 80], 30, 0.7, 0.4, 0.5],
      ['thyroid', [160, 80, 65], 40, 0.5, 0.6, 0.55],
      ['prostate', [205, 160, 140], 40, 0.4, 0.5, 0.6],
      ['gallbladder', [95, 125, 65], 50, 0.3, 1.0, 0.8],
      ['heart', [140, 50, 45], 80, 0.6, 0.8, 0.45],
      ['muscle', [180, 70, 70], 55, 1.4, 0.55, 0.5],
      ['bone', [230, 220, 195], 45, 0.6, 0.25, 0.3],
      ['lung', [225, 150, 160], 110, 0.5, 0.8, 0.75],
      ['gut', [210, 150, 130], 70, 0.5, 0.9, 0.75],
      ['bladder', [225, 195, 185], 80, 0.3, 0.8, 0.8],
      ['artery', [185, 60, 58], 45, 0.3, 0.8, 0.6],
      ['vein', [80, 72, 135], 45, 0.3, 0.8, 0.7],
      ['nerve', [235, 220, 175], 40, 0.4, 0.5, 0.5],
      ['brain', [215, 180, 175], 70, 0.5, 0.8, 0.7],
      ['other', [200, 170, 150], 60, 0.4, 0.6, 0.6]
    ];
    const tissueCount = TISSUES.length;
    const fmt = (v) => v.toFixed(3);
    const tissueGlsl = [
      `const int TISSUE_COUNT = ${tissueCount};`,
      `const vec3 TINT[${tissueCount}] = vec3[${tissueCount}](${TISSUES.map((t) => `vec3(${t[1].map((c) => fmt(c / 255)).join(', ')})`).join(', ')});`,
      `const float TILE_MM[${tissueCount}] = float[${tissueCount}](${TISSUES.map((t) => fmt(t[2])).join(', ')});`,
      `const float RELIEF[${tissueCount}] = float[${tissueCount}](${TISSUES.map((t) => fmt(t[3])).join(', ')});`,
      `const float GLOSS[${tissueCount}] = float[${tissueCount}](${TISSUES.map((t) => fmt(t[4])).join(', ')});`,
      `const float TRANSLUCENCY[${tissueCount}] = float[${tissueCount}](${TISSUES.map((t) => fmt(t[5])).join(', ')});`
    ].join('\n');

    // Mesh shading from the server's viewer (src/server/src/holo/viewer.py). View space: the camera looks along z.
    // - Coloured: flat tissue colours with a key light from above and in front, a weak cool fill and sky/ground ambient.
    // - Textured: per vertex, light in red and the tissue's index in green; the tissue's colour, normal and surface maps
    //   are projected along the three mesh axes in mm (no UVs needed) and lit like wet living tissue (light scattering
    //   under the surface, a wet highlight, darker pits and grooves).
    // `tissueData`: the meshes carry the textured style's per-vertex data (so the coloured style uses the tissue tint).
    const softShader = nv.setCustomMeshShader(`#version 300 es
precision highp int;
precision highp float;
precision highp sampler2DArray;
uniform float opacity;
uniform mat4 normMtx;
uniform sampler2DArray tissueColour;   // sRGB, decoded to linear when sampled
uniform sampler2DArray tissueNormal;
uniform sampler2DArray tissueSurface;  // R wetness, G cavity, B height
uniform float texturesReady;
uniform float textured;    // 1: draw the textured style
uniform float tissueData;  // 1: the vertices carry light (R) and tissue (G)
in vec4 vClr;
in vec3 vN;
in vec4 vP;
out vec4 color;
${tissueGlsl}
const vec3 KEY = normalize(vec3(0.3, 10.0, -6.0));
const vec3 FILL = normalize(vec3(-0.5, -0.6, -1.0));
const vec3 VIEW = vec3(0.0, 0.0, -1.0);
const mat2 MACRO_TURN = mat2(0.8, -0.6, 0.6, 0.8);
const float MACRO_SCALE = 0.23;

vec3 triplanar(sampler2DArray maps, vec2 ux, vec2 uy, vec2 uz, float layer, vec3 w) {
  return texture(maps, vec3(ux, layer)).rgb * w.x + texture(maps, vec3(uy, layer)).rgb * w.y
       + texture(maps, vec3(uz, layer)).rgb * w.z;
}

int tissue() { return clamp(int(vClr.g * 255.0 + 0.5), 0, TISSUE_COUNT - 1); }

vec4 shadeColoured(vec3 n) {
  vec3 base = tissueData > 0.5 ? TINT[tissue()] : vClr.rgb;
  float k = max((dot(n, KEY) + 0.15) / 1.15, 0.0);
  float f = max((dot(n, FILL) + 0.3) / 1.3, 0.0);
  vec3 ambient = mix(vec3(0.5, 0.47, 0.47), vec3(0.85, 0.85, 0.88), dot(n, vec3(0.0, 1.0, 0.0)) * 0.5 + 0.5);
  vec3 lit = base * (0.28 * ambient + 0.72 * k + 0.14 * f * vec3(0.9, 0.95, 1.05));
  float sheen = 0.08 * pow(max(dot(reflect(KEY, n), vec3(0.0, 0.0, 1.0)), 0.0), 48.0);
  float rim = 1.0 - abs(vN.z);
  return vec4(lit * (1.0 - 0.25 * rim * rim) + sheen, opacity);
}

vec4 shadeTextured(vec3 n) {
  int t = tissue();
  float ao = vClr.r;
  vec3 albedo = pow(TINT[t], vec3(2.2));
  float wetness = 0.7, cavity = 1.0;
  if (texturesReady > 0.5) {
    vec3 nObj = normalize(inverse(mat3(normMtx)) * n);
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
  vec3 wrap = TRANSLUCENCY[t] * vec3(0.6, 0.25, 0.18);
  float nl = dot(n, KEY);
  vec3 key = clamp((nl + wrap) / (1.0 + wrap), 0.0, 1.0);
  key *= mix(vec3(1.0), vec3(1.0, 0.55, 0.45), TRANSLUCENCY[t] * (1.0 - clamp(nl * 2.0, 0.0, 1.0)));
  float fill = max((dot(n, FILL) + 0.3) / 1.3, 0.0);
  vec3 sky = mix(vec3(0.20, 0.17, 0.17), vec3(0.62, 0.62, 0.66), dot(n, vec3(0.0, 1.0, 0.0)) * 0.5 + 0.5);
  vec3 lit = albedo * (sky * occlusion * 0.4 + 1.45 * key * mix(1.0, occlusion, 0.55)
                       + 0.12 * fill * occlusion * vec3(0.85, 0.92, 1.05));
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
  return vec4(pow(c / (1.0 + 0.12 * c), vec3(1.0 / 2.2)), opacity);
}

void main() {
  vec3 n = normalize(vN);
  color = textured > 0.5 && tissueData > 0.5 ? shadeTextured(n) : shadeColoured(n);
}`, 'Soft');

    // The tissue textures as three texture arrays on units NiiVue leaves alone (11-15 are only used by its drawing
    // tools). Until they load, textured meshes draw in each tissue's flat tint.
    const COLOUR_UNIT = 13, NORMAL_UNIT = 14, SURFACE_UNIT = 15;
    const shaderProgram = () => nv.meshShaders[softShader].shader.program;
    const setUniform = (name, value) => {
      const gl = nv.gl;
      gl.useProgram(shaderProgram());
      gl.uniform1f(gl.getUniformLocation(shaderProgram(), name), value);
    };
    {
      const gl = nv.gl;
      gl.useProgram(shaderProgram());
      gl.uniform1i(gl.getUniformLocation(shaderProgram(), 'tissueColour'), COLOUR_UNIT);
      gl.uniform1i(gl.getUniformLocation(shaderProgram(), 'tissueNormal'), NORMAL_UNIT);
      gl.uniform1i(gl.getUniformLocation(shaderProgram(), 'tissueSurface'), SURFACE_UNIT);
    }
    // `srgb`: colour maps, stored as sRGB so the GPU filters them and hands the shader linear values.
    const textureArray = async (unit, files, srgb = false) => {
      const gl = nv.gl;
      const images = await Promise.all(files.map(async (file) => {
        const r = await fetch(`textures/${file}`);
        if (!r.ok) throw new Error(`${file}: ${r.status}`);
        return createImageBitmap(await r.blob(), { premultiplyAlpha: 'none', colorSpaceConversion: 'none' });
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
      const aniso = gl.getExtension('EXT_texture_filter_anisotropic');
      if (aniso) gl.texParameterf(gl.TEXTURE_2D_ARRAY, aniso.TEXTURE_MAX_ANISOTROPY_EXT, 8);
      gl.activeTexture(gl.TEXTURE0);
    };
    let texturesRequested = false;
    // Loaded the first time a textured result is shown (about 300 MB of GPU memory with their mipmaps).
    const loadTissueTextures = async () => {
      if (texturesRequested) return;
      texturesRequested = true;
      try {
        const names = TISSUES.map((t) => t[0]);
        await textureArray(COLOUR_UNIT, names.map((t) => `${t}.jpg`), true);
        await textureArray(NORMAL_UNIT, names.map((t) => `${t}_normal.jpg`));
        await textureArray(SURFACE_UNIT, names.map((t) => `${t}_surface.jpg`));
        setUniform('texturesReady', 1.0);
        nv.drawScene();
      } catch (e) {
        console.warn('Tissue textures not loaded; textured meshes stay flat:', e);
      }
    };

    // The loaded scene and the view settings, which stay as they are when a new scene is loaded.
    let scene = null;
    let labelColours = null;
    let meshLabels = new Map(); // mesh name → label id
    let hidden = new Set();
    let mode = '3d'; // '3d' (organ surfaces) or 'slices' (scan with labels)
    let labelOpacity = 0.5;
    let meshOpacity = 1;
    let style = 'textured'; // 'textured' or 'coloured', as the server viewer's Textures / Colours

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
            setUniform('tissueData', scene.textured ? 1 : 0);
            setUniform('textured', style === 'textured' ? 1 : 0);
            if (scene.textured) loadTissueTextures();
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
      // 'textured' (the tissue textures) or 'coloured' (flat tissue colours).
      setStyle(newStyle) {
        style = newStyle === 'coloured' ? 'coloured' : 'textured';
        setUniform('textured', style === 'textured' ? 1 : 0);
        nv.drawScene();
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
