import { test } from 'node:test'
import assert from 'node:assert/strict'
import { dragModesFor, panIn3D, zoomOnScroll } from '../WebViewer/tools.js'

// NiiVue's DRAG_MODE values the app uses.
const modes = { crosshair: 1, windowing: 2, measurement: 3, pan: 4 }

test('left-drag does the tool and right-drag always changes brightness', () => {
  assert.deepEqual(dragModesFor('crosshair', modes), { primary: 1, secondary: 2 })
  assert.deepEqual(dragModesFor('pan', modes), { primary: 4, secondary: 2 })
  assert.deepEqual(dragModesFor('measurement', modes), { primary: 3, secondary: 2 })
  assert.deepEqual(dragModesFor('contrast', modes), { primary: 1, secondary: 2 }) // a tool that no longer exists
})

function canvas() {
  const listeners = {}
  return {
    addEventListener(type, listener) { listeners[type] = listener },
    scroll(event = {}) { listeners.wheel(event) },
  }
}

test('fast scrolling to zoom never leaves right-drag on Pan', () => {
  const page = canvas()
  const options = { dragMode: modes.windowing }
  const waiting = []
  zoomOnScroll(page, options, modes, () => true, (run) => waiting.push(run))
  page.scroll()
  page.scroll() // before the first is put back
  assert.equal(options.dragMode, modes.pan)
  waiting.forEach((run) => run())
  assert.equal(options.dragMode, modes.windowing)
})

test('scrolling that is not for zooming is left to NiiVue', () => {
  const page = canvas()
  const options = { dragMode: modes.windowing }
  zoomOnScroll(page, options, modes, () => false)
  page.scroll()
  assert.equal(options.dragMode, modes.windowing)
})

test('it is put back once NiiVue has handled the event', async () => {
  const page = canvas()
  const options = { dragMode: modes.windowing }
  zoomOnScroll(page, options, modes, () => true)
  page.scroll()
  assert.equal(options.dragMode, modes.pan)
  await new Promise((resolve) => setTimeout(resolve))
  assert.equal(options.dragMode, modes.windowing)
})

// A 3D view 400 px high and 800 px wide, with a scene 100 mm from its centre to its furthest point: NiiVue then
// shows 0.8 × 100 = 80 mm above and below the middle, so 160 mm over 400 px, 0.4 mm per pixel.
const view = { width: 800, height: 400, furthestFromPivot: 100, zoom: 1 }

test('dragging in the 3D view slides the model with the pointer', () => {
  assert.deepEqual(panIn3D([0, 0, 0], 10, 0, view), [-4, 0, 0]) // right on screen: NiiVue mirrors x
  assert.deepEqual(panIn3D([0, 0, 0], 0, 10, view), [0, -4, 0]) // down on screen
  assert.deepEqual(panIn3D([-4, 2, 0], 10, -5, view), [-8, 4, 0]) // adds to where it already is
})

test('panning keeps up with the pointer when zoomed in or in a tall view', () => {
  assert.deepEqual(panIn3D([0, 0, 0], 10, 0, { ...view, zoom: 2 }), [-2, 0, 0]) // twice as close: half the mm
  // Taller than wide: NiiVue fits the width instead, 160 mm over 200 px.
  assert.deepEqual(panIn3D([0, 0, 0], 10, 0, { width: 200, height: 400, furthestFromPivot: 100, zoom: 1 }), [-8, 0, 0])
})

test('a 3D view with no size leaves the model where it is', () => {
  assert.deepEqual(panIn3D([1, 2, 0], 10, 10, { ...view, height: 0 }), [1, 2, 0])
})
