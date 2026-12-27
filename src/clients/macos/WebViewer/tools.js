// The mouse tools: what each mouse button does in NiiVue.

/**
 * NiiVue's drag modes for a tool: left-drag does the tool, right-drag always changes brightness and contrast.
 *
 * @param {string} tool 'crosshair' (Point), 'pan' or 'measurement'
 * @param {Record<string, number>} modes NiiVue's DRAG_MODE
 * @returns {{ primary: number, secondary: number }}
 */
export function dragModesFor(tool, modes) {
  return { primary: modes[tool] ?? modes.crosshair, secondary: modes.windowing }
}

/**
 * Zooms the 2D views on scroll when `wantsZoom(event)` says so. NiiVue only zooms on scroll when its right-button
 * mode is Pan, so for that one event it is told Pan is active, then right-drag is put back to brightness and
 * contrast. Always back to that, never to what was there before: with fast scrolling a second event can come
 * before the first is put back, and would otherwise leave Pan there for good.
 *
 * @param {EventTarget} canvas the canvas NiiVue draws in
 * @param {{ dragMode: number }} options NiiVue's `opts`
 * @param {Record<string, number>} modes NiiVue's DRAG_MODE
 * @param {(event: object) => boolean} wantsZoom
 * @param {(run: () => void) => void} later runs after NiiVue has handled the event
 */
export function zoomOnScroll(canvas, options, modes, wantsZoom, later = (run) => setTimeout(run)) {
  canvas.addEventListener('wheel', (event) => {
    if (!wantsZoom(event)) return
    options.dragMode = modes.pan
    later(() => { options.dragMode = modes.windowing })
  }, { capture: true })
}

/**
 * Where the 3D model goes after a drag of `dx`, `dy` canvas pixels (right and down) in a 3D view, so it moves with
 * the pointer. `position` is NiiVue's offset of the model in front of the camera, in mm (`nv.position`); NiiVue
 * mirrors x. `view` is the 3D view's size in canvas pixels, NiiVue's `furthestFromPivot` and its 3D zoom
 * (`volScaleMultiplier`).
 *
 * @param {number[]} position [x, y, z] in mm
 * @param {number} dx
 * @param {number} dy
 * @param {{ width: number, height: number, furthestFromPivot: number, zoom: number }} view
 * @returns {number[]}
 */
export function panIn3D(position, dx, dy, { width, height, furthestFromPivot, zoom }) {
  if (!(width > 0 && height > 0 && zoom > 0)) return [...position]
  // NiiVue shows 0.8 × furthestFromPivot / zoom mm each side of the middle, along the shorter side (calculateMvpMatrix).
  const half = (0.8 * furthestFromPivot) / zoom
  const mmPerPixel = width >= height ? (2 * half) / height : (2 * half) / width
  return [position[0] - dx * mmPerPixel, position[1] - dy * mmPerPixel, position[2]]
}
