// The structures in a server result's label map: their names, tissues and colours, and where they are.
// Kept apart from viewer.js, which needs a web page and NiiVue, so the tests can run them on their own.

// Each organ is coloured on the slices as it looks in the 3D model. The server gives each label a
// tissue from its name (src/server/src/holo/processing/texturing.py, `KEYWORDS` and `tissue_of`), and
// draws all organs of one tissue alike. Checked in order: findings, then vessels, then organs.
export const BONE_WORDS = ['bone', 'vertebrae', 'rib', 'humerus', 'scapula', 'clavicula', 'femur', 'hip', 'sacrum', 'skull', 'sternum', 'cartilage']
export const TISSUE_WORDS = [
  [['tumor', 'cyst', 'mass', 'lesion', 'cancer'], 'other'],
  [['artery', 'aorta', 'trunk'], 'artery'],
  [['vein', 'vena', 'vessel'], 'vein'],
  [['liver', 'hepatic'], 'liver'],
  [['kidney'], 'kidney'],
  [['spleen'], 'spleen'],
  [BONE_WORDS, 'bone'],
  [['heart'], 'heart'],
  [['gluteus', 'autochthon', 'iliopsoas'], 'muscle'],
  [['lung'], 'lung'],
  [['gallbladder'], 'gallbladder'],
  [['bladder'], 'bladder'],
  [['stomach', 'duodenum', 'bowel', 'colon', 'esophagus', 'rectum'], 'gut'],
  [['pancreas'], 'pancreas'],
  [['adrenal'], 'adrenal'],
  [['thyroid'], 'thyroid'],
  [['prostate'], 'prostate'],
  [['brain'], 'brain'],
  [['spinal cord'], 'nerve'],
]

export function tissueOf(name) {
  const words = name.toLowerCase()
  return TISSUE_WORDS.find(([keys]) => keys.some((key) => words.includes(key)))?.[1] ?? 'other'
}

// Textured models: the average colour of each tissue's texture (textures/<tissue>.jpg).
// Coloured models (older results): the server's flat colour per tissue (`TISSUES` in texturing.py).
export const TISSUE_COLOURS = {
  textured: {
    liver: [130, 50, 38], spleen: [103, 35, 52], kidney: [131, 52, 39], pancreas: [178, 143, 106],
    adrenal: [204, 144, 57], thyroid: [138, 57, 45], prostate: [184, 132, 115], gallbladder: [64, 94, 59],
    heart: [121, 33, 37], muscle: [117, 34, 35], bone: [223, 212, 182], lung: [212, 139, 141],
    gut: [198, 142, 128], bladder: [213, 171, 162], artery: [180, 65, 60], vein: [78, 67, 122],
    nerve: [223, 209, 172], brain: [213, 178, 168], other: [189, 148, 134],
  },
  coloured: {
    liver: [150, 60, 50], spleen: [130, 50, 70], kidney: [170, 80, 70], pancreas: [225, 185, 140],
    adrenal: [215, 170, 80], thyroid: [160, 80, 65], prostate: [205, 160, 140], gallbladder: [95, 125, 65],
    heart: [140, 50, 45], muscle: [180, 70, 70], bone: [230, 220, 195], lung: [225, 150, 160],
    gut: [210, 150, 130], bladder: [225, 195, 185], artery: [185, 60, 58], vein: [80, 72, 135],
    nerve: [235, 220, 175], brain: [215, 180, 175], other: [200, 170, 150],
  },
}

/** A label's entry: from the result's own label table when it has one, else from the app's copy of the names. */
export function labelEntry(id, table, bundled) {
  return table?.[id] ?? bundled?.[id]
}

/** A label's name as shown, with a capital: "Liver", or "Structure 7" for a label nobody named. */
export function labelName(entry, id) {
  const name = entry?.name ?? `Structure ${id}`
  return name.charAt(0).toUpperCase() + name.slice(1)
}

/** An organ's colour on the slices: its tissue's colour in the model on screen. */
export function labelColour(entry, style) {
  return (TISSUE_COLOURS[style] ?? TISSUE_COLOURS.textured)[tissueOf(entry?.name ?? '')]
}

/** "Liver · 1,520 mL", as in the app's list; just the name when the server didn't measure it. */
export function organTitle(name, ml) {
  if (!Number.isFinite(ml)) return name
  const volume = ml < 0.05 ? '< 0.1 mL' : `${ml.toLocaleString('en-GB', { maximumFractionDigits: ml < 10 ? 1 : 0, minimumFractionDigits: ml < 10 ? 1 : 0 })} mL`
  return `${name} · ${volume}`
}

/**
 * A result's label table (a file the server lists as `label_table`), `{"<id>": {name, parent, ml}}`, with the
 * volume in mL the server measured. Entries without a name are left out; null when none is left.
 */
