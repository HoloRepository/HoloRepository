// HoloRepository – web viewer glue.
//
// This page runs inside a WKWebView in the macOS app (and can be reused as-is in a
// WebView2 control in the Windows WinUI 3 app). Native code drives it through the
// `window.holo` API below and listens for events posted with `native(...)`.

import { Niivue, NVMesh, SLICE_TYPE, SHOW_RENDER, DRAG_MODE } from './vendor/niivue/niivue.js'
import { Dcm2niix } from './vendor/dcm2niix/index.jpeg.js'
import { addTissueShader } from './tissueShader.js'

// ---- Native bridge -------------------------------------------------------
// macOS: window.webkit.messageHandlers.holo   Windows (WebView2): window.chrome.webview
function native(message) {
  if (window.webkit?.messageHandlers?.holo) window.webkit.messageHandlers.holo.postMessage(message)
  else if (window.chrome?.webview) window.chrome.webview.postMessage(message)
  else console.log('[native]', message)
}
const log = (...args) => native({ type: 'log', message: args.join(' ') })

// ---- NiiVue setup --------------------------------------------------------
const nv = new Niivue({
  backColor: [0, 0, 0, 1],
  crosshairColor: [0.2, 0.8, 1, 1],
  show3Dcrosshair: true,
  multiplanarShowRender: SHOW_RENDER.ALWAYS, // "All views" = axial + coronal + sagittal + 3D
  isColorbar: false,
  dragAndDropEnabled: false,
  loadingText: '',
  isRadiologicalConvention: true, // patient's left on screen right, like clinical viewers
  multiplanarPadPixels: 8,        // gap between the tiles in "All views"
  tileMargin: -1,                 // room around each view for its orientation letters (S, R, A, P)
  // Measurements in bright yellow on a dark label, so they stay readable on any scan.
  measureLineColor: [1, 0.85, 0.2, 1],
  measureTextColor: [1, 0.92, 0.4, 1],
  measureTextHeight: 0.075,
  // The server's 3D models show in the 3D view only. On slices, the coloured label overlay shows the organs.
  meshThicknessOn2D: 0,
  // NiiVue's own keys (V: layout, C and P: cut planes) would change the view behind the app's
  // back, so its controls would show the wrong layout. The app's controls do these instead.
  viewModeHotKey: '',
  clipPlaneHotKey: '',
  cycleClipPlaneHotKey: '',
})

// Double-clicking a slice makes NiiVue reset the brightness to its own automatic range, which
// is easy to do by accident and differs from the app's (Reset goes back to that). Only its 3D
// use is kept: double-click the 3D view to put the crosshair on the surface there.
const niivueDoubleClick = nv.resetBriCon.bind(nv)
nv.resetBriCon = (event) => {
  const dpr = nv.uiData.dpr ?? 1
  const in3D = state.layout === SLICE_TYPE.RENDER ||
    (event?.offsetX !== undefined && nv.inRenderTile(event.offsetX * dpr, event.offsetY * dpr) >= 0)
  if (in3D) niivueDoubleClick(event)
}

const state = {
  looksLikeCT: false,
  layout: SLICE_TYPE.MULTIPLANAR,
  win2D: null,        // { min, max } for 2D views
  winLoaded: null,    // the window the scan opened with, which Reset goes back to
  win3D: null,        // user-adjusted window in the 3D-only view (null = same as 2D)
  preset: 'standard',
  lighting: 0.6,
  cutaway: false,
  tool: 'crosshair',
  result: null,       // while a server result is shown: see `loadResult`
}

nv.onLocationChange = (data) => {
  native({ type: 'location', text: describeLocation(data), slices: sliceNumbers() })
}

/**
 * Which slice the crosshair is on in each view, counted from 1, and how many there are:
 * `{ axial: [12, 240], coronal: [...], sagittal: [...] }`. Null with no scan open.
 */
function sliceNumbers() {
  const vol = nv.volumes[0]
  const dims = vol?.dimsRAS // the scan's size turned to the patient's axes, as the views show it
  const frac = nv.scene.crosshairPos
  if (!dims || !frac) return null
  const slice = (axis) => {
    const count = dims[axis + 1]
    return [Math.min(Math.max(Math.floor(frac[axis] * count), 0), count - 1) + 1, count]
  }
  return { sagittal: slice(0), coronal: slice(1), axial: slice(2) }
}

/**
 * "x 12.3  y −45.6  z 78.9 mm · −983 HU": the crosshair position and the value under it.
 * In a server result, followed by the organ there ("· Liver").
 */
function describeLocation(data) {
  const mm = data?.mm
  const value = data?.values?.[0]?.value
  if (!mm || value === undefined) return ''
  const n = (v, digits = 1) => Number(v).toFixed(digits).replace('-', '\u2212')
  const valueText = Number.isInteger(value) ? n(value, 0) : n(value, 2)
  let text = `x ${n(mm[0])}  y ${n(mm[1])}  z ${n(mm[2])} mm · ${valueText}${state.looksLikeCT ? ' HU' : ''}`
  const label = Math.round(data.values?.[1]?.value ?? 0)
  if (state.result && label > 0) text += ` · ${labelName(label)}`
  return text
}

// Zoom in 2D: pinch on a trackpad (any tool), or scroll with the Pan tool. NiiVue only zooms
// on scroll when its *right*-button mode is Pan, but here the right button always adjusts
// brightness, so for this one scroll event NiiVue is told Pan is active.
document.getElementById('gl').addEventListener('wheel', (event) => {
  if (!(event.ctrlKey || state.tool === 'pan') || state.layout === SLICE_TYPE.RENDER) return
  const previous = nv.opts.dragMode
  nv.opts.dragMode = DRAG_MODE.pan
  setTimeout(() => { nv.opts.dragMode = previous }) // after NiiVue has handled this event
}, { capture: true })

// Trackpad pinch arrives in WebKit as gesture events: zoom the 2D views, or the 3D view.
let pinchStart = 1
const canvas = document.getElementById('gl')
canvas.addEventListener('gesturestart', (event) => {
  event.preventDefault()
  pinchStart = state.layout === SLICE_TYPE.RENDER ? nv.scene.volScaleMultiplier : nv.scene.pan2Dxyzmm[3]
})
canvas.addEventListener('gesturechange', (event) => {
  event.preventDefault()
  const zoom = Math.min(Math.max(pinchStart * event.scale, 0.2), 20)
  if (state.layout === SLICE_TYPE.RENDER) nv.scene.volScaleMultiplier = zoom
  else nv.scene.pan2Dxyzmm[3] = zoom
  nv.drawScene()
})
canvas.addEventListener('gestureend', (event) => event.preventDefault())

// Keep the cut-away facing the camera while the user rotates the 3D view.
nv.onAzimuthElevationChange = () => { if (state.cutaway) applyCutaway() }

nv.onIntensityChange = (volume) => {
  if (volume !== nv.volumes[0]) return
  const win = { min: volume.cal_min, max: volume.cal_max }
  if (state.layout === SLICE_TYPE.RENDER) {
    state.win3D = win
    // Dragging the brightness replaces a Bone or Skin preset; tell the app so its picker shows Standard.
    if (state.preset !== 'standard' && !state.result) {
      state.preset = 'standard'
      native({ type: 'renderPreset', value: 'standard' })
    }
  } else {
    state.win2D = win
  }
  reportWindow()
}

function reportWindow() {
  const vol = nv.volumes[0]
  if (!vol) return
  native({ type: 'window', center: (vol.cal_max + vol.cal_min) / 2, width: vol.cal_max - vol.cal_min })
}

// ---- Measurements --------------------------------------------------------
// NiiVue keeps the lines drawn with the Measure tool in `nv.document.completedMeasurements`. The app
// lists them, so each can be deleted (or all at once), and the list is sent after every change.

const SLICE_NAMES = ['Axial', 'Coronal', 'Sagittal']

