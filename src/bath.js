// Runs the Blood simulation (sim/bath.blood) in a worker, 60 steps a second, and posts the particles.
// It only steps while the page hands buffers back, so a hidden tab costs nothing.
import { BOXES, DEPTH } from './logo.js'
import wasm from './bath.wasm?url'

const VOLUME = 3.3, LEVEL = .45, SHAFT = .625, STEP = 1 / 60   // m³ of blood, how deep it may get, and the way above the ceiling
const GRAVITY = 12, ROUNDS = 20, STIFFNESS = 12, REST = 8, FINE = 8
const SORT = 64   // steps
const BUBBLES = 1536   // the same as in main.js
const SQUARES = 8192   // of the floor, to find bubbles that touch
const DROPS = 4096, LANDED = 512   // drops of the spray in the air, the same as in main.js, and how many of them can land in a step
const FLIP = .96, PULL = .5   // thicker blood: less FLIP, it is for 20,000 particles; streams that hold together better: more PULL
const BED = { height: .15, brake: .4 }   // the floor slows a pool down by this much a second, less and less up to this height in metres
const BOUNCE = .35, DRAG = { radius: .34, grip: .7, top: 8, spray: 1 }   // how hard blood bounces off the ball, how much of it comes along, how fast at most, and how much spray flies
const WILD = { radius: .26, grip: .8, top: 12, spray: 14 }   // the ball of the showcase hits harder
const POUR = { right: .8, left: -.8, pace: .6, z: .4, radius: .17, speed: 2.8, delay: 1 }   // it wanders between right and left, half on the logo, half in front of it
const RUSH = { ...POUR, radius: .23, speed: 3.3 }   // the showcase has no time to lose

const module = fetch(wasm).then(r => r.arrayBuffer()).then(b => WebAssembly.compile(b))
addEventListener('unhandledrejection', e => setTimeout(() => { throw e.reason }))   // the page only hears of errors outside promises
let ball = null, pull = null, ear = null, max = 0, bath, spare = [], due = 0, timer = 0, waiting = false
// Timers wait at least 4 ms, and with many particles there is no time for that. A message to itself comes at once.
const { port1, port2 } = new MessageChannel()
port1.onmessage = tick

onmessage = async ({ data }) => {
  if ('ball' in data) { ball = data.ball; return }
  if ('pull' in data) { pull = data.pull; return }   // gravity and what shakes the phone, in m/s²
  if ('ear' in data) { ear = data.ear; return }   // the audio thread listens at the other end
  if (data.buffer) {
    spare.push(data.buffer)
    if (waiting) { waiting = false; due = performance.now(); tick() }
    return
  }
  clearTimeout(timer)
  bath = null
  const compiled = await module
  max = data.particles
  bath = fill(new WebAssembly.Instance(compiled, {}).exports, data)
  // The page hands these buffers back as soon as it has a picture to show, and the first step waits for that.
  const buffers = [0, 1].map(() => new ArrayBuffer((max + DROPS + LANDED + BUBBLES) * 32))
  spare = []
  waiting = true
  postMessage({ id: bath.id, n: bath.n, cell: bath.cell, shape: bath.shape(), buffers }, buffers)
}

