import { test } from 'node:test'
import assert from 'node:assert/strict'
import { dragModesFor, zoomOnScroll } from '../WebViewer/tools.js'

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