// Each line gets a number of its own, so the app finds the right one even if the list changed since
// it was last sent (two quick deletes, say).
let lastMeasurementID = 0
const measurementID = (m) => (m.holoID ??= ++lastMeasurementID)
const findMeasurement = (id) => nv.document.completedMeasurements.findIndex((m) => m.holoID === id)

function reportMeasurements() {
  native({
    type: 'measurements',
    items: nv.document.completedMeasurements.map((m) => ({
      id: measurementID(m),
      distance: m.distance,
      view: SLICE_NAMES[m.sliceType] ?? '',
    })),
  })
}

// A click with the Measure tool, without dragging, makes NiiVue keep a line of no length. It is dropped,
// so the list only has real lines.
nv.onMeasurementCompleted = (measurement) => {
  const lines = nv.document.completedMeasurements
  if (!(measurement?.distance > 0.01) && lines.at(-1) === measurement) {
    lines.pop()
    nv.drawScene()
    return
  }
  reportMeasurements()
}

function clearMeasurements() {
  if (!nv.document.completedMeasurements.length) return
  nv.clearMeasurements()
  reportMeasurements()
}

// ---- Loading scans -------------------------------------------------------

let converter = null
async function getConverter() {
  if (!converter) {
    converter = new Dcm2niix()
    await converter.init()
  }
  return converter
}

async function fetchBuffer(url) {
  const response = await fetch(url)
  if (response.status === 404) {
    // The app says why when it knows (a file kept only in iCloud, say).
    const reason = (await response.text().catch(() => '')).trim()
    throw new Error(reason && reason !== 'Unreadable' ? reason : "The scan's files couldn't be read. They may have been moved, renamed or deleted, or their drive isn't connected.")
  }
  if (!response.ok) throw new Error(`Could not read the scan's files (error ${response.status}).`)
  return await response.arrayBuffer()
}

/**
 * A load replaced by a newer one (or by closing the scan). It stops at its next step and
 * never touches the volumes or reports back.
 */
class Superseded extends Error {}

/** One scan load: its id (from Swift), a check that it is still wanted, and a way to report progress. */
function loadJob(id) {
  return {
    id,
    check() { if (id !== currentLoad) throw new Superseded() },
    send(message) { native({ ...message, id }) },
  }
}

async function fetchAll(urls, names, job, concurrency = 8) {
  const files = new Array(urls.length)
  let next = 0, done = 0
  async function work() {
    while (next < urls.length) {
      job.check()
      const i = next++
      files[i] = new File([await fetchBuffer(urls[i])], names[i] || `${i}.dcm`)
      if (++done % 25 === 0 || done === urls.length)
        job.send({ type: 'progress', message: `Reading DICOM files… ${done}/${urls.length}` })
    }
  }
  await Promise.all(Array.from({ length: Math.min(concurrency, urls.length) }, work))
  return files
}

/**
 * Stops the DICOM conversion in progress, if any, because a newer load replaced it. dcm2niix
 * can't be cancelled, so its worker is ended and a fresh one is made for the next scan.
 */
let stopConversion = null

/** DICOM files → one NIfTI volume using dcm2niix (WebAssembly). */
async function dicomToNifti(urls, names, job) {
  const files = await fetchAll(urls, names, job)
  job.check()
  job.send({ type: 'progress', message: 'Reconstructing 3D volume…' })
  const dcm2niix = await getConverter()
  job.check()
  const stopped = new Promise((_, reject) => {
    stopConversion = () => {
      dcm2niix.worker?.terminate()
      if (converter === dcm2niix) converter = null
      reject(new Superseded())
    }
  })
  let outputs
  try {
    outputs = await Promise.race([dcm2niix.input(files).bids('n').z('n').run(), stopped])
  } finally {
    stopConversion = null
    // A WebAssembly program's memory grows to fit the largest series it has converted and never shrinks,
    // so the converter is ended after each scan (a new one starts in a moment) instead of kept.
    dcm2niix.worker?.terminate()
    if (converter === dcm2niix) converter = null
  }
  const volumes = outputs.filter((f) => /\.nii(\.gz)?$/i.test(f.name))
  if (volumes.length === 0) throw new Error('dcm2niix could not build a volume from these DICOM files.')
  volumes.sort((a, b) => b.size - a.size) // if a series splits, show the largest part
  return { buffer: await volumes[0].arrayBuffer(), fileName: volumes[0].name }
}

function clearVolumes() {
  clearMeasurements() // they belong to the scan they were drawn on
  while (nv.volumes.length > 0) nv.removeVolumeByIndex(0)
  for (const mesh of [...nv.meshes]) nv.removeMesh(mesh)
  state.win2D = state.win3D = state.winLoaded = null
  state.result = null
  lastModelView = null
  hideOrganName()
  delete nv.drawImage3D // back to NiiVue's own 3D rendering of the scan (see `loadResult`)
}

// Only the newest load may change the volumes. Loads run one after another (NiiVue can't
// cancel one halfway), and each checks it is still `currentLoad` before every change.
let currentLoad = 0           // id of the scan that should be on screen; 0 = none
let volumeQueue = Promise.resolve()

// Converting DICOM and downloading results take a while, so the last few are kept in memory (never on
// disk) and switching back to one is instant: up to two converted scans and two server results, within
// one budget for all of them. Anything bigger than the budget isn't kept, to limit memory use.
const recentVolumes = new Map() // key → { bytes, value }; a scan's value is { buffer, fileName }
const MAX_KEPT_SCANS = 2
const MAX_KEPT_RESULTS = 2
const MAX_KEPT_BYTES = 400 * 1024 * 1024
const isResultKey = (key) => key.startsWith('result|')

function keep(key, value, bytes) {
  recentVolumes.delete(key)
  if (bytes > MAX_KEPT_BYTES) return
  recentVolumes.set(key, { bytes, value })
  let total = 0, scans = 0, results = 0
  for (const [k, v] of recentVolumes) {
    total += v.bytes
    if (isResultKey(k)) results++; else scans++
  }
  for (const [oldKey, v] of recentVolumes) { // oldest first
    if (total <= MAX_KEPT_BYTES && scans <= MAX_KEPT_SCANS && results <= MAX_KEPT_RESULTS) break
    if (oldKey === key) continue
    const result = isResultKey(oldKey)
    if (total <= MAX_KEPT_BYTES && (result ? results <= MAX_KEPT_RESULTS : scans <= MAX_KEPT_SCANS)) continue
    recentVolumes.delete(oldKey)
    total -= v.bytes
    if (result) results--; else scans--
  }
}

/** A kept value, marked as just used. */
function kept(key) {
  const entry = recentVolumes.get(key)
  if (!entry) return null
  recentVolumes.delete(key)
  recentVolumes.set(key, entry)
  return entry.value
}

function keepVolume(key, volume) {
  keep(key, volume, volume.buffer.byteLength)
}

/** Takes the viewer back to the default zoom, position and 3D camera. */
function resetCamera() {
  nv.setPan2Dxyzmm([0, 0, 0, 1])
  nv.scene.volScaleMultiplier = 1
  nv.setRenderAzimuthElevation(FRONT_VIEW.azimuth, FRONT_VIEW.elevation)
}

function enqueue(task) {
  const run = volumeQueue.then(task)
  volumeQueue = run.catch(() => {})
  return run
}

function loadScan(id, key, name, format, urls, names) {
  currentLoad = id
  stopConversion?.() // the scan being converted is no longer wanted
  return enqueue(() => runLoad(loadJob(id), key, name, format, urls, names))
}