// The cell of the page as a grid with one layer of wall around it. The more particles, the smaller they and the
// cells of the grid are, so the same volume of blood comes in.
function fill(wasm, { tank, eye, hatch, bars, id, particles, rush }) {
  const volume = Math.min(VOLUME, LEVEL * tank[0] * tank[2])   // a narrow cell needs less blood to reach the same level
  const CELL = Math.cbrt(volume * REST / particles)
  const n = tank.map(size => Math.round(size / CELL) + 2)
  const cell = tank.map((size, i) => size / (n[i] - 2))
  const roof = n[1] - 1
  n[1] += Math.round(SHAFT / cell[1])
  const length = Math.ceil(n[0] * n[1] * n[2] / 4) * 4, faces = length * 2   // four at a time
  const half = Math.ceil(n[0] / 8) * 4 * n[1] * n[2] * 2, blocks = half / 4   // the cells of one colour after the other, see `halves`
  const alloc = count => {
    const at = wasm.blood_alloc(count * 4, 16) >>> 0
    if (!at) throw Error('out of wasm memory')
    return at
  }
  const map = [n[0] * FINE + 1, n[1] * FINE + 1], area = map[0] * map[1]
  const shape = alloc(area), boxes = alloc(BOXES.length * 4), scratch = alloc(length)
  let parts = alloc(particles * 8), sorted = alloc(particles * 8)
  const [open, au, av, aw, open1, au1, av1, aw1, moved, full, density, flow] = Array.from({ length: 12 }, () => alloc(length))
  const [u, v, w] = [0, 1, 2].map(() => alloc(faces))
  const push = alloc(half), blood = alloc(half), list = alloc(blocks * 3), block = alloc(blocks * 28)
  const shock = alloc(particles), spray = alloc(DROPS * 8), spots = alloc(LANDED * 8), wet = alloc(length), heard = alloc(8), foam = alloc(BUBBLES * 8), lives = alloc(BUBBLES * 2), links = alloc(BUBBLES + SQUARES)
  new Float32Array(wasm.memory.buffer, boxes, BOXES.length * 4).set(BOXES.flat())
  const [left, right] = [-1, 1].map(side => n[0] / 2 + (hatch.x + side * hatch.width) / cell[0])
  const [back, front] = [-1, 1].map(side => n[2] / 2 + (hatch.z + side * hatch.depth) / cell[2])
  const shaft = [roof, left, right, back, front]
  const grate = [roof + bars.rise / cell[1], bars.radius * 1.3 / cell[0], bars.gap / cell[0], n[0] / 2 + hatch.x / cell[0]]
  const thick = DEPTH / 2 / cell[2]
  wasm.bath_logo(boxes, BOXES.length * 4, shape, area, n[0], n[1], cell[0], cell[1])
  wasm.bath_open(shape, area, thick, open, length, au, length, av, length, aw, length, ...n, ...shaft, ...grate)

  const source = rush ? RUSH : POUR, speed = source.speed / cell[1]
  // Smaller cells smooth the flow less. This makes up for it, so blood is as thick with any number of particles.
  const flip = 1 - (1 - FLIP) * (particles / 20000 * VOLUME / volume) ** (2 / 3)
  const limit = particles & ~3
  let count = 0, owed = 0, steps = 0, held = null, sphere, drops = 0, landed = 0, fury = 0, bubbles = 0

  const toGrid = ([x, y, z]) => [x / cell[0] + n[0] / 2, y / cell[1] + 1, z / cell[2] + n[2] / 2]
  const from = toGrid(eye)
  const towards = at => {
    const ray = at.map((v, i) => v - from[i])
    return ray.map(v => v / Math.hypot(...ray))
  }
  // The ball: where it is, how fast it goes and its size, in cells. It drags blood along and must not jump through it.
  function touch(k) {
    if (!ball) { held = null; return [0, 0, 0, 0, 0, 0, 0] }
    const at = toGrid(ball.at), old = held ?? at
    held = at
    const { radius, grip, top } = ball.alone ? WILD : DRAG
    const speed = at.map((v, i) => (v - old[i]) / STEP), fast = Math.hypot(...speed), slow = Math.min(1, top / cell[0] / (fast + 1e-6))
    fury = Math.max(fury * .96, Math.min(fast * cell[0] / 6, 1))   // blood flies on for a moment after the ball has stopped
    if (fast * cell[0] > .05) {
      const start = at.map((v, i) => v + (old[i] - v) * slow), reach = radius / cell[0], hold = Math.min(grip, fast * cell[0] * .5)
      // A visitor sees no depth, so their ball drags along all that is in front of it and behind it.
      if (ball.alone) wasm.bath_drag(parts, k, ...at, ...speed.map(v => v * slow), reach, hold)
      else wasm.bath_stir(parts, k, ...from, ...towards(start), ...towards(at), reach, STEP, hold)
    }
    return [...at, ...speed.map(v => v * slow), ball.radius / cell[0]]
  }

  return {
    id, n, cell,
    shape: () => ({ size: map, distance: new Float32Array(wasm.memory.buffer, shape, area).map(d => d * cell[1]) }),
    step() {
      // It starts as a trickle, swells, never runs quite evenly, and dies down at the end.
      const t = steps++ * STEP - source.delay
      const swell = Math.min(1, .25 + t * .3) * (.8 + .14 * Math.sin(t * 2.3) * Math.sin(t * .9 + 1) + .1 * Math.sin(t * 17) * Math.sin(t * 7.1))
      const way = .5 + .5 * Math.cos(Math.max(t, 0) * source.pace)
      const x = source.left + (source.right - source.left) * way + .03 * Math.sin(t * 1.3) + .025 * Math.sin(t * 9.7), z = source.z + .05 * Math.sin(t * 1.7 + 2) + .025 * Math.sin(t * 12.1)
      const radius = source.radius * swell * Math.min(1, .3 + (limit - count) / limit * 6) / cell[0]
      if (t > 0) owed += REST * Math.PI * radius ** 2 * speed * STEP
      const room = Math.min(owed & ~3, limit - count)   // they come in fours
      if (room) {
        owed -= room
        wasm.bath_pour(parts + count * 32, room * 8, count, n[0] / 2 + x / cell[0], n[2] / 2 + z / cell[2], radius, speed, STEP, n[1], steps * 4096)
        count += room
      }
      const k = count * 8
      sphere = touch(k)
      if (steps % SORT === 0) {
        wasm.bath_sort(parts, k, sorted, k, scratch, length, ...n);
        [parts, sorted] = [sorted, parts]
      }
      wasm.bath_ball(parts, k, ...sphere, BOUNCE)
      wasm.bath_block(open, length, au, length, av, length, aw, length, open1, length, au1, length, av1, length, aw1, length, moved, length, ...n, ...sphere)
      // Blood clings and comes to rest by how strong gravity is, so it always needs some that points down. The rest is extra.
      const down = pull ? Math.min(Math.max(-pull[1], 3), 36) : GRAVITY
      const gravity = [down / cell[1], ...pull ? [pull[0] / cell[0], (pull[1] + down) / cell[1], pull[2] / cell[2]] : [0, 0, 0]]
      wasm.bath_move(parts, k, shape, area, thick, ...n, STEP, ...gravity, ...shaft, ...grate, BED.height / cell[1], BED.brake)
      wasm.bath_to_grid(parts, k, open1, length, au1, length, av1, length, aw1, length, u, faces, v, faces, w, faces, full, length, density, length, flow, length, blood, half, ...n)
      wasm.bath_pressure(open1, length, au1, length, av1, length, aw1, length, moved, length, density, length, flow, length, blood, half, u, faces, v, faces, w, faces, push, half, list, blocks * 3, block, blocks * 28, ...n, ROUNDS, STIFFNESS)
      wasm.bath_to_particles(parts, k, u, faces, v, faces, w, faces, full, length, shock, particles, ...n, flip, PULL, cell[1])
      bubbles = wasm.bath_bubble(parts, k, shock, particles, foam, BUBBLES * 8, lives, BUBBLES * 2, links, BUBBLES + SQUARES, bubbles, full, length, u, faces, v, faces, w, faces, ...n, cell[1], 20000 / particles, STEP, steps * 1000033, shape, area, thick)
      const flown = wasm.bath_fly(spray, drops * 8, spots + landed * 32, (LANDED - landed) * 8, full, length, wet, length, shape, area, thick, ...n, STEP, ...gravity, ...shaft)
      landed += flown >>> 16
      drops = wasm.bath_burst(parts, k, shock, particles, spray, DROPS * 8, flown & 65535, cell[1], 20000 / particles * (ball?.alone ? 1 + (WILD.spray - 1) * fury : 1), STEP, steps * 1000003)
      return count
    },
    // What there is to hear in the last step. sound.blood says what the numbers mean, most of them go from 0 to about 1.
    hear() {
      const [x, y, , ...speed] = sphere, metres = v => Math.hypot(...v.slice(0, 3)) * cell[0], side = x => (x / n[0] * 2 - 1) * .9
      wasm.bath_hear(parts, count * 8, shock, particles, heard, 8, cell[1], x, y, ball ? .5 / cell[0] : 0)
      const [force, aside, near, falls, around] = new Float32Array(wasm.memory.buffer, heard, 8), one = volume / particles
      const hits = Array.from({ length: landed }, (_, i) => [...new Float32Array(wasm.memory.buffer, spots + i * 32, 8)])
      return {
        news: [(force - near) * one / .035, force ? side(aside / force) : 0, Math.min(around * one / .25, 1), side(x), ball?.glow ?? 0, falls * one / .12, metres(speed) / 5],
        drops: hits.sort((a, b) => b[3] - a[3]).slice(0, 3).map(([x, , z, radius, ...v]) => [side(x), radius, metres(v), z / n[2]]),   // the largest of those that have landed
      }
    },
    // The particles, then the drops in the air, then those that have landed since the last time.
    copy(buffer) {
      const all = { drops, landed, bubbles, time: steps * STEP }, to = new Float32Array(buffer)
      let at = 0
      for (const [from, size] of [[parts, count], [spray, drops], [spots, landed], [foam, bubbles]]) {
        to.set(new Float32Array(wasm.memory.buffer, from, size * 8), at)
        at += size * 8
      }
      landed = 0
      return all
    },
  }
}

function tick() {
  if (!bath) return
  if (!spare.length) { waiting = true; return }
  const began = performance.now()
  if (began - due > 100) due = began
  const count = bath.step()
  const ms = performance.now() - began
  ear?.postMessage(bath.hear())
  const buffer = spare.pop()
  postMessage({ id: bath.id, buffer, count, ...bath.copy(buffer), ms, at: performance.timeOrigin + due }, [buffer])
  due += STEP * 1000
  const rest = due - performance.now()
  if (rest > 4) timer = setTimeout(tick, rest)
  else port2.postMessage(0)
}
