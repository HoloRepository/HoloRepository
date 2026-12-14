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
