import { test } from 'node:test'
import assert from 'node:assert/strict'
import { ReceivedBytes, scanFileError } from '../WebViewer/downloads.js'

test("a scan's file that can't be read gives the app's reason when it has one", () => {
  const kept = 'This scan is kept in iCloud and isn’t downloaded on this Mac.'
  assert.equal(scanFileError(404, `${kept}\n`), kept)
  for (const text of ['Unreadable', '', undefined]) assert.match(scanFileError(404, text), /^The scan's files couldn't be read\./)
  assert.equal(scanFileError(500, 'whatever'), "Could not read the scan's files (error 500).")
})

const bytes = (...values) => new Uint8Array(values)
const all = (received) => [...new Uint8Array(received.buffer())]

test('pieces of a download of known size are put together in order', () => {
  const received = new ReceivedBytes(5)
  received.add(bytes(1, 2))
  received.add(bytes(3, 4, 5))
  assert.equal(received.count, 5)
  assert.deepEqual(all(received), [1, 2, 3, 4, 5])
})

test('more than announced, or no size given, is all kept', () => {
  const more = new ReceivedBytes(3)
  more.add(bytes(1, 2))
  more.add(bytes(3, 4))
  more.add(bytes(5))
  assert.deepEqual(all(more), [1, 2, 3, 4, 5])
  const unknown = new ReceivedBytes()
  unknown.add(bytes(7, 8))
  unknown.add(bytes(9))
  assert.deepEqual(all(unknown), [7, 8, 9])
})

test('less than announced gives only what arrived', () => {
  const received = new ReceivedBytes(10)
  received.add(bytes(1, 2, 3))
  assert.deepEqual(all(received), [1, 2, 3])
  assert.deepEqual(all(new ReceivedBytes(4)), [])
})
