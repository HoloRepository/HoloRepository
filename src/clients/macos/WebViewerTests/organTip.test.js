import { test } from 'node:test'
import assert from 'node:assert/strict'
import { tileAt, tipSpot } from '../WebViewer/organTip.js'

const tiles = [
  { leftTopWidthHeight: [0, 0, 100, 80] },
  { leftTopWidthHeight: [100, 0, 100, 80] },
  { leftTopWidthHeight: [0, 80, 200, 120] },
  { leftTopWidthHeight: [0, 0, 0, 0] },
]

test('the tile under the pointer is the one it is inside', () => {
  assert.deepEqual(tileAt(tiles, 10, 10), [0, 0, 100, 80])
  assert.deepEqual(tileAt(tiles, 150, 79), [100, 0, 100, 80])
  assert.deepEqual(tileAt(tiles, 150, 150), [0, 80, 200, 120])
})

test('no tile when the pointer is outside every view', () => {
  assert.equal(tileAt(tiles, 250, 10), null)
  assert.equal(tileAt(tiles, 10, 250), null)
  assert.equal(tileAt([], 1, 1), null)
  assert.equal(tileAt(undefined, 1, 1), null)
})

test('the name sits centred at the bottom of the tile, a gap above its edge', () => {
  const canvas = { left: 10, top: 20, width: 200, height: 200 } // on the page, same size as its pixels
  const spot = tipSpot([100, 0, 100, 80], canvas, { width: 200, height: 200 }, 300, 6)
  assert.deepEqual(spot, { x: 10 + 150, bottom: 300 - (20 + 80) + 6, maxWidth: 88 })
})

test('the spot follows the tile and does not depend on the pointer', () => {
  const canvas = { left: 0, top: 0, width: 100, height: 100 } // half the canvas's own pixels
  const size = { width: 200, height: 200 }
  assert.deepEqual(tipSpot([0, 80, 200, 120], canvas, size, 100, 4), { x: 50, bottom: 4, maxWidth: 92 })
  assert.deepEqual(tipSpot([0, 0, 100, 80], canvas, size, 100, 4), { x: 25, bottom: 100 - 40 + 4, maxWidth: 42 })
})

// The name is centred on the view and no wider than maxWidth, so it stays between the view's edges.
const within = (tile, canvas, size, gap, nameWidth) => {
  const spot = tipSpot(tile, canvas, size, 100, gap)
  const width = Math.min(nameWidth, spot.maxWidth)
  return [spot.x - width / 2, spot.x + width / 2]
}

test('a long name in a narrow view stays inside the view', () => {
  const canvas = { left: 0, top: 0, width: 400, height: 200 }
  const size = { width: 400, height: 200 }
  const [from, to] = within([100, 0, 120, 80], canvas, size, 6, 300)
  assert.ok(from >= 100 && to <= 220)
  assert.equal(tipSpot([100, 0, 120, 80], canvas, size, 100, 6).maxWidth, 108)
})

test('a short name is not narrowed', () => {
  const canvas = { left: 0, top: 0, width: 400, height: 200 }
  const size = { width: 400, height: 200 }
  const [from, to] = within([0, 0, 400, 80], canvas, size, 6, 80)
  assert.equal(to - from, 80)
  assert.equal(tipSpot([0, 0, 400, 80], canvas, size, 100, 6).maxWidth, 388)
  assert.equal(tipSpot([0, 0, 4, 80], canvas, size, 100, 6).maxWidth, 0)
})
