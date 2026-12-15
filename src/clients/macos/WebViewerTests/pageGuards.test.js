import { test } from 'node:test'
import assert from 'node:assert/strict'
import { guardPage, startPage } from '../WebViewer/pageGuards.js'

/** Something events can be sent to, and an event that remembers whether its default was prevented. */
function target() {
  const listeners = {}
  return {
    addEventListener(type, listener) { listeners[type] = listener },
    send(type) {
      const event = { prevented: false, preventDefault() { this.prevented = true } }
      listeners[type]?.(event)
      return event
    },
  }
}

test('the browser menu never shows on the page', () => {
  const page = target()
  const messages = []
  guardPage(page, target(), (message) => messages.push(message))
  assert.equal(page.send('contextmenu').prevented, true)
  assert.deepEqual(messages, [])
})

test('the app is told when drawing stops working', () => {
  const canvas = target()
  const messages = []
  guardPage(target(), canvas, (message) => messages.push(message))
  assert.equal(canvas.send('webglcontextlost').prevented, true)
  assert.deepEqual(messages, [{ type: 'contextLost' }])
})

test('the app is told the page is ready once it has started', async () => {
  const messages = []
  await startPage(async () => {}, (message) => messages.push(message))
  assert.deepEqual(messages, [{ type: 'ready' }])
})

test('the app is told why the page could not start', async () => {
  const messages = []
  await startPage(async () => { throw new Error('Unable to initialize WebGL2') }, (message) => messages.push(message))
  assert.deepEqual(messages, [{ type: 'startFailed', message: 'Unable to initialize WebGL2' }])
  messages.length = 0
  await startPage(async () => { throw 'no context' }, (message) => messages.push(message))
  assert.deepEqual(messages, [{ type: 'startFailed', message: 'no context' }])
})
