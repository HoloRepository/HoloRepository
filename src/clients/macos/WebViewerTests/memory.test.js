import { test } from 'node:test'
import assert from 'node:assert/strict'
import { KeptInMemory } from '../WebViewer/memory.js'

const MB = 1024 * 1024

test('the two most recent scans and two most recent results are kept', () => {
  const kept = new KeptInMemory()
  kept.keep('scan-a', 'A', MB)
  kept.keep('scan-b', 'B', MB)
  kept.keep('result|1', 'R1', MB)
  kept.keep('result|2', 'R2', MB)
  assert.equal(kept.get('scan-a'), 'A') // used again: now the newest scan
  kept.keep('scan-c', 'C', MB)
  assert.equal(kept.has('scan-b'), false)
  assert.equal(kept.get('scan-a'), 'A')
  assert.equal(kept.get('scan-c'), 'C')
  kept.keep('result|3', 'R3', MB)
  assert.equal(kept.has('result|1'), false)
  assert.deepEqual(['result|2', 'result|3'].map((key) => kept.has(key)), [true, true])
})

test('everything kept fits one budget', () => {
  const kept = new KeptInMemory({ maxBytes: 10 * MB })
  kept.keep('scan-a', 'A', 4 * MB)
  kept.keep('result|1', 'R1', 4 * MB)
  kept.keep('scan-b', 'B', 4 * MB) // 12 MB: the oldest goes
  assert.equal(kept.has('scan-a'), false)
  assert.equal(kept.has('result|1'), true)
  assert.equal(kept.has('scan-b'), true)
})

test('something bigger than the budget is not kept, nor an older copy of it', () => {
  const kept = new KeptInMemory({ maxBytes: 10 * MB })
  kept.keep('scan-a', 'small', MB)
  kept.keep('scan-a', 'huge', 11 * MB)
  assert.equal(kept.has('scan-a'), false)
  assert.equal(kept.get('scan-a'), null)
})

test("forgetting a scan drops all its versions, and nothing else", () => {
  const kept = new KeptInMemory({ maxScans: 5 })
  kept.keep('abc|content1', 1, 1)
  kept.keep('abc|content2', 2, 1)
  kept.keep('abc', 3, 1)
  kept.keep('abcd|content', 4, 1)
  kept.forget('abc')
  assert.deepEqual(['abc|content1', 'abc|content2', 'abc', 'abcd|content'].map((key) => kept.has(key)), [false, false, false, true])
  assert.equal(KeptInMemory.isResult('result|http://server|job'), true)
  assert.equal(KeptInMemory.isResult('3F2A…|dicom:1.2:4'), false)
})
