// The server's table of where each organ is in a result's 3D model (`GET /viewer/mesh-parts/{job}`).
// Kept apart from viewer.js, which needs a web page and NiiVue, so the tests can run it on their own.

/**
 * The table, if it is one: one entry per label, `{label, first_face, face_count, …}`, in the order the organs
 * were joined. Null otherwise, so the model then always shows every organ, all equally see-through.
 */
export function readMeshParts(parts) {
  const whole = (n) => Number.isInteger(n) && n >= 0
  const valid = Array.isArray(parts) && parts.length > 0 && parts.every((part) =>
    whole(part?.label) && whole(part.first_face) && whole(part.face_count))
  return valid ? parts : null
}

/** Whether the table matches the model: its organs' faces, one after another, cover every face. */
export function partsFit(parts, triangles) {
  let next = 0
  for (const { first_face, face_count } of parts) {
    if (first_face !== next) return false
    next += face_count
  }
  return next * 3 === triangles.length
}

/** The middle of an organ's corners in the model, which sorts see-through organs from far to near. */
export function partCentre(mesh, { first_face, face_count }) {
  const sum = [0, 0, 0]
  const corners = mesh.tris.subarray(first_face * 3, (first_face + face_count) * 3)
  for (const corner of corners) for (let axis = 0; axis < 3; axis++) sum[axis] += mesh.pts[corner * 3 + axis]
  return sum.map((total) => total / Math.max(corners.length, 1))
}
