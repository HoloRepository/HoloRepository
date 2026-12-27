// Where the organ's name is shown: at the bottom of the view the pointer is over.
// Kept apart from viewer.js, which needs a web page and NiiVue, so the tests can run it on their own.

/**
 * The view (slice tile or 3D view) a canvas point is inside, as [left, top, width, height] in canvas pixels,
 * or null. `tiles` are NiiVue's `screenSlices`.
 */
export function tileAt(tiles, x, y) {
  for (const { leftTopWidthHeight: tile } of tiles ?? []) {
    const [left, top, width, height] = tile ?? []
    if (width > 0 && height > 0 && x >= left && x < left + width && y >= top && y < top + height) return tile
  }
  return null
}

/**
 * The name's place on the page for a view: `x` is the middle of the view and `bottom` the distance from the
 * bottom of the window to a point `gap` above the view's bottom edge (both in CSS pixels). `maxWidth` keeps
 * the name inside the view, a `gap` from each side. `canvas` is the canvas's rectangle on the page, `size`
 * its own pixel size.
 */
export function tipSpot([left, top, width, height], canvas, size, windowHeight, gap) {
  const scaleX = canvas.width / size.width
  const scaleY = canvas.height / size.height
  return {
    x: canvas.left + (left + width / 2) * scaleX,
    bottom: windowHeight - (canvas.top + (top + height) * scaleY) + gap,
    maxWidth: Math.max(width * scaleX - 2 * gap, 0),
  }
}
