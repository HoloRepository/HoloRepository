import { test } from 'node:test'
import assert from 'node:assert/strict'
import { partCentre, partsFit, readMeshParts } from '../WebViewer/meshParts.js'

const parts = [{ label: 1, first_face: 0, face_count: 2 }, { label: 6, first_face: 2, face_count: 1 }]

test("only a well-formed table of the model's organs is used", () => {
  assert.equal(readMeshParts(parts), parts)
  for (const bad of [null, {}, [], 'parts', [{ label: 1, first_face: 0 }], [{ label: -1, first_face: 0, face_count: 1 }],
    [{ label: 1.5, first_face: 0, face_count: 1 }], [null]]) {
    assert.equal(readMeshParts(bad), null, JSON.stringify(bad))
  }
})

test("the table fits a model when its organs' faces cover every face, in order", () => {
  assert.equal(partsFit(parts, new Uint32Array(9)), true)
  assert.equal(partsFit(parts, new Uint32Array(12)), false) // a face nobody has
  assert.equal(partsFit([parts[1], parts[0]], new Uint32Array(9)), false) // out of order
})

test("an organ's centre is the middle of its corners", () => {
  const mesh = {
    pts: new Float32Array([0, 0, 0, 3, 0, 0, 0, 3, 0, 0, 0, 3]),
    tris: new Uint32Array([0, 1, 2, 0, 1, 3]),
  }
  assert.deepEqual(partCentre(mesh, { first_face: 0, face_count: 1 }), [1, 1, 0])
  assert.deepEqual(partCentre(mesh, { first_face: 0, face_count: 2 }), [1, 0.5, 0.5])
  assert.deepEqual(partCentre(mesh, { first_face: 2, face_count: 0 }), [0, 0, 0])
})
