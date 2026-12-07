// HoloRepository2027 – web viewer glue.
//
// This page runs inside a WKWebView in the macOS app (and can be reused as-is in a
// WebView2 control in the Windows WinUI 3 app). Native code drives it through the
// `window.holo` API below and listens for events posted with `native(...)`.

import { Niivue, SLICE_TYPE, SHOW_RENDER, DRAG_MODE } from './vendor/niivue/niivue.js'
import { Dcm2niix } from './vendor/dcm2niix/index.jpeg.js'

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
})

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
}

nv.onLocationChange = (data) => {
  native({ type: 'location', text: describeLocation(data) })
}

/** "x 12.3  y −45.6  z 78.9 mm · −983 HU": the crosshair position and the value under it. */
function describeLocation(data) {
  const mm = data?.mm
  const value = data?.values?.[0]?.value
  if (!mm || value === undefined) return ''
  const n = (v, digits = 1) => Number(v).toFixed(digits).replace('-', '\u2212')
  const valueText = Number.isInteger(value) ? n(value, 0) : n(value, 2)
  return `x ${n(mm[0])}  y ${n(mm[1])}  z ${n(mm[2])} mm · ${valueText}${state.looksLikeCT ? ' HU' : ''}`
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
    if (state.preset !== 'standard') {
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
  if (response.status === 404) throw new Error("The scan's files couldn't be read. They may have been moved, renamed or deleted, or their drive isn't connected.")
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
  }
  const volumes = outputs.filter((f) => /\.nii(\.gz)?$/i.test(f.name))
  if (volumes.length === 0) throw new Error('dcm2niix could not build a volume from these DICOM files.')
  volumes.sort((a, b) => b.size - a.size) // if a series splits, show the largest part
  return { buffer: await volumes[0].arrayBuffer(), fileName: volumes[0].name }
}

function clearVolumes() {
  while (nv.volumes.length > 0) nv.removeVolumeByIndex(0)
  state.win2D = state.win3D = state.winLoaded = null
}

// Only the newest load may change the volumes. Loads run one after another (NiiVue can't
// cancel one halfway), and each checks it is still `currentLoad` before every change.
let currentLoad = 0           // id of the scan that should be on screen; 0 = none
let volumeQueue = Promise.resolve()

// Converting DICOM takes a while, so the last two converted scans are kept in memory (never on
// disk) and switching back to one is instant. Large scans aren't kept, to limit memory use.
const recentVolumes = new Map() // scan key → { buffer, fileName }
const MAX_KEPT_VOLUMES = 2
const MAX_KEPT_BYTES = 400 * 1024 * 1024

function keepVolume(key, volume) {
  recentVolumes.delete(key)
  if (volume.buffer.byteLength > MAX_KEPT_BYTES) return
  recentVolumes.set(key, volume)
  let total = 0
  for (const v of recentVolumes.values()) total += v.buffer.byteLength
  for (const [oldKey, v] of recentVolumes) {
    if (recentVolumes.size <= MAX_KEPT_VOLUMES && total <= MAX_KEPT_BYTES) break
    recentVolumes.delete(oldKey)
    total -= v.buffer.byteLength
  }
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
    const kept = recentVolumes.get(key)
    if (kept) {
      recentVolumes.delete(key)
      recentVolumes.set(key, kept) // most recently used
      ;({ buffer, fileName } = kept)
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
      info: `${x}×${y}×${z} voxels · ${sx.toFixed(2)}×${sy.toFixed(2)}×${sz.toFixed(2)} mm · loaded in ${seconds}s`,
    })
    reportWindow()
    log(`Loaded ${name} (${format}) in ${seconds}s`)
  } catch (error) {
    if (error instanceof Superseded || job.id !== currentLoad) return // a newer load owns the screen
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

/** Applies window, 3D preset and visibility for the current layout. */
function applyView() {
  const vol = nv.volumes[0]
  if (!vol) return
  const in3DOnly = state.layout === SLICE_TYPE.RENDER
  let win = state.win2D
  if (in3DOnly) {
    if (state.preset === 'standard') win = state.win3D ?? state.win2D
    else if (RENDER_PRESETS[state.preset] && state.looksLikeCT) win = RENDER_PRESETS[state.preset]
  }
  vol.cal_min = win.min
  vol.cal_max = win.max
  nv.updateGLVolume()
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

  forget(key) {
    recentVolumes.delete(key)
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
    applyView()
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
}

await nv.attachTo('gl')
nv.setSliceType(SLICE_TYPE.MULTIPLANAR)
window.holo.setTool('crosshair')
native({ type: 'ready' })