async function runLoad(job, key, name, format, urls, names) {
  try {
    job.check()
    const started = performance.now()
    clearVolumes()
    let buffer, fileName
    const keptVolume = kept(key)
    if (keptVolume) {
      ;({ buffer, fileName } = keptVolume)
    } else if (format === 'dicom') {
      ({ buffer, fileName } = await dicomToNifti(urls, names, job))
      keepVolume(key, { buffer, fileName })
    } else {
      job.send({ type: 'progress', message: 'Reading NIfTI file…' })
      buffer = await fetchBuffer(urls[0])
      fileName = names[0]
    }

    job.check()
    job.send({ type: 'progress', message: 'Uploading to GPU…' })
    // NiiVue gets its own copy, so the kept one stays untouched.
    await nv.loadFromArrayBuffer(recentVolumes.has(key) ? buffer.slice(0) : buffer, fileName)
    if (job.id !== currentLoad) {
      // replaced while NiiVue was reading it: take it off screen again
      clearVolumes()
      nv.updateGLVolume()
      return
    }
    const vol = nv.volumes[0]
    if (!vol) throw new Error('NiiVue could not read this file.')
    const [, x, y, z] = vol.hdr.dims
    const [, sx, sy, sz] = vol.hdr.pixDims
    state.looksLikeCT = vol.global_min < -500 && vol.global_max > 300
    state.win2D = { min: vol.cal_min, max: vol.cal_max }
    state.winLoaded = state.win2D
    state.win3D = null

    await nv.setVolumeRenderIllumination(state.lighting)
    resetCamera() // each scan starts unzoomed, not with the previous scan's zoom
    applyView()

    const seconds = ((performance.now() - started) / 1000).toFixed(1)
    job.send({
      type: 'loaded',
      looksLikeCT: state.looksLikeCT,
      valueRange: [vol.global_min, vol.global_max],
      info: `${x}×${y}×${z} voxels · ${sx.toFixed(2)}×${sy.toFixed(2)}×${sz.toFixed(2)} mm · loaded in ${seconds}s`,
    })
    reportWindow()
    nv.createOnLocationChange()
    log(`Loaded ${name} (${format}) in ${seconds}s`)
  } catch (error) {
    if (error instanceof Superseded || job.id !== currentLoad) return // a newer load owns the screen
    job.send({ type: 'error', message: String(error?.message ?? error) })
  }
}

// ---- Server results ------------------------------------------------------
//
// A finished server job: the CT as the server read it, its label map (one id per organ, on the same
// grid), a label table with each organ's name and volume, and a 3D model of the organs. The server
// writes the model in a coloured and a textured style; the app shows the textured one (older results
// have only the coloured one). The app downloads them from the server into memory as the page asks;
// nothing is saved on this Mac.
//
// Slices show the CT with the labels over it, each organ in the colour it has in the model. The 3D view shows only
// the model: a 3D rendering of the CT would hide it (and NiiVue would draw it every frame even when
// fully transparent, which is slow for a big CT).

// A copy of the server's label names (src/server/src/holo/segmentation/labels.json), for servers that
// don't send a label table with each result. Newer servers do, and their names are used instead.
let bundledLabels = {}
const bundledLabelsLoaded = fetch('labels.json').then((r) => r.json()).then((table) => { bundledLabels = table }).catch(() => {})

/**
 * Reads a result's label table (a file the server lists as `label_table`): `{"<id>": {name, parent, ml}}`,
 * with the volume in mL the server measured. Returns null when it can't be read, so the bundled names are used.
 */
async function fetchLabelTable(url) {
  try {
    const response = await fetch(url)
    if (!response.ok) return null
    const table = await response.json()
    if (!table || typeof table !== 'object' || Array.isArray(table)) return null
    const entries = Object.entries(table).filter(([id, entry]) =>
      /^\d+$/.test(id) && typeof entry?.name === 'string' && entry.name.length > 0)
    return entries.length ? Object.fromEntries(entries) : null
  } catch {
    return null
  }
}

/** The names on screen: the result's own label table when it has one, else the bundled copy. */
function labelEntry(id) {
  return state.result?.labels?.[id] ?? bundledLabels[id]
}

function labelName(id) {
  const name = labelEntry(id)?.name ?? `Structure ${id}`
  return name.charAt(0).toUpperCase() + name.slice(1)
}

// Each organ is coloured on the slices as it looks in the 3D model. The server gives each label a
// tissue from its name (src/server/src/holo/processing/texturing.py, `KEYWORDS` and `tissue_of`), and
// draws all organs of one tissue alike. Checked in order: findings, then vessels, then organs.
const BONE_WORDS = ['bone', 'vertebrae', 'rib', 'humerus', 'scapula', 'clavicula', 'femur', 'hip', 'sacrum', 'skull', 'sternum', 'cartilage']
const TISSUE_WORDS = [
  [['tumor', 'cyst', 'mass', 'lesion', 'cancer'], 'other'],
  [['artery', 'aorta', 'trunk'], 'artery'],
  [['vein', 'vena', 'vessel'], 'vein'],
  [['liver', 'hepatic'], 'liver'],
  [['kidney'], 'kidney'],
  [['spleen'], 'spleen'],
  [BONE_WORDS, 'bone'],
  [['heart'], 'heart'],
  [['gluteus', 'autochthon', 'iliopsoas'], 'muscle'],
  [['lung'], 'lung'],
  [['gallbladder'], 'gallbladder'],
  [['bladder'], 'bladder'],
  [['stomach', 'duodenum', 'bowel', 'colon', 'esophagus', 'rectum'], 'gut'],
  [['pancreas'], 'pancreas'],
  [['adrenal'], 'adrenal'],
  [['thyroid'], 'thyroid'],
  [['prostate'], 'prostate'],
  [['brain'], 'brain'],
  [['spinal cord'], 'nerve'],
]

function tissueOf(name) {
  const words = name.toLowerCase()
  return TISSUE_WORDS.find(([keys]) => keys.some((key) => words.includes(key)))?.[1] ?? 'other'
}

// Textured models: the average colour of each tissue's texture (textures/<tissue>.jpg).
// Coloured models (older results): the server's flat colour per tissue (`TISSUES` in texturing.py).
const TISSUE_COLOURS = {
  textured: {
    liver: [130, 50, 38], spleen: [103, 35, 52], kidney: [131, 52, 39], pancreas: [178, 143, 106],
    adrenal: [204, 144, 57], thyroid: [138, 57, 45], prostate: [184, 132, 115], gallbladder: [64, 94, 59],
    heart: [121, 33, 37], muscle: [117, 34, 35], bone: [223, 212, 182], lung: [212, 139, 141],
    gut: [198, 142, 128], bladder: [213, 171, 162], artery: [180, 65, 60], vein: [78, 67, 122],
    nerve: [223, 209, 172], brain: [213, 178, 168], other: [189, 148, 134],
  },
  coloured: {
    liver: [150, 60, 50], spleen: [130, 50, 70], kidney: [170, 80, 70], pancreas: [225, 185, 140],
    adrenal: [215, 170, 80], thyroid: [160, 80, 65], prostate: [205, 160, 140], gallbladder: [95, 125, 65],
    heart: [140, 50, 45], muscle: [180, 70, 70], bone: [230, 220, 195], lung: [225, 150, 160],
    gut: [210, 150, 130], bladder: [225, 195, 185], artery: [185, 60, 58], vein: [80, 72, 135],
    nerve: [235, 220, 175], brain: [215, 180, 175], other: [200, 170, 150],
  },
}

/** An organ's colour on the slices: its tissue's colour in the model on screen. */
function labelColour(id, style) {
  const name = labelEntry(id)?.name ?? ''
  return (TISSUE_COLOURS[style] ?? TISSUE_COLOURS.textured)[tissueOf(name)]
}

/**
 * Downloads one result file from the server, through the app. `progress(received, total)` is told how far
 * it has got (`total` is 0 when unknown). Stops (and stops the download) as soon as the load is no longer
 * wanted, or `signal` says the other downloads of the result failed.
 */
