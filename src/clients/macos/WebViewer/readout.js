// The text the app shows under the viewer: where the crosshair is, and which slices are shown.
// Kept apart from viewer.js, which needs a web page and NiiVue, so the tests can run it on their own.

/**
 * Which slice the crosshair is on in each view, counted from 1, and how many there are:
 * `{ axial: [12, 240], coronal: [...], sagittal: [...] }`. `dims` is the scan's size turned to the patient's axes,
 * as the views show it (NiiVue's `dimsRAS`); `frac` the crosshair's place, from 0 to 1. Null with no scan open.
 */
export function sliceNumbers(dims, frac) {
  if (!dims || !frac) return null
  const slice = (axis) => {
    const count = dims[axis + 1]
    return [Math.min(Math.max(Math.floor(frac[axis] * count), 0), count - 1) + 1, count]
  }
  return { sagittal: slice(0), coronal: slice(1), axial: slice(2) }
}

/**
 * "x 12.3  y −45.6  z 78.9 mm · −983 HU": the crosshair position and the value under it, from NiiVue's
 * location report. In a server result, followed by the organ there ("· Liver"): `organName(label)` gives
 * its name, or null when no result is shown.
 */
export function locationText(data, looksLikeCT, organName = () => null) {
  const mm = data?.mm
  const value = data?.values?.[0]?.value
  if (!mm || value === undefined) return ''
  const n = (v, digits = 1) => Number(v).toFixed(digits).replace('-', '\u2212')
  const valueText = Number.isInteger(value) ? n(value, 0) : n(value, 2)
  let text = `x ${n(mm[0])}  y ${n(mm[1])}  z ${n(mm[2])} mm · ${valueText}${looksLikeCT ? ' HU' : ''}`
  const label = Math.round(data.values?.[1]?.value ?? 0)
  const name = label > 0 ? organName(label) : null
  if (name) text += ` · ${name}`
  return text
}
