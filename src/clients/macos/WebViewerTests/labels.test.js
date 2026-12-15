import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  TISSUE_COLOURS, TISSUE_WORDS, findOrgans, labelColour, labelEntry, labelName, organTitle, readLabelTable, tissueOf,
} from '../WebViewer/labels.js'

test('each structure gets the tissue the server draws it with', () => {
  const tissues = {
    liver: 'liver', 'hepatic vessel': 'vein', aorta: 'artery', 'pulmonary trunk': 'artery', 'inferior vena cava': 'vein',
    'left kidney': 'kidney', 'kidney cyst': 'other', 'liver tumor': 'other', spleen: 'spleen', 'right rib 3': 'bone',
    'vertebrae L1': 'bone', sacrum: 'bone', heart: 'heart', 'gluteus maximus left': 'muscle', 'lung upper lobe left': 'lung',
    gallbladder: 'gallbladder', 'urinary bladder': 'bladder', colon: 'gut', esophagus: 'gut', pancreas: 'pancreas',
    'left adrenal gland': 'adrenal', 'thyroid gland': 'thyroid', prostate: 'prostate', brain: 'brain', 'spinal cord': 'nerve',
    'Heart Atrium Left': 'heart', something: 'other', '': 'other',
  }
  for (const [name, tissue] of Object.entries(tissues)) assert.equal(tissueOf(name), tissue, name)
})

test('every tissue has a colour in both kinds of model', () => {
  const tissues = new Set([...TISSUE_WORDS.map(([, tissue]) => tissue), 'other'])
  for (const style of ['textured', 'coloured']) {
    for (const tissue of tissues) {
      const rgb = TISSUE_COLOURS[style][tissue]
      assert.ok(Array.isArray(rgb) && rgb.length === 3 && rgb.every((c) => c >= 0 && c <= 255), `${style} ${tissue}`)
    }
  }
})

test("names come from the result's own table, then the app's copy", () => {
  const table = { 1: { name: 'liver (from the result)' } }
  const bundled = { 1: { name: 'liver' }, 2: { name: 'kidney' } }
  assert.equal(labelEntry(1, table, bundled).name, 'liver (from the result)')
  assert.equal(labelEntry(2, table, bundled).name, 'kidney')
  assert.equal(labelEntry(2, null, bundled).name, 'kidney')
  assert.equal(labelEntry(3, table, bundled), undefined)
  assert.equal(labelName({ name: 'right kidney' }, 5), 'Right kidney')
  assert.equal(labelName(undefined, 7), 'Structure 7')
})

test("an organ's colour on the slices is its tissue's colour in the model", () => {
  assert.deepEqual(labelColour({ name: 'liver' }, 'textured'), TISSUE_COLOURS.textured.liver)
  assert.deepEqual(labelColour({ name: 'liver' }, 'coloured'), TISSUE_COLOURS.coloured.liver)
  assert.deepEqual(labelColour({ name: 'liver' }, 'new style'), TISSUE_COLOURS.textured.liver)
  assert.deepEqual(labelColour(undefined, 'textured'), TISSUE_COLOURS.textured.other)
})

test('organ titles show the volume the server measured', () => {
  assert.equal(organTitle('Liver', 1520.4), 'Liver · 1,520 mL')
  assert.equal(organTitle('Adrenal gland', 7.26), 'Adrenal gland · 7.3 mL')
  assert.equal(organTitle('Cyst', 0.01), 'Cyst · < 0.1 mL')
  assert.equal(organTitle('Liver', undefined), 'Liver')
  assert.equal(organTitle('Liver', NaN), 'Liver')
})

test('only well-formed label tables are used', () => {
  const table = readLabelTable({ 1: { name: 'liver', ml: 1500 }, 2: { name: '' }, x: { name: 'not an id' }, 3: { parent: 1 }, 4: { name: 'spleen' } })
  assert.deepEqual(Object.keys(table), ['1', '4'])
  assert.equal(table[1].ml, 1500)
  for (const bad of [null, undefined, 'liver', 42, [], [{ name: 'liver' }], {}, { 1: { name: 3 } }]) assert.equal(readLabelTable(bad), null)
})

/** A label map of `size` voxels holding `value(x, y, z)`, 1 mm apart, starting at (10, 20, 30) mm. */
function labelMap(size, value, Array = Uint8Array) {
  const [nx, ny, nz] = size
  const img = new Array(nx * ny * nz)
  let i = 0
  for (let z = 0; z < nz; z++) for (let y = 0; y < ny; y++) for (let x = 0; x < nx; x++) img[i++] = value(x, y, z)
  return { img, hdr: { dims: [3, nx, ny, nz], affine: [[1, 0, 0, 10], [0, 1, 0, 20], [0, 0, 1, 30], [0, 0, 0, 1]] } }
}

test('organs are found with their names, volumes and a point inside each', () => {
  const map = labelMap([10, 10, 10], (x, y, z) => (x < 4 ? 1 : x > 6 && y < 5 ? 5 : x > 6 ? 10 : 0))
  const table = { 1: { name: 'liver', ml: 1520 }, 5: { name: 'right rib 5', parent: 1 }, 10: { name: 'right rib 10' } }
  const { organs, maxId } = findOrgans(map, 'textured', table, {})
  assert.equal(maxId, 10)
  assert.deepEqual(organs.map((o) => o.name), ['Liver', 'Right rib 5', 'Right rib 10']) // numbers in order
  const [liver, rib5] = organs
  assert.equal(liver.millilitres, 1520)
  assert.equal(rib5.millilitres, null)
  assert.equal(rib5.parent, 1)
  assert.equal(liver.parent, null)
  assert.equal(liver.tissue, 'liver')
  assert.equal(rib5.tissue, 'bone')
  assert.deepEqual(liver.rgb, TISSUE_COLOURS.textured.liver)
  assert.deepEqual(liver.mm, [12, 25, 35]) // its centre, voxel (2, 5, 5), in mm
})

test("a curved organ's point is inside it, not at its middle", () => {
  // A C shape: its middle (x 5) is empty.
  const map = labelMap([11, 11, 3], (x, y) => (x <= 1 || y <= 1 || y >= 9 ? 2 : 0))
  const { organs } = findOrgans(map, 'coloured', null, { 2: { name: 'colon' } })
  const [x, y, z] = organs[0].mm.map((v, axis) => v - [10, 20, 30][axis])
  assert.equal(map.img[x + 11 * (y + 11 * z)], 2)
  assert.equal(organs[0].millilitres, null) // the app's copy of the names has no volumes
})

test('label maps stored as decimals or with big ids are read', () => {
  const decimals = labelMap([4, 4, 4], (x) => (x < 2 ? 2.0000001 : 0), Float32Array)
  assert.deepEqual(findOrgans(decimals, 'textured', {}, {}).organs.map((o) => o.id), [2])

  const big = labelMap([4, 4, 4], (x) => (x === 0 ? 3000 : x === 1 ? 7 : 0), Uint16Array)
  const found = findOrgans(big, 'textured', {}, {})
  assert.deepEqual(found.organs.map((o) => o.name), ['Structure 7', 'Structure 3000'])
  assert.equal(found.maxId, 3000)

  const notLabels = labelMap([4, 4, 4], (x) => (x === 0 ? 70000 : x === 1 ? 4 : -1), Float32Array)
  assert.deepEqual(findOrgans(notLabels, 'textured', {}, {}).organs.map((o) => o.id), [4])
})
