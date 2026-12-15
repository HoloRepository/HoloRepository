// What the viewer keeps in memory to show again at once.
// Kept apart from viewer.js, which needs a web page and NiiVue, so the tests can run it on their own.

/**
 * Converting DICOM and downloading results take a while, so the last few are kept in memory (never on
 * disk) and switching back to one is instant: up to two converted scans and two server results, within
 * one budget for all of them. Anything bigger than the budget isn't kept, to limit memory use.
 * Results are kept under keys starting `result|`.
 */
export class KeptInMemory {
  constructor({ maxScans = 2, maxResults = 2, maxBytes = 400 * 1024 * 1024 } = {}) {
    this.maxScans = maxScans
    this.maxResults = maxResults
    this.maxBytes = maxBytes
    this.entries = new Map() // key → { bytes, value }, oldest first
  }

  static isResult(key) {
    return key.startsWith('result|')
  }

  /** Keeps `value` (of `bytes` bytes), then drops the oldest others until the limits are met again. */
  keep(key, value, bytes) {
    const entries = this.entries
    entries.delete(key)
    if (bytes > this.maxBytes) return
    entries.set(key, { bytes, value })
    let total = 0, scans = 0, results = 0
    for (const [k, v] of entries) {
      total += v.bytes
      if (KeptInMemory.isResult(k)) results++; else scans++
    }
    for (const [oldKey, v] of entries) { // oldest first
      if (total <= this.maxBytes && scans <= this.maxScans && results <= this.maxResults) break
      if (oldKey === key) continue
      const result = KeptInMemory.isResult(oldKey)
      if (total <= this.maxBytes && (result ? results <= this.maxResults : scans <= this.maxScans)) continue
      entries.delete(oldKey)
      total -= v.bytes
      if (result) results--; else scans--
    }
  }

  /** A kept value, marked as just used; null if it isn't kept. */
  get(key) {
    const entry = this.entries.get(key)
    if (!entry) return null
    this.entries.delete(key)
    this.entries.set(key, entry)
    return entry.value
  }

  has(key) {
    return this.entries.has(key)
  }

  /** Drops what is kept for a scan (all its versions, `key|…`) or a result. */
  forget(key) {
    for (const k of [...this.entries.keys()]) {
      if (k === key || k.startsWith(`${key}|`)) this.entries.delete(k)
    }
  }
}
