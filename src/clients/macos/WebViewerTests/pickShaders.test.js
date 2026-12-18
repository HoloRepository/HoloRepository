import { test } from 'node:test'
import assert from 'node:assert/strict'
import { PICK_FRAGMENT_SHADER, PICK_VERTEX_SHADER } from '../WebViewer/pickShaders.js'

test('the organ picker uses no per-triangle values, which made WebKit copy the whole model', () => {
  for (const source of [PICK_VERTEX_SHADER, PICK_FRAGMENT_SHADER]) {
    assert.doesNotMatch(source, /\bflat\b/)
    assert.doesNotMatch(source, /gl_VertexID/)
  }
})

test('the organ picker writes the organ it was told and the point hit', () => {
  assert.match(PICK_FRAGMENT_SHADER, /uniform highp uint organ;/)
  assert.match(PICK_FRAGMENT_SHADER, /hit = uvec4\(organ, floatBitsToUint\(mm\)\)/)
  assert.match(PICK_VERTEX_SHADER, /layout\(location = 0\) in vec3 position;/)
})
