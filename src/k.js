// The letter K from K.glb: four extruded pieces with a small bevel.
// Centred on x and z, standing on y = 0.

// Outline sizes of the four pieces. Their points come first in XY, the bevelled front face follows.
export const LOOPS = [10, 8, 8, 6]
export const XY = [
  -.956, .554, -.219, .951, -.181, .983, .978, 2.451, .974, 2.454, -.419, 1.33,
  -.461, 1.304, -.956, 1.06, -.978, 1.024, -.978, .568, -.463, .754, -.119, .022,
  -.083, 0, .435, 0, .446, .021, -.165, .915, -.201, .924, -.451, .788,
  -.508, .757, -.951, .52, -.973, .483, -.973, .026, -.948, .001, -.702, .001,
  -.671, .025, -.492, .744, -.95, 1.102, -.483, 1.322, -.471, 1.356, -.963, 2.443,
  -.973, 2.441, -.973, 1.116, -.953, .584, -.233, .972, -.953, 1.033, -.447, 1.283,
  -.441, .766, -.093, .025, .413, .025, -.948, .493, -.524, .72, -.187, .903,
  .836, 2.311, -.405, 1.31, -.948, 1.131, -.494, 1.345, -.948, 2.35, -.697, .026,
  -.948, .026, -.195, 1.005,
]
const RIM = LOOPS.reduce((a, b) => a + b)
const RIM_Z = .228, FACE_Z = .253
export const DEPTH = FACE_Z * 2

// Triangles of the front half. The back is its mirror image, the sides join the outlines.
const FRONT = [
  32, 0, 33, 0, 1, 33, 7, 34, 6, 34, 35, 6, 36, 10, 37, 10, 11, 37, 13, 38, 12, 38, 37, 12,
  19, 39, 18, 39, 40, 18, 17, 36, 16, 36, 41, 16, 15, 41, 14, 41, 38, 14, 42, 4, 43, 4, 5, 43,
  34, 8, 32, 8, 9, 32, 44, 26, 45, 26, 27, 45, 29, 46, 28, 46, 45, 28, 46, 30, 44, 30, 31, 44,
  25, 40, 24, 40, 47, 24, 23, 47, 22, 47, 48, 22, 39, 20, 48, 20, 21, 48, 49, 2, 42, 2, 3, 42,
  43, 5, 35, 5, 6, 35, 12, 37, 11, 14, 38, 13, 15, 16, 41, 17, 10, 36, 25, 18, 40, 20, 39, 19,
  9, 0, 32, 8, 34, 7, 28, 45, 27, 31, 26, 44, 1, 2, 33, 2, 49, 33, 23, 24, 47, 30, 46, 29,
  21, 22, 48, 3, 4, 42, 39, 48, 40, 48, 47, 40, 34, 32, 35, 42, 43, 49, 43, 35, 49, 49, 35, 33,
  35, 32, 33, 44, 45, 46, 38, 41, 37, 41, 36, 37,
]

// Unindexed vertices with flat normals: x, y, z, nx, ny, nz.
export function mesh() {
  const at = (i, side) => [XY[i * 2], XY[i * 2 + 1], (i < RIM ? RIM_Z : FACE_Z) * side]
  const out = []
  const tri = (a, b, c) => {
    const u = b.map((v, i) => v - a[i]), w = c.map((v, i) => v - a[i])
    const n = [u[1] * w[2] - u[2] * w[1], u[2] * w[0] - u[0] * w[2], u[0] * w[1] - u[1] * w[0]]
    const l = Math.hypot(...n)
    for (const p of [a, b, c]) out.push(...p, ...n.map(v => v / l))
  }
  for (let i = 0; i < FRONT.length; i += 3) {
    const [a, b, c] = FRONT.slice(i, i + 3)
    tri(at(a, 1), at(b, 1), at(c, 1))
    tri(at(a, -1), at(c, -1), at(b, -1))
  }
  let start = 0
  for (const size of LOOPS) {
    for (let i = 0; i < size; i++) {
      const a = start + i, b = start + (i + 1) % size
      tri(at(a, 1), at(a, -1), at(b, -1))
      tri(at(a, 1), at(b, -1), at(b, 1))
    }
    start += size
  }
  return new Float32Array(out)
}
