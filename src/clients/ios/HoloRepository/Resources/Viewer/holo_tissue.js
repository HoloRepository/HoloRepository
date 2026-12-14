// Tissue shader for the HoloRepository server's textured meshes: the shader and textures of the server's own
// viewer (src/server/src/holo/viewer.py), so the organs look as they do there and in the macOS and Windows apps.
// The shader and constants are copied unchanged from the macOS app (src/clients/macos/WebViewer/tissueShader.js);
// when the server's look changes, copy the new SHADER, TISSUES and constants from there (the constants are what the
// server's `_tissue_glsl()` prints), and the images in textures/ from src/server/src/holo/viewer_textures.
// The textures were made by the team (src/server/tools/make_textures.py, materials baked in Blender); no third-party
// images are used.
//
// The server writes each model in two styles with the same shape:
// - Coloured: one flat colour per tissue, in the vertex colours.
// - Textured: per vertex, ambient light in red and the tissue's index (into TISSUES) in green.
//   The shader draws that tissue's texture per pixel, projected along the three axes in mm.
//
// window.HoloTissue.addTissueShader(nv) adds the shader to NiiVue once and returns
// { index, setTextured(on), loadTextures() }. Until the textures load (or if they can't), textured meshes are drawn
// in each tissue's flat colour.
(function () {
  "use strict";

/** Texture array layers, in the server's Tissue order. */
const TISSUES = ['liver', 'spleen', 'kidney', 'pancreas', 'adrenal', 'thyroid', 'prostate', 'gallbladder', 'heart',
  'muscle', 'bone', 'lung', 'gut', 'bladder', 'artery', 'vein', 'nerve', 'brain', 'other']

const TISSUE_GLSL = `const int TISSUE_COUNT = 19;
const vec3 TINT[19] = vec3[19](vec3(0.588, 0.235, 0.196), vec3(0.510, 0.196, 0.275), vec3(0.667, 0.314, 0.275), vec3(0.882, 0.725, 0.549), vec3(0.843, 0.667, 0.314), vec3(0.627, 0.314, 0.255), vec3(0.804, 0.627, 0.549), vec3(0.373, 0.490, 0.255), vec3(0.549, 0.196, 0.176), vec3(0.706, 0.275, 0.275), vec3(0.902, 0.863, 0.765), vec3(0.882, 0.588, 0.627), vec3(0.824, 0.588, 0.510), vec3(0.882, 0.765, 0.725), vec3(0.725, 0.235, 0.227), vec3(0.314, 0.282, 0.529), vec3(0.922, 0.863, 0.686), vec3(0.843, 0.706, 0.686), vec3(0.784, 0.667, 0.588));
const float TILE_MM[19] = float[19](90.000, 70.000, 60.000, 45.000, 30.000, 40.000, 40.000, 50.000, 80.000, 55.000, 45.000, 110.000, 70.000, 80.000, 45.000, 45.000, 40.000, 70.000, 60.000);
const float RELIEF[19] = float[19](0.350, 0.400, 0.400, 0.900, 0.700, 0.500, 0.400, 0.300, 0.600, 1.400, 0.600, 0.500, 0.500, 0.300, 0.300, 0.300, 0.400, 0.500, 0.400);
const float GLOSS[19] = float[19](0.900, 0.700, 0.750, 0.400, 0.400, 0.600, 0.500, 1.000, 0.800, 0.550, 0.250, 0.800, 0.900, 0.800, 0.800, 0.800, 0.500, 0.800, 0.600);
const float TRANSLUCENCY[19] = float[19](0.450, 0.500, 0.500, 0.600, 0.500, 0.550, 0.600, 0.800, 0.450, 0.500, 0.300, 0.750, 0.750, 0.800, 0.600, 0.700, 0.500, 0.700, 0.600);`

// Softer than NiiVue's default mesh shading. View space: the camera looks along z. Both styles share a
// key light from above and in front, a weak cool fill from below and sky/ground ambient.
const SHADER = `#version 300 es
precision highp int;
precision highp float;
precision highp sampler2DArray;
uniform float opacity;
uniform mat4 normMtx;
uniform sampler2DArray tissueColour;   // sRGB, decoded to linear when sampled
uniform sampler2DArray tissueNormal;
uniform sampler2DArray tissueSurface;  // R wetness, G cavity, B height
uniform float texturesReady;
uniform float textured;  // 1 while the model shown is the textured style
in vec4 vClr;
in vec3 vN;
in vec4 vP;
out vec4 color;
${TISSUE_GLSL}
const vec3 KEY = normalize(vec3(0.3, 10.0, -6.0));
const vec3 FILL = normalize(vec3(-0.5, -0.6, -1.0));
const vec3 VIEW = vec3(0.0, 0.0, -1.0);  // towards the camera
const mat2 MACRO_TURN = mat2(0.8, -0.6, 0.6, 0.8);
const float MACRO_SCALE = 0.23;  // the second colour sample's repeat, relative to the tissue's tile

vec3 triplanar(sampler2DArray maps, vec2 ux, vec2 uy, vec2 uz, float layer, vec3 w) {
  return texture(maps, vec3(ux, layer)).rgb * w.x + texture(maps, vec3(uy, layer)).rgb * w.y
       + texture(maps, vec3(uz, layer)).rgb * w.z;
}

vec4 shadeColoured(vec3 n) {
  float k = max((dot(n, KEY) + 0.15) / 1.15, 0.0);
  float f = max((dot(n, FILL) + 0.3) / 1.3, 0.0);
  vec3 ambient = mix(vec3(0.5, 0.47, 0.47), vec3(0.85, 0.85, 0.88), dot(n, vec3(0.0, 1.0, 0.0)) * 0.5 + 0.5);
  vec3 lit = vClr.rgb * (0.28 * ambient + 0.72 * k + 0.14 * f * vec3(0.9, 0.95, 1.05));
  float sheen = 0.08 * pow(max(dot(reflect(KEY, n), vec3(0.0, 0.0, 1.0)), 0.0), 48.0);
  float rim = 1.0 - abs(vN.z);
  return vec4(lit * (1.0 - 0.25 * rim * rim) + sheen, opacity);
}

vec4 shadeTextured(vec3 n) {
  int t = clamp(int(vClr.g * 255.0 + 0.5), 0, TISSUE_COUNT - 1);
  float ao = vClr.r;  // ambient light reaching the surface (enclosing tissue, creases)
  vec3 albedo = pow(TINT[t], vec3(2.2));
  float wetness = 0.7, cavity = 1.0;
  if (texturesReady > 0.5) {
    vec3 nObj = normalize(inverse(mat3(normMtx)) * n);  // back to model space, where the projections are fixed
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
    // whiteout blend of the three projected normal maps, then back to view space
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
  // light that scattered under the surface wraps further round, red most
  vec3 wrap = TRANSLUCENCY[t] * vec3(0.6, 0.25, 0.18);
  float nl = dot(n, KEY);
  vec3 key = clamp((nl + wrap) / (1.0 + wrap), 0.0, 1.0);
  key *= mix(vec3(1.0), vec3(1.0, 0.55, 0.45), TRANSLUCENCY[t] * (1.0 - clamp(nl * 2.0, 0.0, 1.0)));
  float fill = max((dot(n, FILL) + 0.3) / 1.3, 0.0);
  vec3 sky = mix(vec3(0.20, 0.17, 0.17), vec3(0.62, 0.62, 0.66), dot(n, vec3(0.0, 1.0, 0.0)) * 0.5 + 0.5);
  vec3 lit = albedo * (sky * occlusion * 0.4 + 1.45 * key * mix(1.0, occlusion, 0.55)
                       + 0.12 * fill * occlusion * vec3(0.85, 0.92, 1.05));
  // wet surface: a sharp highlight and a broad sheen, both stronger at grazing angles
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
  color = textured > 0.5 ? shadeTextured(n) : shadeColoured(n);
}`

// Texture units NiiVue leaves alone (11-15 are only used by its drawing tools).
const COLOUR_UNIT = 13, NORMAL_UNIT = 14, SURFACE_UNIT = 15

function addTissueShader(nv) {
  const index = nv.setCustomMeshShader(SHADER, 'Tissue')
  const program = () => nv.meshShaders[index].shader.program
  const gl = nv.gl
  gl.useProgram(program())
  gl.uniform1i(gl.getUniformLocation(program(), 'tissueColour'), COLOUR_UNIT)
  gl.uniform1i(gl.getUniformLocation(program(), 'tissueNormal'), NORMAL_UNIT)
  gl.uniform1i(gl.getUniformLocation(program(), 'tissueSurface'), SURFACE_UNIT)

  let texturesLoading = null
  return {
    index,
    setTextured(on) {
      gl.useProgram(program())
      gl.uniform1f(gl.getUniformLocation(program(), 'textured'), on ? 1 : 0)
    },
    /** Loads the textures once; until they load (or if they can't), textured models are drawn in flat colours. */
    loadTextures() {
      texturesLoading ??= (async () => {
        await textureArray(gl, COLOUR_UNIT, TISSUES.map((t) => `${t}.jpg`), true)
        await textureArray(gl, NORMAL_UNIT, TISSUES.map((t) => `${t}_normal.jpg`))
        await textureArray(gl, SURFACE_UNIT, TISSUES.map((t) => `${t}_surface.jpg`))
        gl.useProgram(program())
        gl.uniform1f(gl.getUniformLocation(program(), 'texturesReady'), 1)
        nv.drawScene()
      })()
      return texturesLoading
    },
  }
}

/** One texture array from the bundled images. `srgb` for colour maps, so the GPU hands the shader linear values. */
async function textureArray(gl, unit, files, srgb = false) {
  const images = await Promise.all(files.map(async (file) => {
    const response = await fetch(`textures/${file}`)
    if (!response.ok) throw new Error(`${file}: ${response.status}`)
    return createImageBitmap(await response.blob(), { premultiplyAlpha: 'none', colorSpaceConversion: 'none' })
  }))
  const size = images[0].width
  gl.activeTexture(gl.TEXTURE0 + unit)
  gl.bindTexture(gl.TEXTURE_2D_ARRAY, gl.createTexture())
  gl.texStorage3D(gl.TEXTURE_2D_ARRAY, Math.log2(size) + 1, srgb ? gl.SRGB8_ALPHA8 : gl.RGBA8, size, size, images.length)
  const flip = gl.getParameter(gl.UNPACK_FLIP_Y_WEBGL)
  const premultiply = gl.getParameter(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL)
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false)
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false)
  images.forEach((image, i) => gl.texSubImage3D(gl.TEXTURE_2D_ARRAY, 0, 0, 0, i, size, size, 1, gl.RGBA, gl.UNSIGNED_BYTE, image))
  images.forEach((image) => image.close())
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, flip)
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, premultiply)
  gl.generateMipmap(gl.TEXTURE_2D_ARRAY)
  gl.texParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR)
  gl.texParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
  gl.texParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_WRAP_S, gl.REPEAT)
  gl.texParameteri(gl.TEXTURE_2D_ARRAY, gl.TEXTURE_WRAP_T, gl.REPEAT)
  const aniso = gl.getExtension('EXT_texture_filter_anisotropic')
  if (aniso) gl.texParameterf(gl.TEXTURE_2D_ARRAY, aniso.TEXTURE_MAX_ANISOTROPY_EXT, 8)
  gl.activeTexture(gl.TEXTURE0)
}

window.HoloTissue = { addTissueShader: addTissueShader }
})();