async function download(url, what, job, progress, signal) {
  // WebKit reports a lost connection only as "Load failed", which says nothing useful.
  const lost = () => new Error(`The download of ${what} stopped: the connection to the server was lost. Check that the server is still running, then try again.`)
  let response
  try {
    response = await fetch(url, { signal })
  } catch {
    throw lost()
  }
  if (!response.ok) throw new Error((await response.text()) || `Couldn't download ${what} (error ${response.status}).`)
  const total = Number(response.headers.get('Content-Length')) || 0
  const reader = response.body.getReader()
  // With the size known, the pieces go straight into one buffer, so a big file isn't held twice.
  let bytes = new Uint8Array(total)
  const parts = []
  let received = 0, written = 0
  progress(0, total)
  for (;;) {
    if (job.id !== currentLoad || signal?.aborted) {
      reader.cancel()
      throw new Superseded()
    }
    let chunk
    try {
      chunk = await reader.read()
    } catch {
      if (job.id !== currentLoad) throw new Superseded()
      throw lost()
    }
    const { done, value } = chunk
    if (done) break
    if (!parts.length && written + value.length <= bytes.length) {
      bytes.set(value, written)
      written += value.length
    } else {
      parts.push(value)
    } // more than announced (or no size given): joined at the end
    received += value.length
    progress(received, total)
  }
  if (parts.length) {
    const joined = new Uint8Array(received)
    joined.set(bytes.subarray(0, written))
    let offset = written
    for (const part of parts) {
      joined.set(part, offset)
      offset += part.length
    }
    bytes = joined
  }
  // fewer bytes than announced: only what arrived
  return received === bytes.length ? bytes.buffer : bytes.slice(0, received).buffer
}

/**
 * The organs in a label map: for each label id, its name, colour, the volume the server measured
 * (when its label table says), and a point inside it that "go to" moves the crosshair to (its
 * centre, or the nearest voxel of it for curved ones). `style` is the model's, for the colours.
 */
function findOrgans(vol, style) {
  const [, nx, ny, nz] = vol.hdr.dims
  const img = vol.img
  // One pass over every voxel (a big CT has over 100 million). Whole-number label maps (the server's) are
  // read as they are; only a map stored as decimals needs rounding. Label ids are counted up to the
  // highest one found, read from the voxels: NiiVue's global_max can fall short of it, which would leave
  // that organ out of the list, uncoloured on the slices and impossible to hide.
  const whole = img instanceof Uint8Array || img instanceof Int8Array || img instanceof Uint16Array || img instanceof Int16Array
  const MAX_LABEL = 65535
  let size = whole && img instanceof Uint8Array ? 256 : 1024
  let count = new Float64Array(size), sumX = new Float64Array(size), sumY = new Float64Array(size), sumZ = new Float64Array(size)
  const grow = (needed) => {
    const bigger = Math.min(MAX_LABEL + 1, Math.max(needed + 1, size * 2))
    const copy = (a) => { const b = new Float64Array(bigger); b.set(a); return b }
    count = copy(count); sumX = copy(sumX); sumY = copy(sumY); sumZ = copy(sumZ)
    size = bigger
  }
  let i = 0
  for (let z = 0; z < nz; z++) {
    for (let y = 0; y < ny; y++) {
      for (let x = 0; x < nx; x++) {
        const v = whole ? img[i++] : Math.round(img[i++])
        if (v <= 0) continue
        if (v >= size) {
          if (v > MAX_LABEL) continue // not a label map's value
          grow(v)
        }
        count[v]++
        sumX[v] += x
        sumY[v] += y
        sumZ[v] += z
      }
    }
  }
  let highest = 0
  for (let id = size - 1; id > 0; id--) if (count[id]) { highest = id; break }
  size = highest + 1
  const centre = new Map() // id → voxel [x, y, z]
  const offCentre = new Set() // ids whose centre isn't inside them
  for (let id = 1; id < size; id++) {
    if (!count[id]) continue
    const c = [sumX[id] / count[id], sumY[id] / count[id], sumZ[id] / count[id]].map(Math.round)
    centre.set(id, c)
    if (Math.round(img[c[0] + nx * (c[1] + ny * c[2])]) !== id) offCentre.add(id)
  }
  if (offCentre.size) {
    const best = new Map()
    i = 0
    for (let z = 0; z < nz; z++) {
      for (let y = 0; y < ny; y++) {
        for (let x = 0; x < nx; x++) {
          const v = whole ? img[i++] : Math.round(img[i++])
          if (!offCentre.has(v)) continue
          const [cx, cy, cz] = centre.get(v)
          const d = (x - cx) ** 2 + (y - cy) ** 2 + (z - cz) ** 2
          if (!(best.get(v)?.d <= d)) best.set(v, { d, at: [x, y, z] })
        }
      }
    }
    for (const [id, { at }] of best) centre.set(id, at)
  }
  // voxel → mm with the file's own affine (the voxel order above is the file's)
  const a = vol.hdr.affine
  const toMM = ([x, y, z]) => [0, 1, 2].map((r) => a[r][0] * x + a[r][1] * y + a[r][2] * z + a[r][3])
  const organs = [...centre.keys()].map((id) => {
    const entry = labelEntry(id)
    return {
      id,
      name: labelName(id),
      parent: Number.isInteger(entry?.parent) ? entry.parent : null,
      rgb: labelColour(id, style),
      tissue: tissueOf(entry?.name ?? ''), // which group the app lists it in
      // Only the server's own measurement, from the result's label table; none for older servers.
      millilitres: Number.isFinite(state.result?.labels?.[id]?.ml) ? state.result.labels[id].ml : null,
      mm: toMM(centre.get(id)),
    }
  })
  // Numbers in order: "Right rib 5" before "Right rib 10".
  organs.sort((p, q) => p.name.localeCompare(q.name, undefined, { numeric: true }))
  return { organs, maxId: size - 1 }
}

/** Colours the label overlay: each organ in its colour, hidden ones and the background clear. */
function applyLabelColours() {
  const vol = nv.volumes[1]
  const result = state.result
  if (!vol || !result) return
  const n = Math.max(result.maxId, 1) + 1 // NiiVue needs at least two entries
  const R = new Array(n).fill(0), G = new Array(n).fill(0), B = new Array(n).fill(0), A = new Array(n).fill(0)
  for (const organ of result.organs) {
    ;[R[organ.id], G[organ.id], B[organ.id]] = organ.rgb
    A[organ.id] = result.hidden.has(organ.id) ? 0 : 255
  }
  vol.setColormapLabel({ R, G, B, A })
  vol.opacity = result.labelOpacity
  refreshLabelLayer()
}

/**
 * Redraws only the organ colours over the slices. NiiVue's `updateGLVolume` would also send the whole CT
 * to the GPU again, a big job for a large scan, though only the labels changed.
 */
function refreshLabelLayer() {
  const vol = nv.volumes[1]
  if (!vol) return
  try {
    nv.refreshLayers(vol, 1)
    nv.drawScene()
  } catch (error) {
    log(`Redrawing the labels alone failed, so everything is redrawn: ${error}`)
    nv.updateGLVolume()
  }
}

// Opacity is read when the model is drawn, so changing it needs only a redraw. (NiiVue's
// setMeshProperty would rebuild the whole model and re-upload the scan, for every slider step.)
function applyMeshOpacity() {
  const mesh = nv.meshes[0]
  if (!mesh || !state.result) return
  mesh.opacity = state.result.meshOpacity
  nv.drawScene()
}

// NiiVue bakes the overlay's opacity in when it uploads the volumes to the GPU, which takes a
// moment for a big scan. While the slider moves, only its latest value is applied, once per frame.
let labelOpacityFrame = 0
function applyLabelOpacitySoon() {
  if (labelOpacityFrame) return
  labelOpacityFrame = requestAnimationFrame(() => {
    labelOpacityFrame = 0
    if (state.result && nv.volumes[1]) {
      nv.volumes[1].opacity = state.result.labelOpacity
      refreshLabelLayer()
    }
  })
}

