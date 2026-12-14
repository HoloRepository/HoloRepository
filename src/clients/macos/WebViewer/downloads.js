// Reading the files the viewer downloads through the app.
// Kept apart from viewer.js, which needs a web page and NiiVue, so the tests can run it on their own.

/** Why a scan's file couldn't be read, from the app's reply: its own reason when it knows one (a file kept only in iCloud, say). */
export function scanFileError(status, text) {
  if (status !== 404) return `Could not read the scan's files (error ${status}).`
  const reason = (text ?? '').trim()
  return reason && reason !== 'Unreadable' ? reason : "The scan's files couldn't be read. They may have been moved, renamed or deleted, or their drive isn't connected."
}

/**
 * A download's bytes as they arrive. With the size known (`announced`), the pieces go straight into one buffer,
 * so a big file isn't held twice; pieces past that size (or with no size given) are joined at the end.
 */
export class ReceivedBytes {
  constructor(announced = 0) {
    this.bytes = new Uint8Array(announced)
    this.parts = []
    this.count = 0
    this.written = 0
  }

  add(piece) {
    if (!this.parts.length && this.written + piece.length <= this.bytes.length) {
      this.bytes.set(piece, this.written)
      this.written += piece.length
    } else {
      this.parts.push(piece)
    }
    this.count += piece.length
  }

  /** Everything received, as one ArrayBuffer: only what arrived when it was less than announced. */
  buffer() {
    let bytes = this.bytes
    if (this.parts.length) {
      bytes = new Uint8Array(this.count)
      bytes.set(this.bytes.subarray(0, this.written))
      let offset = this.written
      for (const part of this.parts) {
        bytes.set(part, offset)
        offset += part.length
      }
    }
    return this.count === bytes.length ? bytes.buffer : bytes.slice(0, this.count).buffer
  }
}
