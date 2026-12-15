import { test } from 'node:test'
import assert from 'node:assert/strict'
import { locationText, sliceNumbers } from '../WebViewer/readout.js'

test('slices are counted from 1, in each view', () => {
  const dims = [3, 512, 400, 120]
  assert.deepEqual(sliceNumbers(dims, [0.5, 0.25, 0]), { sagittal: [257, 512], coronal: [101, 400], axial: [1, 120] })
  assert.deepEqual(sliceNumbers(dims, [1, 1.2, -0.1]), { sagittal: [512, 512], coronal: [400, 400], axial: [1, 120] })
  assert.equal(sliceNumbers(undefined, [0, 0, 0]), null)
  assert.equal(sliceNumbers(dims, undefined), null)
})

test('the readout gives the place and the value there', () => {
  const data = { mm: [12.34, -45.66, 7], values: [{ value: -983 }] }
  assert.equal(locationText(data, true), 'x 12.3  y −45.7  z 7.0 mm · −983 HU')
  assert.equal(locationText({ mm: [0, 0, 0], values: [{ value: 0.125 }] }, false), 'x 0.0  y 0.0  z 0.0 mm · 0.13')
  assert.equal(locationText({ mm: [1, 2, 3], values: [] }, true), '')
  assert.equal(locationText({ values: [{ value: 1 }] }, true), '')
  assert.equal(locationText(undefined, true), '')
})

test('in a server result, the organ there is named', () => {
  const data = { mm: [1, 2, 3], values: [{ value: 40 }, { value: 5.9 }] }
  const names = (label) => ({ 6: 'Aorta' })[label] ?? null
  assert.equal(locationText(data, true, names), 'x 1.0  y 2.0  z 3.0 mm · 40 HU · Aorta')
  assert.equal(locationText({ ...data, values: [{ value: 40 }, { value: 0 }] }, true, names), 'x 1.0  y 2.0  z 3.0 mm · 40 HU')
  assert.equal(locationText(data, true, () => null), 'x 1.0  y 2.0  z 3.0 mm · 40 HU') // no result shown
  assert.equal(locationText(data, true), 'x 1.0  y 2.0  z 3.0 mm · 40 HU')
})