let tissueShader = null

/**
 * Reads the server's table of where each organ is in the model (`GET /viewer/mesh-parts/{job}`):
 * one entry per label, `{label, first_vertex, vertex_count, first_face, face_count}`, in the order the
 * organs were joined. Returns null when the server has none (an older server, say), so the 3D model
 * then always shows every organ, all equally see-through.
 */
async function fetchMeshParts(url) {
  try {
    const response = await fetch(url)
    if (!response.ok) return null
    const parts = await response.json()
    const whole = (n) => Number.isInteger(n) && n >= 0
    const valid = Array.isArray(parts) && parts.length > 0 && parts.every((part) =>
      whole(part?.label) && whole(part.first_face) && whole(part.face_count))
    return valid ? parts : null
  } catch {
    return null
  }
}

/** Whether the table matches the model: its organs' faces, one after another, cover every face. */
function partsFit(parts, triangles) {
  let next = 0
  for (const { first_face, face_count } of parts) {
    if (first_face !== next) return false
    next += face_count
  }
  return next * 3 === triangles.length
}

/** The middle of an organ's corners in the model, which sorts see-through organs from far to near. */
function partCentre(mesh, { first_face, face_count }) {
  const sum = [0, 0, 0]
  const corners = mesh.tris.subarray(first_face * 3, (first_face + face_count) * 3)
  for (const corner of corners) for (let axis = 0; axis < 3; axis++) sum[axis] += mesh.pts[corner * 3 + axis]
  return sum.map((total) => total / Math.max(corners.length, 1))
}

/** How see-through an organ is in 3D, from 0 (gone) to 1 (solid). Missing means solid. */
const organAlpha = (label) => state.result?.organAlpha.get(label) ?? 1

/** The organs drawn in 3D: not hidden, and not slid all the way to clear. */
const visibleParts = () => state.result.parts.filter(({ label }) => !state.result.hidden.has(label) && organAlpha(label) > 0)

// One organ's triangles, from the model's vertex array, already bound.
function drawPart({ first_face, face_count }) {
  nv.gl.drawElements(nv.gl.TRIANGLES, face_count * 3, nv.gl.UNSIGNED_INT, first_face * 12) // 3 uint32 per face
}

// NiiVue has one opacity per model, and all organs share one model, so it is drawn organ by organ (as the
// server's own viewer does): solid organs first, then the see-through ones from far to near, blended and
// without writing depth so they don't hide each other. Their triangles aren't in depth order (folds of one
// organ, organs wrapped round each other), so a surface at the back can land on top of one in front. The
// front-most see-through surface is therefore found and drawn once more over the rest: without that, whole
// sections seem to vanish as soon as an organ is a little less than solid. Hidden organs are left out.
const drawWholeMeshes = nv.drawMesh3D.bind(nv)
nv.drawMesh3D = (...args) => {
  const [isDepthTest = true, globalAlpha = 1, mvp, , normal, is2D = false] = args
  const mesh = nv.meshes[0]
  // Where the model was last drawn, and how, so the organ under the pointer can be found (see `pickModelOrgan`).
  if (mvp && isDepthTest && globalAlpha === 1 && !is2D && !nv.uiData.mouseDepthPicker) {
    lastModelView = { mvp, viewport: nv.gl.getParameter(nv.gl.VIEWPORT) }
  }
  // Without the server's table, or for NiiVue's other passes (x-ray, 2D), NiiVue draws the model itself.
  if (!mesh || !state.result?.parts || !mvp || !isDepthTest || globalAlpha !== 1 || is2D) return drawWholeMeshes(...args)
  if (!mesh.visible || mesh.opacity <= 0) return
  const gl = nv.gl
  const picking = nv.uiData.mouseDepthPicker // NiiVue finding the surface that was double-clicked
  const shader = picking ? nv.pickingMeshShader : nv.meshShaders[mesh.meshShaderIndex]?.shader
  if (!shader) return drawWholeMeshes(...args)
  const alpha = (part) => (picking ? 1 : mesh.opacity * organAlpha(part.label))
  const depth = ({ centre: [x, y, z] }) => mvp[2] * x + mvp[6] * y + mvp[10] * z + mvp[14]
  const visible = visibleParts()
  const solid = visible.filter((part) => alpha(part) >= 1)
  const clear = visible.filter((part) => alpha(part) < 1).sort((a, b) => depth(b) - depth(a))

  shader.use(gl)
  gl.uniformMatrix4fv(shader.uniforms.mvpMtx, false, mvp)
  gl.uniformMatrix4fv(shader.uniforms.normMtx, false, normal)
  gl.enable(gl.DEPTH_TEST)
  gl.depthFunc(gl.LEQUAL)
  gl.enable(gl.CULL_FACE)
  gl.cullFace(gl.BACK)
  gl.bindVertexArray(mesh.vao)

  gl.disable(gl.BLEND)
  gl.depthMask(true)
  gl.uniform1f(shader.uniforms.opacity, 1)
  solid.forEach(drawPart)

  gl.enable(gl.BLEND)
  gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA) // the canvas stays opaque
  const blend = (strength) => (part) => {
    gl.uniform1f(shader.uniforms.opacity, strength(alpha(part)))
    drawPart(part)
  }
  gl.depthMask(false)
  clear.forEach(blend((a) => a / 2))
  gl.colorMask(false, false, false, false) // depth only: where the front-most see-through surface is
  gl.depthMask(true)
  clear.forEach(drawPart)
  gl.colorMask(true, true, true, true)
  gl.depthMask(false)
  // Passes the depth test on that surface alone. With the half above, it ends up exactly as solid as its slider says.
  clear.forEach(blend((a) => a / (2 - a)))

  gl.disable(gl.BLEND)
  gl.depthMask(true)
  gl.bindVertexArray(nv.unusedVAO)
  nv.readyForSync = true
}

/** Shows a downloaded model in the given style, replacing the one on screen. */
async function showMesh(buffer, style) {
  tissueShader ??= addTissueShader(nv)
  // NiiVue may keep the buffer it reads; the kept copy stays untouched.
  const mesh = await NVMesh.readMesh(buffer.slice(0), `${style}.mz3`, nv.gl)
  for (const old of [...nv.meshes]) nv.removeMesh(old)
  tissueShader.setTextured(style === 'textured')
  nv.addMesh(mesh)
  nv.setMeshShader(mesh.id, tissueShader.index)
  applyMeshOpacity()
  if (style === 'textured') {
    tissueShader.loadTextures().catch((error) => log(`Tissue textures not loaded, so the model is drawn in flat colours: ${error}`))
  }
}

// ---- The organ under the pointer -----------------------------------------
//
// In a server result, the organ under the pointer is named next to it: on the slices from the label map, in
// the 3D view from the model. Clicking an organ in the 3D view tells the app, which finds it in the list.
// The 3D picking is the server viewer's (src/server/src/holo/viewer.py): the model is drawn again, off
// screen, into a 3×3 pixel buffer round the pointer, with each pixel holding the vertex drawn there.

let lastModelView = null // { mvp, viewport }: how the model was last drawn on screen

