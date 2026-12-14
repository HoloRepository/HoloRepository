// Guards for the viewer page as a whole, outside what NiiVue looks after.

/**
 * Keeps WebKit's own right-click menu off the page. NiiVue blocks it on its canvas only, so a right-click
 * on the border around it would show it, and its Reload item would empty the viewer.
 * Tells the app when the canvas loses its WebGL context (WebKit's graphics process stopped, say): nothing
 * can be drawn any more, so the app loads the page again.
 *
 * @param {EventTarget} page the document
 * @param {EventTarget} canvas the canvas NiiVue draws in
 * @param {(message: object) => void} native posts a message to the app
 */
export function guardPage(page, canvas, native) {
  page.addEventListener('contextmenu', (event) => event.preventDefault())
  canvas.addEventListener('webglcontextlost', (event) => {
    event.preventDefault()
    native({ type: 'contextLost' })
  })
}

/**
 * Starts the page, then tells the app it is ready. If starting fails (WebGL can't be used, say), the app is told
 * why instead, so it can say so and offer to start again, rather than wait for ever.
 *
 * @param {() => Promise<void>} steps what starting the page takes
 * @param {(message: object) => void} native posts a message to the app
 */
export async function startPage(steps, native) {
  try {
    await steps()
  } catch (error) {
    native({ type: 'startFailed', message: String(error?.message ?? error) })
    return
  }
  native({ type: 'ready' })
}