export function readLabelTable(table) {
  if (!table || typeof table !== 'object' || Array.isArray(table)) return null
  const entries = Object.entries(table).filter(([id, entry]) =>
    /^\d+$/.test(id) && typeof entry?.name === 'string' && entry.name.length > 0)
  return entries.length ? Object.fromEntries(entries) : null
}

/**
 * The organs in a label map: for each label id, its name, colour, the volume the server measured
 * (when its label table says), and a point inside it that "go to" moves the crosshair to (its
 * centre, or the nearest voxel of it for curved ones). `style` is the model's, for the colours. The names come
 * from the result's own label `table` when it has one, else from the app's copy of them (`bundled`).
 */
export function findOrgans(vol, style, table, bundled) {
  const [, nx, ny, nz] = vol.hdr.dims
  const img = vol.img
  // One pass over every voxel (a big CT has over 100 million). Whole-number label maps (the server's) are
  // read as they are; only a map stored as decimals needs rounding. Label ids are counted up to the
  // highest one found, read from the voxels: NiiVue's global_max can fall short of it, which would leave
  // that organ out of the list, uncoloured on the slices and impossible to hide.
  const whole = img instanceof Uint8Array || img instanceof Int8Array || img instanceof Uint16Array || img instanceof Int16Array
  const MAX_LABEL = 65535
  let size = whole && img instanceof Uint8Array ? 256 : 1024
  let count = new Float64Array(size), sumX = new Float64Array(size), sumY = new Float64Array(size), sumZ = new Float64Array(size)
  const grow = (needed) => {
    const bigger = Math.min(MAX_LABEL + 1, Math.max(needed + 1, size * 2))
    const copy = (a) => { const b = new Float64Array(bigger); b.set(a); return b }
    count = copy(count); sumX = copy(sumX); sumY = copy(sumY); sumZ = copy(sumZ)
    size = bigger
  }
  let i = 0
  for (let z = 0; z < nz; z++) {
    for (let y = 0; y < ny; y++) {
      for (let x = 0; x < nx; x++) {
        const v = whole ? img[i++] : Math.round(img[i++])
        if (v <= 0) continue
        if (v >= size) {
          if (v > MAX_LABEL) continue // not a label map's value
          grow(v)
        }
        count[v]++
        sumX[v] += x
        sumY[v] += y
        sumZ[v] += z
      }
    }
  }
  let highest = 0
  for (let id = size - 1; id > 0; id--) if (count[id]) { highest = id; break }
  size = highest + 1
  const centre = new Map() // id → voxel [x, y, z]
  const offCentre = new Set() // ids whose centre isn't inside them
  for (let id = 1; id < size; id++) {
    if (!count[id]) continue
    const c = [sumX[id] / count[id], sumY[id] / count[id], sumZ[id] / count[id]].map(Math.round)
    centre.set(id, c)
    if (Math.round(img[c[0] + nx * (c[1] + ny * c[2])]) !== id) offCentre.add(id)
  }
  if (offCentre.size) {
    const best = new Map()
    i = 0
    for (let z = 0; z < nz; z++) {
      for (let y = 0; y < ny; y++) {
        for (let x = 0; x < nx; x++) {
          const v = whole ? img[i++] : Math.round(img[i++])
          if (!offCentre.has(v)) continue
          const [cx, cy, cz] = centre.get(v)
          const d = (x - cx) ** 2 + (y - cy) ** 2 + (z - cz) ** 2
          if (!(best.get(v)?.d <= d)) best.set(v, { d, at: [x, y, z] })
        }
      }
    }
    for (const [id, { at }] of best) centre.set(id, at)
  }
  // voxel → mm with the file's own affine (the voxel order above is the file's)
  const a = vol.hdr.affine
  const toMM = ([x, y, z]) => [0, 1, 2].map((r) => a[r][0] * x + a[r][1] * y + a[r][2] * z + a[r][3])
  const organs = [...centre.keys()].map((id) => {
    const entry = labelEntry(id, table, bundled)
    return {
      id,
      name: labelName(entry, id),
      parent: Number.isInteger(entry?.parent) ? entry.parent : null,
      rgb: labelColour(entry, style),
      tissue: tissueOf(entry?.name ?? ''), // which group the app lists it in
      // Only the server's own measurement, from the result's label table; none for older servers.
      millilitres: Number.isFinite(table?.[id]?.ml) ? table[id].ml : null,
      mm: toMM(centre.get(id)),
    }
  })
  // Numbers in order: "Right rib 5" before "Right rib 10".
  organs.sort((p, q) => p.name.localeCompare(q.name, undefined, { numeric: true }))
  return { organs, maxId: size - 1 }
}