function createPicker(gl) {
  const program = gl.createProgram()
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
  ]
  for (const [type, source] of sources) {
    const shader = gl.createShader(type)
    gl.shaderSource(shader, source)
    gl.compileShader(shader)
    gl.attachShader(program, shader)
    gl.deleteShader(shader)
  }
  gl.linkProgram(program)
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    log(`The organ picker couldn't be set up: ${gl.getProgramInfoLog(program)}`)
    gl.deleteProgram(program)
    return null
  }
  const framebuffer = gl.createFramebuffer()
  const previousDraw = gl.getParameter(gl.DRAW_FRAMEBUFFER_BINDING)
  const previousBuffer = gl.getParameter(gl.RENDERBUFFER_BINDING)
  gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, framebuffer)
  const buffers = [[gl.COLOR_ATTACHMENT0, gl.RGBA32UI], [gl.DEPTH_ATTACHMENT, gl.DEPTH_COMPONENT24]].map(([attachment, format]) => {
    const buffer = gl.createRenderbuffer()
    gl.bindRenderbuffer(gl.RENDERBUFFER, buffer)
    gl.renderbufferStorage(gl.RENDERBUFFER, format, 3, 3)
    gl.framebufferRenderbuffer(gl.DRAW_FRAMEBUFFER, attachment, gl.RENDERBUFFER, buffer)
    return buffer
  })
  const complete = gl.checkFramebufferStatus(gl.DRAW_FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE
  gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, previousDraw)
  gl.bindRenderbuffer(gl.RENDERBUFFER, previousBuffer)
  if (!complete) {
    buffers.forEach((buffer) => gl.deleteRenderbuffer(buffer))
    gl.deleteFramebuffer(framebuffer)
    gl.deleteProgram(program)
    return null
  }
  return { program, framebuffer, mvp: gl.getUniformLocation(program, 'mvp') }
}

let picker // made the first time it's needed; null if it couldn't be
const pickPixels = new Uint32Array(3 * 3 * 4)
const pickMM = new Float32Array(pickPixels.buffer)
const PICK_ORDER = [4, 1, 3, 5, 7, 0, 2, 6, 8] // the centre, then the nearest pixels (for the edges of organs)

/** The organ in the label map at a point in mm, or 0. */
function labelAt(mm) {
  const labels = nv.volumes[1]
  if (!labels || !mm) return 0
  const voxel = labels.mm2vox(mm)
  if (!voxel.every((v, axis) => v >= 0 && v < labels.dimsRAS[axis + 1])) return 0
  return Math.round(labels.getValue(...voxel))
}

/** The organ drawn at this canvas pixel (from the top left) in the 3D view, or 0. */
function pickModelOrgan(px, py) {
  const gl = nv.gl
  const mesh = nv.meshes[0]
  if (!mesh?.visible || mesh.opacity <= 0 || !lastModelView) return 0
  picker ??= createPicker(gl)
  if (!picker) return 0
  const [left, bottom, width, height] = lastModelView.viewport
  const x = Math.floor(px)
  const y = gl.canvas.height - 1 - Math.floor(py)
  if (x < left || y < bottom || x >= left + width || y >= bottom + height) return 0

  const draw = gl.getParameter(gl.DRAW_FRAMEBUFFER_BINDING)
  const read = gl.getParameter(gl.READ_FRAMEBUFFER_BINDING)
  const viewport = gl.getParameter(gl.VIEWPORT)
  const program = gl.getParameter(gl.CURRENT_PROGRAM)
  const vao = gl.getParameter(gl.VERTEX_ARRAY_BINDING)
  const depthFunc = gl.getParameter(gl.DEPTH_FUNC)
  const depthMask = gl.getParameter(gl.DEPTH_WRITEMASK)
  const capabilities = [gl.BLEND, gl.SCISSOR_TEST, gl.DEPTH_TEST, gl.CULL_FACE]
  const enabled = capabilities.map((capability) => gl.isEnabled(capability))

  // The viewport is moved so the pointer's pixel lands in the middle of the 3×3 buffer.
  gl.bindFramebuffer(gl.FRAMEBUFFER, picker.framebuffer)
  gl.viewport(left - x + 1, bottom - y + 1, width, height)
  gl.disable(gl.BLEND)
  gl.disable(gl.SCISSOR_TEST)
  gl.enable(gl.DEPTH_TEST)
  gl.enable(gl.CULL_FACE)
  gl.depthMask(true)
  gl.depthFunc(gl.LEQUAL)
  gl.clearBufferuiv(gl.COLOR, 0, new Uint32Array(4))
  gl.clearBufferfv(gl.DEPTH, 0, [1])
  gl.useProgram(picker.program)
  gl.uniformMatrix4fv(picker.mvp, false, lastModelView.mvp)
  gl.bindVertexArray(mesh.vao)
  if (state.result?.parts) {
    // Faint organs first, then the rest over a fresh depth buffer: the pointer looks through a faint organ
    // to a more solid one behind it, and still finds the faint one where there's nothing else.
    const visible = visibleParts()
    visible.filter(({ label }) => organAlpha(label) < 0.5).forEach(drawPart)
    gl.clearBufferfv(gl.DEPTH, 0, [1])
    visible.filter(({ label }) => organAlpha(label) >= 0.5).forEach(drawPart)
  } else {
    gl.drawElements(gl.TRIANGLES, mesh.indexCount, gl.UNSIGNED_INT, 0)
  }
  gl.readPixels(0, 0, 3, 3, gl.RGBA_INTEGER, gl.UNSIGNED_INT, pickPixels)

  gl.bindVertexArray(vao)
  gl.useProgram(program)
  gl.depthFunc(depthFunc)
  gl.depthMask(depthMask)
  capabilities.forEach((capability, i) => (enabled[i] ? gl.enable(capability) : gl.disable(capability)))
  gl.viewport(...viewport)
  gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, draw)
  gl.bindFramebuffer(gl.READ_FRAMEBUFFER, read)

  for (const pixel of PICK_ORDER) {
    const offset = pixel * 4
    if (!pickPixels[offset]) continue
    let label
    if (state.result?.parts) {
      const vertex = pickPixels[offset] - 1
      label = state.result.parts.find(({ first_vertex, vertex_count }) =>
        vertex >= first_vertex && vertex < first_vertex + vertex_count)?.label ?? 0
    } else {
      label = labelAt(pickMM.subarray(offset + 1, offset + 4)) // without the table: the label map where it was hit
    }
    if (label) return label
  }
  return 0
}

/** The pointer's place on the canvas, in the canvas's own pixels from the top left. */
function canvasPoint({ clientX, clientY }) {
  const rect = canvas.getBoundingClientRect()
  return [(clientX - rect.left) * canvas.width / rect.width, (clientY - rect.top) * canvas.height / rect.height]
}

const in3DView = ([x, y]) => nv.inRenderTile(x, y) >= 0

/** The organ under the pointer on a slice or in the 3D view, or 0. Hidden organs aren't found. */
function organUnder(event) {
  const result = state.result
  if (!result) return 0
  const point = canvasPoint(event)
  let label = 0
  if (in3DView(point)) {
    if (nv.meshes[0]) label = pickModelOrgan(...point)
  } else {
    const frac = nv.canvasPos2frac(point)
    if (frac && frac[0] >= 0) label = labelAt(nv.frac2mm(frac))
  }
  return label > 0 && !result.hidden.has(label) && result.organs.some((organ) => organ.id === label) ? label : 0
}

/** "Liver · 1,520 mL", as in the app's list. */
function organTitle(label) {
  const ml = state.result?.labels?.[label]?.ml
  if (!Number.isFinite(ml)) return labelName(label)
  const volume = ml < 0.05 ? '< 0.1 mL' : `${ml.toLocaleString('en-GB', { maximumFractionDigits: ml < 10 ? 1 : 0, minimumFractionDigits: ml < 10 ? 1 : 0 })} mL`
  return `${labelName(label)} · ${volume}`
}

const organNameTip = document.getElementById('organ-name')
// In the 3D view, finding the organ means drawing the model again and waiting for the graphics card to hand
// back the pixels, so it's done once the pointer rests for a moment, not on every frame while it moves.
const MODEL_HOVER_DELAY = 60 // ms
let hoverEvent = null
let hoverFrame = 0
let hoverTimer = 0

function hideOrganName() {
  cancelAnimationFrame(hoverFrame)
  clearTimeout(hoverTimer)
  hoverFrame = hoverTimer = 0
  organNameTip.hidden = true
}

/** Below and right of the pointer, or on its other side near the window's edges. */
function placeOrganName({ clientX, clientY }) {
  const { offsetWidth: width, offsetHeight: height } = organNameTip
  const left = clientX + 14 + width > innerWidth ? clientX - width - 8 : clientX + 14
  const top = clientY + 18 + height > innerHeight ? clientY - height - 8 : clientY + 18
  organNameTip.style.left = `${Math.max(left, 0)}px`
  organNameTip.style.top = `${Math.max(top, 0)}px`
}

function nameOrgan() {
  hoverFrame = hoverTimer = 0
  const label = organUnder(hoverEvent)
  if (!label) {
    organNameTip.hidden = true
    return
  }
  organNameTip.textContent = organTitle(label)
  organNameTip.hidden = false
  placeOrganName(hoverEvent)
}

/** Names the organ under the pointer: on a slice once per frame, in the 3D view once the pointer rests. */
function nameOrganSoon(event) {
  hoverEvent = event
  if (in3DView(canvasPoint(event))) {
    cancelAnimationFrame(hoverFrame)
    hoverFrame = 0
    clearTimeout(hoverTimer)
    hoverTimer = setTimeout(nameOrgan, MODEL_HOVER_DELAY)
    if (!organNameTip.hidden) placeOrganName(event) // the name follows the pointer meanwhile
  } else if (!hoverFrame) {
    clearTimeout(hoverTimer)
    hoverTimer = 0
    hoverFrame = requestAnimationFrame(nameOrgan)
  }
}

canvas.addEventListener('pointermove', (event) => {
  if (!state.result || event.buttons || event.pointerType === 'touch') return hideOrganName()
  nameOrganSoon(event)
})
// Scrolling moves to another slice, with another organ under the pointer.
canvas.addEventListener('wheel', (event) => { if (state.result && !organNameTip.hidden) nameOrganSoon(event) })
canvas.addEventListener('pointerleave', hideOrganName)

// A press and release in the same place in the 3D view is a click on an organ; anything further turns the view.
let press = null
canvas.addEventListener('pointerdown', (event) => {
  press = event.button === 0 ? event : null
  hideOrganName()
})
canvas.addEventListener('pointercancel', () => { press = null })
canvas.addEventListener('pointerup', (event) => {
  const clicked = press && event.button === 0 && Math.hypot(event.clientX - press.clientX, event.clientY - press.clientY) < 5
  press = null
  if (!clicked || !state.result || !nv.meshes[0]) return
  const point = canvasPoint(event)
  if (!in3DView(point)) return
  const label = pickModelOrgan(...point)
  const shown = label > 0 && !state.result.hidden.has(label) ? label : 0
  native({ type: 'organClicked', id: shown }) // 0: beside the model, which clears the app's selection
})

/**
 * Opens a server result. `files` holds the URLs to download: `ct`, and `labels`, `table` (the label
 * table), `mesh` and `parts` when the result has them; `style` is the mesh style `files.mesh` is in
 * (textured, or coloured for older results). `options` holds the overlay settings.
 */
function loadResult(id, files, style, options) {
  currentLoad = id
  stopConversion?.()
  return enqueue(() => runResultLoad(loadJob(id), files, style, options))
}

/**
 * Downloads a result's files all at once (the server sends them uncompressed, so they are big), with one
 * progress message for all of them. If one fails, the others stop.
 */
async function downloadResult(files, job, report) {
  const progress = {}
  let shown = -1
  const track = (name) => (received, total) => {
    progress[name] = { received, total }
    const all = Object.values(progress)
    const got = all.reduce((sum, p) => sum + p.received, 0)
    if (all.every((p) => p.total > 0)) {
      const percent = Math.min(100, Math.floor((got / all.reduce((sum, p) => sum + p.total, 0)) * 100))
      if (percent >= shown + 5 || (percent === 100 && shown !== 100)) {
        shown = percent
        report(`Downloading the results… ${percent}%`)
      }
    } else if (got - shown >= 10_000_000) {
      shown = got
      report(`Downloading the results… ${Math.round(got / 1_000_000)} MB`)
    }
  }
  report('Downloading the results…')
  const stop = new AbortController()
  // The two tables are small. Neither fails the load.
  const partsTable = files.mesh && files.parts ? fetchMeshParts(files.parts) : null
  const namesTable = files.table ? fetchLabelTable(files.table) : null
  try {
    const [ct, labels, mesh] = await Promise.all([
      download(files.ct, 'the scan', job, track('ct'), stop.signal),
      files.labels ? download(files.labels, 'the organ labels', job, track('labels'), stop.signal) : null,
      files.mesh ? download(files.mesh, 'the 3D model', job, track('mesh'), stop.signal) : null,
    ])
    return { ct, labels, mesh, parts: mesh ? await partsTable : null, names: await namesTable }
  } catch (error) {
    stop.abort()
    throw error
  }
}

async function runResultLoad(job, files, style, options) {
  try {
    job.check()
    const started = performance.now()
    clearVolumes()
    nv.updateGLVolume()
    const report = (message) => job.send({ type: 'progress', message })
    // A result shown a moment ago is still in memory: no need to download it again.
    const key = options.cacheKey ? `result|${options.cacheKey}` : null
    let downloaded = key ? kept(key) : null
    const fromMemory = downloaded !== null
    if (!downloaded) {
      downloaded = await downloadResult(files, job, report)
      if (key) {
        const bytes = [downloaded.ct, downloaded.labels, downloaded.mesh].reduce((sum, b) => sum + (b?.byteLength ?? 0), 0)
        keep(key, downloaded, bytes)
      }
    }
    // NiiVue gets its own copies of what is kept, so the kept ones stay untouched.
    const ownCopy = (buffer) => (buffer && key && recentVolumes.has(key) ? buffer.slice(0) : buffer)
    const ct = ownCopy(downloaded.ct)
    const labels = ownCopy(downloaded.labels)
    const { mesh, parts, names } = downloaded
    await bundledLabelsLoaded
    job.check()

    report(fromMemory ? 'Showing the results…' : 'Uploading to GPU…')
    await nv.loadFromArrayBuffer(ct, 'ct.nii')
    if (labels && job.id === currentLoad) {
      await nv.loadFromArrayBuffer(labels, 'labels.nii')
      // Marked as a label map, NiiVue looks each id up exactly (and leaves 0 clear). Otherwise it
      // treats the ids as brightness and the background picks up the first organ's colour.
      if (nv.volumes[1]) nv.volumes[1].hdr.intent_code = 1002 // NIFTI_INTENT_LABEL
    }
    if (job.id !== currentLoad) {
      clearVolumes()
      nv.updateGLVolume()
      return
    }
    const vol = nv.volumes[0]
    if (!vol) throw new Error("NiiVue could not read the server's scan.")
    report('Finding the organs…')
    if (files.table && !names) log("The result's label table couldn't be read, so the app's own copy of the names is used")
    state.result = {
      organs: [],
      maxId: 0,
      labels: names, // the result's own names and volumes, or null (older servers)
      hidden: new Set(options.hidden ?? []),
      organAlpha: new Map(Object.entries(options.organOpacity ?? {}).map(([id, alpha]) => [Number(id), alpha])),
      labelOpacity: options.labelOpacity ?? 0.5,
      meshOpacity: options.meshOpacity ?? 1,
      parts: null, // where each organ is in the model, so organs can be hidden and faded one by one in 3D
    }
    if (nv.volumes[1]) Object.assign(state.result, findOrgans(nv.volumes[1], style || 'textured'))
    if (mesh) {
      await showMesh(mesh, style)
      job.check()
      const model = nv.meshes[0]
      if (parts && model && partsFit(parts, model.tris)) {
        for (const part of parts) part.centre = partCentre(model, part)
        state.result.parts = parts
        nv.drawScene()
      } else if (parts) {
        log("The server's table of organs doesn't match its 3D model, so organs can't be hidden or faded one by one in 3D")
      }
    }
    applyLabelColours()
    // The 3D view shows the model only (see above). A result without one shows the scan there.
    if (mesh) nv.drawImage3D = () => {}

    const [, x, y, z] = vol.hdr.dims
    const [, sx, sy, sz] = vol.hdr.pixDims
    state.looksLikeCT = vol.global_min < -500 && vol.global_max > 300
    // Soft tissue (level 40, width 400), where the organs are easiest to tell apart.
    state.win2D = state.looksLikeCT ? { min: -160, max: 240 } : { min: vol.cal_min, max: vol.cal_max }
    state.winLoaded = state.win2D
    state.win3D = null
    resetCamera()
    applyView()

    const seconds = ((performance.now() - started) / 1000).toFixed(1)
    job.send({
      type: 'loaded',
      looksLikeCT: state.looksLikeCT,
      valueRange: [vol.global_min, vol.global_max],
      info: `${x}×${y}×${z} voxels · ${sx.toFixed(2)}×${sy.toFixed(2)}×${sz.toFixed(2)} mm · loaded in ${seconds}s`,
      organs: state.result.organs.map(({ id, name, parent, millilitres, tissue }) => ({ id, name, parent, millilitres, tissue })),
      hidesIn3D: state.result.parts !== null,
    })
    reportWindow()
    nv.createOnLocationChange()
    log(`Loaded a server result in ${seconds}s: ${state.result.organs.length} structures${mesh ? `, ${style} model` : ''}${state.result.parts ? `, ${state.result.parts.length} organ parts` : ''}`)
  } catch (error) {
    if (error instanceof Superseded || job.id !== currentLoad) return
    job.send({ type: 'error', message: String(error?.message ?? error) })
  }
}

// ---- View state ----------------------------------------------------------

// NiiVue camera: azimuth 180° looks at the patient's front (anterior).
const FRONT_VIEW = { azimuth: 180, elevation: 15 }

const RENDER_PRESETS = {
  bone: { min: 180, max: 900 },
  skin: { min: -450, max: 600 },
}

// The brightness and contrast sliders send a new window for every step they move. Re-uploading a big
// scan takes a moment, so the scan is redrawn once per frame, with the latest window. The new window
// is reported at once, so the sliders and the status bar don't lag behind.
let viewFrame = 0
function applyViewSoon() {
  applyView({ redraw: false })
  if (viewFrame) return
  viewFrame = requestAnimationFrame(() => {
    viewFrame = 0
    nv.updateGLVolume()
  })
}

/** Applies window, 3D preset and visibility for the current layout. */
function applyView({ redraw = true } = {}) {
  const vol = nv.volumes[0]
  if (!vol) return
  const in3DOnly = state.layout === SLICE_TYPE.RENDER
  let win = state.win2D
  if (in3DOnly) {
    // Bone and Skin are for showing a scan in 3D; a result's 3D view shows its model instead.
    const preset = state.result ? null : RENDER_PRESETS[state.preset]
    if (preset && state.looksLikeCT) win = preset
    else if (state.preset === 'standard' || state.result) win = state.win3D ?? state.win2D
  }
  vol.cal_min = win.min
  vol.cal_max = win.max
  if (redraw) nv.updateGLVolume()
  reportWindow()
}

function applyCutaway() {
  // [depth, azimuth, elevation]; depth 2 = no clipping. The cut faces the camera,
  // so the half nearest the viewer is removed whichever way the volume is turned.
  const az = nv.scene.renderAzimuth ?? 110
  const el = nv.scene.renderElevation ?? 10
  nv.setClipPlane(state.cutaway ? [0, (az + 180) % 360, -el] : [2, 0, 0])
}

// ---- API called from Swift (window.holo.*) -------------------------------
window.holo = {
  loadScan,

  /** Closes the scan: any load still running is dropped, then the viewer is emptied. */
  clearAll() {
    currentLoad = 0
    stopConversion?.()
    return enqueue(() => {
      clearVolumes()
      nv.updateGLVolume()
    })
  },

  setLayout(sliceType) {
    state.layout = sliceType
    nv.setSliceType(sliceType)
    applyView()
  },

  /** Drops what is kept in memory for a scan (all its versions) or a result. */
  forget(key) {
    for (const k of [...recentVolumes.keys()]) {
      if (k === key || k.startsWith(`${key}|`)) recentVolumes.delete(k)
    }
  },

  setTool(mode) {
    state.tool = mode
    // Left-drag does the chosen tool; right-drag always adjusts window/level.
    nv.opts.dragModePrimary = DRAG_MODE[mode] ?? DRAG_MODE.crosshair
    nv.setDragMode(DRAG_MODE.windowing)
  },

  setWindow(center, width) {
    state.win2D = { min: center - width / 2, max: center + width / 2 }
    if (state.layout === SLICE_TYPE.RENDER) state.win3D = state.win2D
    applyViewSoon()
  },

  resetView() {
    if (state.winLoaded) state.win2D = state.winLoaded
    state.win3D = null
    resetCamera()
    applyView()
  },

  setRenderPreset(name) {
    state.preset = name
    applyView()
  },

  async setLighting(amount) {
    state.lighting = amount
    if (nv.volumes.length) await nv.setVolumeRenderIllumination(amount)
  },

  setCutaway(enabled) {
    state.cutaway = enabled
    applyCutaway()
  },

  /** Turns the 3D view to look from one side: `azimuth` 180 is the patient's front, `elevation` 90 the top. */
  setCamera(azimuth, elevation) {
    nv.setRenderAzimuthElevation(azimuth, elevation) // also turns the cut-away with it
  },


  // Server results
  loadResult,

  setLabelOpacity(value) {
    if (!state.result) return
    state.result.labelOpacity = value
    applyLabelOpacitySoon()
  },

  setMeshOpacity(value) {
    if (!state.result) return
    state.result.meshOpacity = value
    applyMeshOpacity()
  },

  /** Hides these organs on the slices, and in the 3D model when the server says where they are in it. */
  setHiddenOrgans(ids) {
    if (!state.result) return
    state.result.hidden = new Set(ids)
    applyLabelColours()
    nv.drawScene()
  },

  /**
   * Sets how solid these organs are in the 3D model, from 0 to 1 (a group's slider sends all its organs).
   * The slices keep the one Slice colours setting. Needs the server's table of where each organ is in the model.
   */
  setOrganOpacity(ids, value) {
    if (!state.result) return
    for (const id of ids) {
      if (value >= 1) state.result.organAlpha.delete(id)
      else state.result.organAlpha.set(id, Math.max(0, value))
    }
    nv.drawScene()
  },

  /** Deletes one measurement line, by the id the app was sent. */
  deleteMeasurement(id) {
    const index = findMeasurement(id)
    if (index < 0) return
    nv.document.completedMeasurements.splice(index, 1)
    nv.drawScene()
    reportMeasurements()
  },

  clearMeasurements,

  /** Moves the crosshair to the middle of a measurement line, so the slice it is on is shown. */
  goToMeasurement(id) {
    const line = nv.document.completedMeasurements[findMeasurement(id)]
    if (!line || !nv.volumes.length) return
    const middle = [0, 1, 2].map((i) => (line.startMM[i] + line.endMM[i]) / 2)
    nv.scene.crosshairPos = nv.mm2frac(middle)
    nv.drawScene()
    nv.createOnLocationChange()
  },

  /** Moves the crosshair into an organ, so every slice view shows it. */
  goToOrgan(id) {
    const organ = state.result?.organs.find((o) => o.id === id)
    if (!organ || !nv.volumes.length) return
    nv.scene.crosshairPos = nv.mm2frac(organ.mm)
    nv.drawScene()
    nv.createOnLocationChange()
  },
}

await nv.attachTo('gl')
nv.setSliceType(SLICE_TYPE.MULTIPLANAR)
window.holo.setTool('crosshair')
native({ type: 'ready' })
