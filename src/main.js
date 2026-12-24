import { BOXES, DEPTH as LOGO_DEPTH } from './logo.js'
import { LAMP, PARTICLES, showcase } from './showcase.js'
import sceneCode from './scene.wgsl?raw'
import bloodCode from './blood.wgsl?raw'
import ballCode from './ball.wgsl?raw'
import fogCode from './fog.wgsl?raw'
import hatchCode from './hatch.wgsl?raw'
import logoCode from './logo.wgsl?raw'
import sprayCode from './spray.wgsl?raw'
import soundWasm from './sound.wasm?url'
import soundUrl from './sound.js?worker&url'

// The glass is the screen: the cell takes its proportions and the camera looks straight at the back wall.
const HEIGHT = 3, MIN_WIDTH = 2.6, DEPTH = 2, SHAFT = .625   // metres, the shaft is the same as in bath.js
const EYE_DISTANCE = 3.4
const HATCH = [1.15, .62], BARS = { gap: .29, radius: .034, rise: .13 }   // the same as in scene.wgsl
const MAX_PARTICLES = 200000   // for ?particles= in the address, the slider ends sooner
// The voxels of the surface per cell of the simulation, and the weights that blur it, from the middle to one side. In metres
// both blur it the same: larger voxels already do some of that by themselves, so the bell is narrower.
const FINE = { voxels: 4, blur: [.2957, .2247, .0987, .025, .0037], soft: [.3633, .2402, .0695, .0088] }
const COARSE = { voxels: 3, blur: [.4255, .2409, .0437, .0025, .00005], soft: [.4844, .2318, .0254, .0006] }
const MANY = 50000   // particles. From here on COARSE is enough: its voxels are no larger than those of FINE with 20,000
const DROPS = 4096, SPOTS = 8192   // drops of the spray in the air, the same as in bath.js, and spots where some have landed
const BALL = { radius: .11, skin: .4, z: .3, deep: .64 }   // skin: keeps blood off, in grid cells. z: how far in front it floats, and when it is under
const SAMPLES = 4
const HATCH_SAMPLES = 128   // for every pixel of the hatch, a few in every frame
const BARE = ['rgba8unorm', 'rgba8unorm', 'r8unorm', 'rgba16float'], HATCH_PICTURE = Array(3).fill('rgba16float')   // what is worked out once
const LIGHT = [130, 130, 64]   // directions around the ball and distances from it, as in ball.wgsl
const FOG = [96, 48], WIND = .08   // cells from the floor to the ceiling and from the glass to the back wall, and the size of the cells of moving air

// ---- device ----

const canvas = document.querySelector('canvas')
const loader = document.querySelector('#loader')
function fail(text) {
  loader.outerHTML = `<p>${text}</p>`
  throw Error(text)
}
const adapter = await navigator.gpu?.requestAdapter() ?? fail('This demo needs a browser with WebGPU.')
const timed = adapter.features.has('timestamp-query')
const device = await adapter.requestDevice({ requiredFeatures: timed ? ['timestamp-query'] : [] })
const context = canvas.getContext('webgpu')
const canvasFormat = navigator.gpu.getPreferredCanvasFormat()
const format = canvasFormat + '-srgb'
context.configure({ device, format: canvasFormat, viewFormats: [format] })

// Left, bottom, right and top of every box, and half the depth of all of them.
const shapeCode = `const BOX_COUNT = ${BOXES.length};
const BOXES = array(${BOXES.map(box => `vec4f(${box})`)});
const LOGO_DEPTH = ${LOGO_DEPTH / 2};`
const write = ({ voxels, blur, soft }) => device.createShaderModule({ code: [
  shapeCode, `const FINER = ${voxels}.;`, `const BLUR = array(${blur});`, `const SOFT = array(${soft});`,
  sceneCode, hatchCode, logoCode, bloodCode, ballCode, fogCode, sprayCode,
].join('\n') })
const module = write(FINE)

// ---- resources ----

// The particles, in blocks of four as the simulation has them.
const particleBuffer = device.createBuffer({ size: MAX_PARTICLES * 32, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST })
// The spray, see spray.wgsl.
const [dropBuffer, spotBuffer] = [DROPS, SPOTS].map(count => device.createBuffer({ size: count * 32, usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST }))

const scene = new Float32Array(72)
const sceneBuffer = device.createBuffer({ size: scene.byteLength, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST })
const shadowMap = device.createTexture({
  size: [1024, 1024], format: 'depth32float',
  usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING,
})

const { VERTEX, FRAGMENT, COMPUTE } = GPUShaderStage
const sceneLayout = device.createBindGroupLayout({ entries: [{ binding: 0, visibility: VERTEX | FRAGMENT | COMPUTE, buffer: {} }] })
const shadowLayout = device.createBindGroupLayout({ entries: [
  { binding: 0, visibility: FRAGMENT | COMPUTE, texture: { sampleType: 'depth' } },
  { binding: 1, visibility: FRAGMENT | COMPUTE, sampler: { type: 'comparison' } },
] })
const fieldLayout = device.createBindGroupLayout({ entries: [
  { binding: 0, visibility: VERTEX | FRAGMENT | COMPUTE, texture: { viewDimension: '3d' } },
  { binding: 1, visibility: VERTEX | FRAGMENT | COMPUTE, sampler: {} },
  { binding: 2, visibility: VERTEX | FRAGMENT | COMPUTE, texture: {} },
] })
const splatLayout = device.createBindGroupLayout({ entries: [
  { binding: 2, visibility: COMPUTE, buffer: { type: 'read-only-storage' } },
  ...[4, 5, 6, 7].map(binding => ({ binding, visibility: COMPUTE, buffer: { type: 'storage' } })),
  { binding: 8, visibility: COMPUTE, storageTexture: { format: 'rgba16float', viewDimension: '3d' } },
  { binding: 9, visibility: COMPUTE, buffer: { type: 'storage' } },
] })
const fogLayout = device.createBindGroupLayout({ entries: [
  { binding: 0, visibility: FRAGMENT, texture: { viewDimension: '3d' } },
  ...[6, 7, 8].map(binding => ({ binding, visibility: FRAGMENT, texture: {} })),
  ...[9, 10, 11, 12, 13].map(binding => ({ binding, visibility: FRAGMENT, texture: { sampleType: 'unfilterable-float' } })),
  { binding: 14, visibility: FRAGMENT, texture: { viewDimension: '3d' } },
  { binding: 15, visibility: FRAGMENT, buffer: { type: 'read-only-storage' } },
] })
const lightLayout = device.createBindGroupLayout({ entries: [
  { binding: 0, visibility: COMPUTE, storageTexture: { format: 'rgba16float', viewDimension: '3d' } },
  { binding: 1, visibility: COMPUTE, buffer: { type: 'storage' } },
] })
const concreteLayout = device.createBindGroupLayout({ entries: [6, 7, 8, 13].map(binding => ({ binding, visibility: FRAGMENT | COMPUTE, texture: {} })) })
const markLayout = device.createBindGroupLayout({ entries: ['read-only-storage', 'storage'].map((type, i) => ({ binding: 10 + i, visibility: COMPUTE, buffer: { type } })) })
const reachLayout = device.createBindGroupLayout({ entries: [{ binding: 0, visibility: COMPUTE, storageTexture: { format: 'r32float' } }] })
const fogPassLayout = device.createBindGroupLayout({ entries: [
  { binding: 1, visibility: COMPUTE, texture: { viewDimension: '3d' } },
  { binding: 2, visibility: COMPUTE, storageTexture: { format: 'rgba16float', viewDimension: '3d' } },
  { binding: 3, visibility: COMPUTE, texture: { viewDimension: '3d' } },
  { binding: 14, visibility: COMPUTE, texture: { viewDimension: '3d' } },
] })
const windLayout = device.createBindGroupLayout({ entries: [
  { binding: 1, visibility: COMPUTE, texture: { viewDimension: '3d' } },
  { binding: 2, visibility: COMPUTE, storageTexture: { format: 'rgba16float', viewDimension: '3d' } },
  ...[4, 5].map(binding => ({ binding, visibility: COMPUTE, buffer: { type: 'storage' } })),
] })
const particleLayout = device.createBindGroupLayout({ entries: [{ binding: 2, visibility: VERTEX | COMPUTE, buffer: { type: 'read-only-storage' } }] })
const emptyLayout = device.createBindGroupLayout({ entries: [] })
const layout = (...bindGroupLayouts) => device.createPipelineLayout({ bindGroupLayouts })
const emptyGroup = device.createBindGroup({ layout: emptyLayout, entries: [] })
const particleGroup = device.createBindGroup({ layout: particleLayout, entries: [{ binding: 2, resource: { buffer: particleBuffer } }] })
const sceneGroup = device.createBindGroup({ layout: sceneLayout, entries: [{ binding: 0, resource: { buffer: sceneBuffer } }] })
const shadowGroup = device.createBindGroup({ layout: shadowLayout, entries: [
  { binding: 0, resource: shadowMap.createView() },
  { binding: 1, resource: device.createSampler({ compare: 'less', magFilter: 'linear', minFilter: 'linear' }) },
] })

// How far the light of the ball gets through the blood, in all directions, and how much blood sticks to the ball there.
const light = device.createTexture({ size: LIGHT, dimension: '3d', format: 'rgba16float', usage: GPUTextureUsage.STORAGE_BINDING | GPUTextureUsage.TEXTURE_BINDING }).createView()
const smears = device.createBuffer({ size: LIGHT[0] * LIGHT[1] * 4, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST })
const lightGroup = device.createBindGroup({ layout: lightLayout, entries: [{ binding: 0, resource: light }, { binding: 1, resource: { buffer: smears } }] })

// The density of the blood, and the buffers to compute it in.
const linear = device.createSampler({ magFilter: 'linear', minFilter: 'linear' })
const nothing = device.createTexture({ size: [1, 1, 1], dimension: '3d', format: 'rgba16float', usage: GPUTextureUsage.TEXTURE_BINDING }).createView()
let field
function createField(size, shape) {
  field?.texture.destroy()
  field?.outline.destroy()
  field?.buffers.forEach(buffer => buffer.destroy())
  const texture = device.createTexture({ size, dimension: '3d', format: 'rgba16float', usage: GPUTextureUsage.STORAGE_BINDING | GPUTextureUsage.TEXTURE_BINDING })
  const buffers = [0, 1, 2, 3, 4].map(() => device.createBuffer({ size: size[0] * size[1] * size[2] * 4, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST }))
  const outline = device.createTexture({ size: shape.size, format: 'r8snorm', usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST })
  device.queue.writeTexture({ texture: outline }, Int8Array.from(shape.distance, d => Math.max(-1, Math.min(1, d * 2)) * 127), { bytesPerRow: shape.size[0] }, shape.size)
  const storage = [particleBuffer, ...buffers].map((buffer, i) => ({ binding: [2, 4, 5, 6, 7, 9][i], resource: { buffer } }))
  const solidView = { binding: 2, resource: outline.createView() }, sampler = { binding: 1, resource: linear }
  field = {
    size, texture, outline, buffers,
    read: device.createBindGroup({ layout: fieldLayout, entries: [{ binding: 0, resource: texture.createView() }, sampler, solidView] }),
    // The passes that write the field may not read it, so they get another one in its place.
    solid: device.createBindGroup({ layout: fieldLayout, entries: [{ binding: 0, resource: nothing }, sampler, solidView] }),
    write: device.createBindGroup({ layout: splatLayout, entries: [...storage, { binding: 8, resource: texture.createView() }] }),
  }
}

// The light in the fog and the wind that moves it, this frame's and the last one's, and the sum of the light along the view.
let fog
function createFog([width, height]) {
  fog?.textures.forEach(texture => texture.destroy())
  fog?.buffers.forEach(buffer => buffer.destroy())
  const size = [Math.min(256, Math.ceil(FOG[0] * width / height)), FOG[0], FOG[1]]
  const air = [width, height + SHAFT, DEPTH].map(v => Math.ceil(v / WIND))
  const textures = [size, size, size, air, air].map(size => device.createTexture({ size, dimension: '3d', format: 'rgba16float', usage: GPUTextureUsage.STORAGE_BINDING | GPUTextureUsage.TEXTURE_BINDING }))
  const buffers = [16, 4].map(bytes => device.createBuffer({ size: air[0] * air[1] * air[2] * bytes, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST }))
  const [a, b, sum, c, d] = textures.map(texture => texture.createView())
  const pass = (from, to, wind) => device.createBindGroup({ layout: fogPassLayout, entries: [{ binding: 1, resource: from }, { binding: 2, resource: to }, { binding: 3, resource: wind }, { binding: 14, resource: light }] })
  const blow = (from, to) => device.createBindGroup({ layout: windLayout, entries: [{ binding: 1, resource: from }, { binding: 2, resource: to }, ...buffers.map((buffer, i) => ({ binding: 4 + i, resource: { buffer } }))] })
  fog = {
    size, air, textures, buffers, turn: 0, view: sum,
    wind: [blow(c, d), blow(d, c)],
    light: [pass(a, b, c), pass(b, a, c)],
    sum: [pass(b, sum, c), pass(a, sum, c)],
  }
}

// The bare concrete as the camera sees it, and all of it together with the fog.
let concrete, backdrop
// How far the view gets before it comes near blood, for every 8 by 8 pixels.
let reach
function createConcrete(size) {
  concrete?.textures.forEach(texture => texture.destroy())
  concrete?.marks.forEach(buffer => buffer.destroy())
  const usage = GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING
  // The ceiling takes the upper rows of the picture.
  const ceiling = [size[0], Math.ceil(size[1] * DEPTH / (DEPTH + EYE_DISTANCE) / 2)]
  const textures = [...BARE.map(format => ({ size, format })), ...HATCH_PICTURE.map(format => ({ size: ceiling, format }))].map(texture => device.createTexture({ ...texture, usage }))
  const views = textures.map(texture => texture.createView())
  // The blood on it, this frame's and the last one's. What was there before comes from the field, see `mark`.
  const marks = [0, 1].map(() => {
    const buffer = device.createBuffer({ size: size[0] * size[1] * 4, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST, mappedAtCreation: true })
    new Uint32Array(buffer.getMappedRange()).fill(0xffffffff)
    buffer.unmap()
    return buffer
  })
  concrete = {
    size, textures, marks, turn: 0, views: views.slice(0, 4), hatch: views.slice(4), baked: false, samples: 0,
    read: device.createBindGroup({ layout: concreteLayout, entries: [6, 7, 8, 13].map((binding, i) => ({ binding, resource: views[i] })) }),
    mark: [0, 1].map(turn => device.createBindGroup({ layout: markLayout, entries: [1 - turn, turn].map((from, i) => ({ binding: 10 + i, resource: { buffer: marks[from] } })) })),
  }
  reach?.texture.destroy()
  const blocks = size.map(pixels => Math.ceil(pixels / 8))
  const texture = device.createTexture({ size: blocks, format: 'r32float', usage: GPUTextureUsage.STORAGE_BINDING | GPUTextureUsage.TEXTURE_BINDING })
  reach = { blocks, texture, write: device.createBindGroup({ layout: reachLayout, entries: [{ binding: 0, resource: texture.createView() }] }) }
  const seen = [fog.view, ...concrete.views.slice(0, 3), texture.createView(), ...concrete.hatch, concrete.views[3], light]
  backdrop = marks.map(buffer => device.createBindGroup({ layout: fogLayout, entries: [...seen, { buffer }].map((resource, i) => ({ binding: i && 5 + i, resource })) }))
}
function bakeConcrete(encoder) {
  const pass = encoder.beginRenderPass({ colorAttachments: concrete.views.map(view => ({ view, loadOp: 'clear', storeOp: 'store' })) })
  pass.setBindGroup(0, sceneGroup)
  pass.setPipeline(wallBakePipeline)
  pass.draw(30)
  pass.setPipeline(logoBakePipeline)
  pass.draw(14, BOXES.length)
  pass.end()
  concrete.baked = true
}
// Works two more samples into the picture of the hatch, or eight while nobody sees it.
function lightHatch(encoder) {
  const pass = encoder.beginRenderPass({ colorAttachments: concrete.hatch.map(view => ({ view, loadOp: concrete.samples ? 'load' : 'clear', storeOp: 'store' })) })
  pass.setPipeline(hatchPipeline)
  pass.setBindGroup(0, sceneGroup)
  pass.setBindGroup(1, emptyGroup)
  pass.setBindGroup(2, emptyGroup)
  pass.setBindGroup(3, concrete.read)
  for (let i = 0; i < (shown ? 2 : 8); i++) {
    const share = 1 / ++concrete.samples
    pass.setBlendConstant([share, share, share, share])
    pass.draw(3, 1, 0, concrete.samples)
  }
  pass.end()
}

// ---- simulation ----

const status = document.querySelector('output')
const worker = new Worker(new URL('./bath.js', import.meta.url), { type: 'module' })
const blood = { id: 0, count: 0, drops: 0, at: 0, ms: 0, time: 0 }
let logoMap = null   // distance to the outline of the logo, 8 samples per cell
let surface = null   // FINE or COARSE, and the passes that blur it

worker.onerror = e => {
  console.error('simulation:', e.message)
  if (!shown) fail('The simulation could not start.')
}
// The simulation takes a step for every buffer it gets back. It gets none before the first picture, and none in a hidden tab.
let buffers = [], shown = false
function pourOn() {
  if (shown && !document.hidden) buffers.splice(0).forEach(buffer => worker.postMessage({ buffer }, [buffer]))
}
document.addEventListener('visibilitychange', () => {
  finished = 0
  since = performance.now()
  pourOn()
})
worker.onmessage = ({ data }) => {
  if (data.id !== blood.id) return
  if (data.shape) {
    const { n, cell, shape } = data
    createField(n.map(cells => (cells - 2) * surface.voxels), shape)
    logoMap = shape
    scene.set([n[0] / 2, 1, n[2] / 2, cell[0] * .4, ...cell], 44)
    scene[56] = (n[1] - 2) * cell[1]
    buffers = data.buffers
    pourOn()
    return
  }
  const { buffer, count, drops, landed, time, at, ms } = data
  device.queue.writeBuffer(particleBuffer, 0, buffer, 0, count * 32)
  device.queue.writeBuffer(dropBuffer, 0, buffer, count * 32, drops * 32)
  land(new Float32Array(buffer, (count + drops) * 32, landed * 8))
  buffers.push(buffer)
  pourOn()
  Object.assign(blood, { count, drops, time, at, ms: blood.ms + (ms - blood.ms) * (blood.ms ? .05 : 1) })
  scene[54] = count
}
// A new spot takes the place of the oldest one, and that has faded by then.
const spots = { count: 0, times: new Float32Array(SPOTS) }
function land(drops) {
  if (!drops.length) return
  const at = spots.count % SPOTS, fit = drops.subarray(0, (SPOTS - at) * 8), count = fit.length / 8, now = scene[35]
  for (let i = 0; i < count; i++) fit[i * 8 + 7] = now
  spots.times.fill(now, at, at + count)
  device.queue.writeBuffer(spotBuffer, at * 32, fit)
  spots.count += count
  scene[59] = spots.count < SPOTS ? -99 : spots.times[spots.count % SPOTS]
  land(drops.subarray(count * 8))
}
// Twice a second. It counts the pictures the graphics card has finished, not the ones the page has asked for.
let finished = 0, since = 0
const handheld = matchMedia('(pointer: coarse)').matches   // a phone or a tablet
const hint = handheld ? 'drag to stir, tap for light and sound' : 'move to stir, click for light and sound'
function report(now) {
  const fps = finished / (now - since) * 1000
  ease(fps)
  const gpu = clock.ms ? ` · WebGPU ${clock.ms.toFixed(1)} ms<i> a frame</i>` : ''
  status.innerHTML = `<span>${Math.round(fps)} fps · ${blood.count.toLocaleString('en')} particles</span>
    <span>Blood ${blood.ms.toFixed(1)} ms<i> a step</i>${gpu}</span> ${handheld && tapped ? '' : `<em>${hint}</em>`}`
  finished = 0
  since = now
}

// ---- clock: how long the graphics card works on a frame ----

// It measures one picture at a time, every eighth: the next one may start before this one has ended and would overwrite its times.
const clock = { ms: 0, busy: !timed, turn: 0, on: false }
if (timed) {
  clock.queries = device.createQuerySet({ type: 'timestamp', count: 2 })
  clock.times = device.createBuffer({ size: 16, usage: GPUBufferUsage.QUERY_RESOLVE | GPUBufferUsage.COPY_SRC })
  clock.read = device.createBuffer({ size: 16, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ })
}
const stamp = when => clock.on ? { timestampWrites: { querySet: clock.queries, [when + 'OfPassWriteIndex']: when === 'end' ? 1 : 0 } } : {}
async function readClock() {
  clock.busy = true
  await clock.read.mapAsync(GPUMapMode.READ)
  const [from, to] = new BigUint64Array(clock.read.getMappedRange())
  clock.read.unmap()
  const ms = Number(to - from) / 1e6
  if (ms > 0) clock.ms += (ms - clock.ms) * (clock.ms ? .2 : 1)
  clock.busy = false
}

// ---- upscaler: a smaller picture, and FSR 1 fills in the rest. It is only loaded when it is switched on ----

let upscaler, presentPipeline, small, sharp, loading, ratio = 1
const sharpLayout = device.createBindGroupLayout({ entries: [{ binding: 0, visibility: FRAGMENT, texture: {} }] })
async function loadUpscaler() {
  const { UpscalerCore } = await import('@pmndrs/upscaler/core')
  const core = new UpscalerCore({ device })
  core.configure({ displayWidth: canvas.width, displayHeight: canvas.height, path: 'spatial' })
  presentPipeline = await device.createRenderPipelineAsync({
    layout: layout(sceneLayout, sharpLayout),
    vertex: { module, entryPoint: 'screenVertex' },
    fragment: { module, entryPoint: 'presentFragment', targets: [{ format }] },
  })
  await core.prepare()
  upscaler = core
}
const choice = document.querySelector('select')
async function choose() {
  try {
    if (choice.value > 1) await (loading ??= loadUpscaler())
  } catch (e) {
    console.error('upscaler:', e)
    choice.value = 1
  }
  ratio = +choice.value
}
// Less than 45 pictures a second for three seconds, and the next smaller picture is taken. A choice made by hand stays.
let slow = 0, chosen = false
function ease(fps) {
  slow = fps < 45 ? slow + 1 : 0
  if (slow < 6 || chosen || choice.value > 1.5) return
  slow = 0
  choice.selectedIndex++
  choose()
}
choice.addEventListener('change', () => { chosen = true; choose() })
if (handheld) choice.value = 2   // small pixels and little power
const ready = choose()

// ---- pointer: it carries a ball that the blood bounces off, a click makes it glow ----

const ball = { target: null, at: [0, 0, 0], speed: [0, 0, 0], size: 0, on: false, glow: 0 }
function point(e) {
  ball.target = [(e.clientX / canvas.clientWidth - .5) * scene[40], (.5 - e.clientY / canvas.clientHeight) * scene[41]]
}
// A lifted finger points nowhere, so on a touch screen the ball stays where it was for as long as it glows.
let touch = false, tapped = false
canvas.addEventListener('pointerdown', e => {
  touch = e.pointerType === 'touch'
  point(e)
})
canvas.addEventListener('pointermove', point)
canvas.addEventListener('pointerleave', () => { if (!touch || !ball.on) ball.target = null })
canvas.addEventListener('click', e => {
  tapped = true
  ball.on = !ball.on
  if (touch) ball.on ? point(e) : ball.target = null
})

// With ?showcase in the address it follows a way of its own.
const address = new URLSearchParams(location.search), showing = address.has('showcase')
if (showing) document.body.className = 'showcase'

const step = (a, b, x) => { const t = Math.min(1, Math.max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
// Where the ball is when the pointer is at `target`: behind it and inside the cell.
function behind(target, near) {
  const [width, height] = scene.subarray(40)
  const place = z => target.map((v, i) => {
    const room = [width, height][i] / 2 - BALL.radius
    return Math.min(room, Math.max(-room, v * (DEPTH / 2 + EYE_DISTANCE - z) / EYE_DISTANCE)) + i * height / 2
  })
  // Under the surface it comes closer to the glass, or the blood would hide it. In front of the logo it makes way.
  const level = blood.count / 5.7 * scene[48] * scene[49] * scene[50] / (width * DEPTH)
  let z = BALL.z, [x, y] = place(z)
  z += (BALL.deep - z) * step(level + .3, level - .05, y)
  ;[x, y] = place(z)
  const { size, distance } = logoMap
  const logo = distance[Math.round((x / scene[48] + scene[44]) * 8) + Math.round((y / scene[49] + 1) * 8) * size[0]]
  if (logo < near) z = Math.max(z, LOGO_DEPTH / 2 + Math.sqrt(near ** 2 - Math.max(logo, 0) ** 2))
  return [...place(z), z]
}
function moveBall(dt) {
  const { target, at } = ball, { radius } = BALL, skin = BALL.skin * scene[48]
  ball.size += ((target ? 1 : 0) - ball.size) * (1 - Math.exp(-dt * 12))
  ball.glow += ((target && ball.on ? 1 : 0) - ball.glow) * (1 - Math.exp(-dt * 9))
  if (target && logoMap) {
    const fresh = ball.size < .05, ease = fresh ? 1 : 1 - Math.exp(-dt * 30)
    ;(showing ? target : behind(target, radius + skin)).forEach((v, i) => {
      const move = (v - at[i]) * ease
      ball.speed[i] = fresh || !dt ? 0 : move / dt
      at[i] += move
    })
  }
  worker.postMessage({ ball: target && { at: [...at], radius: (radius + skin) * ball.size, alone: showing, glow: ball.glow } })
  scene[57] = radius * ball.size
  scene.set([...at, ball.glow, ...ball.speed], 60)
}

// ---- tilt: gravity follows the phone ----

const GRAVITY = 12   // m/s², the same as in bath.js
const LEAN = { gain: 2, side: 60, front: 35, quiet: 1.2 }   // blood leans more than the phone, so nobody has to turn it far. All but gain in degrees
const SHAKE = { gain: 1.6, quiet: .7, most: 45 }   // in m/s²
const leans = document.querySelector('#tilt')
const held = { on: false, side: 0, front: 0, zero: null, sign: 0, steady: null, shake: [0, 0, 0], at: [0, 0] }
if (!handheld || !window.DeviceMotionEvent) leans.parentElement.remove()

// What the phone feels, with x to the right of the screen, y up and z out of it. Phones do not agree whether that points up or
// down. But whoever looks at the screen holds it so that gravity pulls down or into it.
function feel({ accelerationIncludingGravity: all, acceleration: own }) {
  if (all?.x == null) return
  const angle = (screen.orientation?.angle ?? 0) * Math.PI / 180, cos = Math.cos(angle), sin = Math.sin(angle)
  const turned = ({ x, y, z }) => [x * cos - y * sin, x * sin + y * cos, z]
  const raw = turned(all)
  held.sign ||= raw[1] + raw[2] > 0 ? -1 : 1
  const felt = raw.map(v => v * held.sign)
  held.steady = felt.map((v, i) => held.steady ? held.steady[i] + (v - held.steady[i]) * .1 : v)
  // A phone without a gyroscope cannot tell a shake from gravity. Gravity is what stays.
  const shake = own?.x == null ? felt.map((v, i) => v - held.steady[i]) : turned(own).map(v => v * held.sign)
  const [x, y, z] = felt.map((v, i) => v - shake[i])
  held.side = Math.atan2(x, Math.hypot(y, z)) * 180 / Math.PI
  held.front = Math.atan2(-z, -y) * 180 / Math.PI
  held.zero ??= held.front   // however it is held now, that is upright
  if (Math.hypot(...shake) > Math.hypot(...held.shake)) held.shake = shake   // between two pictures the hardest one counts
  held.on = true
}

// On a computer somebody can shake the window. The cell goes with it and the blood stays behind. The glass is the screen, so in
// the cell that is a matter of metres, and a part of it is plenty. Browsers tell the place late and unevenly, so the cell hangs
// on the window by a spring that does not swing. It ends as still as it began, and so does the push, or blood would fly off.
const SHOVE = { gain: .6, spring: 25, quiet: .3, jump: 1.5 }   // jump: metres
const pane = { at: [0, 0], size: '', behind: [0, 0], speed: [0, 0], given: [0, 0] }
const limit = (v, most) => Math.min(most, Math.max(-most, v))
function shoved(dt) {
  const at = [screenX, -screenY], size = `${innerWidth} ${innerHeight}`
  const way = at.map((v, i) => (v - pane.at[i]) * scene[41] / innerHeight)
  // Another size is another cell, and a window that is somewhere else all at once has not been pushed there.
  const jumps = size !== pane.size || dt >= .1 || Math.hypot(...way) > SHOVE.jump
  Object.assign(pane, { at, size }, jumps && { behind: [0, 0], speed: [0, 0], given: [0, 0] })
  if (jumps) return [0, 0, 0]
  const push = way.map((v, i) => {
    const behind = pane.behind[i] - v, pull = (pane.speed[i] + SHOVE.spring * behind) * dt, fades = Math.exp(-SHOVE.spring * dt)
    pane.behind[i] = (behind + pull) * fades
    pane.speed[i] = (pane.speed[i] - SHOVE.spring * pull) * fades
    const force = limit((-pane.speed[i] * SHOVE.gain - pane.given[i]) / dt, SHAKE.most)
    pane.given[i] += force * dt
    return force
  })
  return Math.hypot(...push) > SHOVE.quiet ? [...push, 0] : [0, 0, 0]
}

function lean(dt) {
  const { on, at } = held
  const past = v => Math.sign(v) * Math.max(0, Math.abs(v) - LEAN.quiet) * LEAN.gain
  const front = on ? (held.front - held.zero + 540) % 360 - 180 : 0
  if (on) held.zero += front * (1 - Math.exp(-dt / 20))   // somebody who leans back stays there, and the blood comes back
  const to = on ? [limit(past(held.side), LEAN.side), limit(past(front) * .7, LEAN.front)] : [0, 0]
  at.forEach((v, i) => { at[i] = Math.abs(to[i]) + Math.abs(v) < .05 ? 0 : v + (to[i] - v) * (1 - Math.exp(-dt * 14)) })
  const [side, far] = at.map(v => v * Math.PI / 180), up = [-Math.sin(side), Math.cos(side) * Math.cos(far), Math.cos(side) * Math.sin(far)]
  let shake = [0, 0, 0]
  if (!handheld && dt) shake = shoved(dt)
  else if (Math.hypot(...held.shake) > SHAKE.quiet) shake = held.shake.map(v => limit(v * SHAKE.gain, SHAKE.most))
  held.shake = held.shake.map(v => v * Math.exp(-dt * 25))
  scene.set(up, 68)
  const pulls = on || at.some(v => v) || shake.some(v => v)
  if (pulls || held.pulls) worker.postMessage({ pull: pulls ? up.map((v, i) => shake[i] - v * GRAVITY) : null, dt })
  held.pulls = pulls
}
async function follow() {
  removeEventListener('devicemotion', feel)
  Object.assign(held, { on: false, zero: null, sign: 0, steady: null, shake: [0, 0, 0] })
  if (!leans.checked) return
  const answer = await Promise.resolve(DeviceMotionEvent.requestPermission?.() ?? 'granted').catch(() => 'denied')
  if (answer === 'granted') addEventListener('devicemotion', feel)
  setTimeout(() => { if (!held.on) leans.checked = false }, answer === 'granted' ? 1000 : 0)   // there may be no sensor
}
leans.addEventListener('click', follow)
// With ?tilt in the address it is on from the start. An iPhone has to ask, and only may right after a tap: the first one on the cell.
if (address.has('tilt') && leans.isConnected) {
  leans.checked = true
  if (DeviceMotionEvent.requestPermission) canvas.addEventListener('click', follow, { once: true })
  else follow()
}

// ---- sound: Blood makes it on the audio thread, which hears of every step straight from the simulation ----

const audible = document.querySelector('[type=checkbox]')
let sound = null
function listen() {
  if (!audible.checked) {
    worker.postMessage({ ear: null })
    sound?.close()
    sound = null
    return
  }
  if (sound) { sound.resume(); return }   // a phone stops it while the page is in the background
  if (navigator.audioSession) navigator.audioSession.type = 'playback'   // or an iPhone in silent mode stays silent
  const audio = sound = new AudioContext()
  audio.resume()
  Promise.all([fetch(soundWasm).then(r => r.arrayBuffer()), audio.audioWorklet.addModule(soundUrl)]).then(([bytes]) => {
    if (audio !== sound) return   // switched off in the meantime
    const { port1, port2 } = new MessageChannel()
    const cell = new AudioWorkletNode(audio, 'cell', { numberOfInputs: 0, outputChannelCount: [2], processorOptions: { bytes } })
    cell.port.postMessage(port1, [port1])
    worker.postMessage({ ear: port2 }, [port2])
    cell.connect(audio.destination)
  })
}
canvas.addEventListener('pointerup', listen)   // browsers stay silent until the first click
audible.addEventListener('change', listen)
document.addEventListener('visibilitychange', () => document.hidden ? sound?.suspend() : sound?.resume())

// ---- pipelines ----

const visible = layout(sceneLayout, shadowLayout, fieldLayout, fogLayout)
const over = srcFactor => ({ color: { srcFactor, dstFactor: 'one-minus-src-alpha' }, alpha: { srcFactor: 'zero', dstFactor: 'one' } })
const average = { srcFactor: 'constant', dstFactor: 'one-minus-constant' }

// Into the picture.
const draw = (name, { vertex = name, buffers, blend, topology, cullMode, depthCompare = 'less', depthWriteEnabled = true } = {}) => device.createRenderPipelineAsync({
  layout: visible,
  vertex: { module, entryPoint: vertex + 'Vertex', buffers },
  fragment: { module, entryPoint: name + 'Fragment', targets: [{ format, blend }] },
  primitive: { topology, cullMode },
  depthStencil: { format: 'depth24plus', depthCompare, depthWriteEnabled },
  multisample: { count: SAMPLES },
})
// A little square for every drop or spot.
const speck = { topology: 'triangle-strip', blend: over('src-alpha'), depthWriteEnabled: false, buffers: [
  { arrayStride: 32, stepMode: 'instance', attributes: [0, 1].map(i => ({ shaderLocation: i, offset: i * 16, format: 'float32x4' })) },
] }
// Into the textures of the bare concrete.
const bake = (name, primitive) => device.createRenderPipelineAsync({
  layout: layout(sceneLayout),
  vertex: { module, entryPoint: name + 'Vertex' },
  fragment: { module, entryPoint: name + 'Bake', targets: BARE.map(format => ({ format })) },
  primitive,
})
// Into the shadow map.
const shade = (entryPoint, { layouts = [], fragment } = {}) => device.createRenderPipelineAsync({
  layout: layout(sceneLayout, ...layouts),
  vertex: { module, entryPoint },
  fragment: fragment && { module, entryPoint: fragment, targets: [] },
  primitive: { topology: 'triangle-strip' },
  depthStencil: { format: 'depth32float', depthCompare: 'less', depthWriteEnabled: true },
})
const computeWith = (module, entryPoints, ...layouts) => entryPoints.map(entryPoint =>
  device.createComputePipelineAsync({ layout: layout(sceneLayout, ...layouts), compute: { module, entryPoint } }))
const compute = (...passes) => computeWith(module, ...passes)
const BLURS = ['blurX', 'blurY', 'blurZ', 'softX', 'softY', 'softZ']

// Light falls on the logo of the loader with the first pipeline that is ready, and blood runs further down with every one.
let made = 0
const counted = pipelines => pipelines.map(async pipeline => {
  await pipeline
  loader.className = 'lit'
  loader.style.setProperty('--level', ++made / (pipelines.length + 1))
  return pipeline
})
// All at once. One after the other they would take five seconds on the first visit.
const [
  logoBakePipeline, wallBakePipeline, hatchPipeline,
  logoPipeline, wallPipeline, bloodPipeline, ballPipeline, streakPipeline, spotPipeline,
  shadowPipeline, dropPipeline, ballShadowPipeline,
  fogLightPipeline, fogSumPipeline, reachPipeline, markPipeline, lightMapPipeline,
  windPushPipeline, windBlowPipeline, windEvenPipeline, windOddPipeline, windFlowPipeline,
  splatPipeline, ...blurPipelines
] = await Promise.all(counted([
  bake('logo', { topology: 'triangle-strip', cullMode: 'back' }),
  bake('wall'),
  device.createRenderPipelineAsync({
    layout: layout(sceneLayout, emptyLayout, emptyLayout, concreteLayout),
    vertex: { module, entryPoint: 'hatchVertex' },
    fragment: { module, entryPoint: 'hatchFragment', targets: HATCH_PICTURE.map(format => ({ format, blend: { color: average, alpha: average } })) },
  }),
  draw('logo', { topology: 'triangle-strip', cullMode: 'back' }),
  draw('wall'),
  draw('blood', { vertex: 'screen', blend: over('src-alpha') }),
  draw('ball', { blend: over('one'), topology: 'triangle-strip', depthWriteEnabled: false }),
  draw('streak', speck),
  draw('spot', { ...speck, depthCompare: 'always' }),
  shade('logoShadowVertex'),
  shade('dropVertex', { layouts: [particleLayout, fieldLayout] }),
  shade('ballShadowVertex', { fragment: 'ballShadowFragment' }),
  ...compute(['fogLight', 'fogSum'], shadowLayout, fieldLayout, fogPassLayout),
  ...compute(['reach'], reachLayout, fieldLayout),
  ...compute(['mark'], markLayout, fieldLayout, concreteLayout),
  ...compute(['lightMap'], lightLayout, fieldLayout),
  ...compute(['windPush'], particleLayout, fieldLayout, windLayout),
  ...compute(['windBlow', 'windEven', 'windOdd', 'windFlow'], emptyLayout, fieldLayout, windLayout),
  ...compute(['splat', ...BLURS], splatLayout, fieldLayout),
])).catch(e => {
  console.error(e)
  fail('This graphics card cannot draw the scene.')
})
FINE.passes = blurPipelines
// Those of COARSE are only made when somebody wants that many particles.
const passesOf = kind => kind.passes ??= Promise.all(computeWith(write(kind), BLURS, splatLayout, fieldLayout))

// ---- frame ----

const calm = matchMedia('(prefers-reduced-motion: reduce)')
let color, depth, room, restart, drawn, last = 0, elapsed = 0

function resize() {
  const dpr = Math.min(devicePixelRatio, 2), limit = device.limits.maxTextureDimension2D
  const width = Math.min(limit, Math.max(1, Math.round(canvas.clientWidth * dpr)))
  const height = Math.min(limit, Math.max(1, Math.round(canvas.clientHeight * dpr)))
  const same = drawn && canvas.width === width && canvas.height === height
  if (same && drawn === ratio) return
  drawn = ratio
  canvas.width = width
  canvas.height = height
  if (!same) build(width / height)

  let size = [width, height]
  small?.destroy()
  small = null
  if (ratio > 1) {
    upscaler.configure({ displayWidth: width, displayHeight: height, customUpscaleRatio: ratio, path: 'spatial' })
    size = [upscaler.renderWidth, upscaler.renderHeight]
    small = device.createTexture({ size, format: canvasFormat, viewFormats: [format], usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING })
    sharp = device.createBindGroup({ layout: sharpLayout, entries: [{ binding: 0, resource: upscaler.output.createView() }] })
  }
  color?.destroy()
  depth?.destroy()
  const target = { size, sampleCount: SAMPLES, usage: GPUTextureUsage.RENDER_ATTACHMENT }
  color = device.createTexture({ ...target, format })
  depth = device.createTexture({ ...target, format: 'depth24plus' })
  createConcrete(size)
  scene[55] = size[1]
  scene[58] = ratio > 1 ? 1 : 0
}

// The cell fits the window, so another shape of window is another cell.
function build(aspect) {
  const tank = [Math.max(HEIGHT * aspect, MIN_WIDTH), 0, DEPTH]
  tank[1] = tank[0] / aspect
  createFog(tank)
  const eye = [0, tank[1] / 2, DEPTH / 2 + EYE_DISTANCE]
  const sun = normalize([-.35 / tank[1], 1, .58 / (tank[1] - .8)])   // it reaches the front of the logo down to 80 cm above the floor
  const middle = [0, 1.13, 0]   // of the logo
  scene.set(multiply(perspective(2 * EYE_DISTANCE / tank[1], aspect, .1, 20), lookAt(eye, [0, eye[1], 0])), 0)
  scene.set(multiply(orthographic(1.7, .1, 12), lookAt(middle.map((v, i) => v + sun[i] * 6), middle)), 16)
  scene.set(eye, 32)
  scene.set(sun, 36)
  scene.set(tank, 40)

  const hatch = [0, DEPTH / 2 - HATCH[1] - .06]   // in the middle, and as far in front as it can be
  scene.set(hatch, 52)
  scene[56] = tank[1]

  room = { tank, eye, hatch: { x: hatch[0], z: hatch[1], width: HATCH[0], depth: HATCH[1] }, bars: BARS }
  pour()
}

// Starts with an empty cell. Waits until the window or the slider has stopped changing.
function pour() {
  blood.id++
  blood.count = blood.drops = blood.time = spots.count = 0
  createField([1, 1, 1], { size: [1, 1], distance: [0] })
  logoMap = null
  clearTimeout(restart)
  restart = setTimeout(async () => {
    const { id } = blood, particles = slider.valueAsNumber, kind = showing || particles < MANY ? FINE : COARSE
    const passes = await passesOf(kind)
    if (id !== blood.id) return   // the slider has moved on in the meantime
    surface = { voxels: kind.voxels, passes }
    worker.postMessage({ ...room, particles, id, rush: showing })
  }, shown ? 200 : 0)
}
const slider = document.querySelector('[type=range]')
const showCount = () => { slider.nextElementSibling.textContent = slider.valueAsNumber.toLocaleString('en') }
const asked = Math.min(+address.get('particles') || 0, MAX_PARTICLES)
slider.max = handheld ? 50000 : Math.max(slider.max, asked)
slider.value = asked || (showing ? PARTICLES : slider.value)
slider.addEventListener('input', () => { showCount(); pour() })
showCount()

// A tired lamp: a slow waver, and now and then a short dip.
function lamp(t) {
  if (calm.matches) return 1
  const dip = Math.max(0, Math.sin(t * .53) * Math.sin(t * .31 + 1) - .72) * 3
  return 1 + .05 * Math.sin(t * 2.3) * Math.sin(t * 5.1) - dip * .5 * (.5 + .5 * Math.sin(t * 23) * Math.sin(t * 9.7))
}

// The cell, the blood and the numbers start together: when the first complete picture is done and the simulation is ready.
function show() {
  shown = true
  pourOn()
  report(performance.now())
  loader.style.setProperty('--level', 1)
  document.documentElement.className = 'ready'
  setTimeout(() => loader.remove(), 1500)
}

// When the graphics card falls behind, a picture is left out. In a queue they would come late and unevenly.
let waiting = 0
function frame(now) {
  if (shown && now - since > 500) report(now)
  if (waiting < 2) paint(now)
  requestAnimationFrame(frame)
}

function paint(now) {
  resize()
  // In a hidden tab the time of the scene stands still with the simulation, or all stains would be dry afterwards.
  scene[43] = Math.min(now - last, 100) / 1000
  scene[35] = elapsed += scene[43]
  scene[67] = (scene[67] + 1) % 1024
  last = now
  scene[51] = Math.min(Math.max(performance.timeOrigin + now - blood.at, 0), 34) / 1000
  // The showcase goes by the time of the simulation, so it stays with the blood on a slow computer.
  const time = blood.time + scene[51]
  scene[39] = lamp(showing ? time + LAMP : now / 1000)
  if (showing) Object.assign(ball, { target: showcase(time, scene[40] / 2 - .2), on: true })
  moveBall(Math.min(scene[43], .05))
  lean(scene[43])
  device.queue.writeBuffer(sceneBuffer, 0, scene)

  clock.on = !clock.busy && ++clock.turn % 8 === 0
  const encoder = device.createCommandEncoder()
  if (!concrete.baked) bakeConcrete(encoder)
  if (concrete.samples < HATCH_SAMPLES) lightHatch(encoder)
  const shadow = encoder.beginRenderPass({ colorAttachments: [], depthStencilAttachment: {
    view: shadowMap.createView(), depthClearValue: 1, depthLoadOp: 'clear', depthStoreOp: 'store',
  }, ...stamp('beginning') })
  shadow.setPipeline(shadowPipeline)
  shadow.setBindGroup(0, sceneGroup)
  shadow.draw(14, BOXES.length)
  if (ball.size > .02) {
    shadow.setPipeline(ballShadowPipeline)
    shadow.draw(4)
  }
  if (blood.count) {
    shadow.setPipeline(dropPipeline)
    shadow.setBindGroup(1, particleGroup)
    shadow.setBindGroup(2, field.solid)
    shadow.draw(6, blood.count)
  }
  shadow.end()

  if (blood.count) {
    encoder.clearBuffer(field.buffers[0])
    const compute = encoder.beginComputePass()
    compute.setBindGroup(0, sceneGroup)
    compute.setBindGroup(1, field.write)
    compute.setBindGroup(2, field.solid)
    compute.setPipeline(splatPipeline)
    compute.dispatchWorkgroups(Math.ceil(blood.count / 64))
    for (const pipeline of surface.passes) {
      compute.setPipeline(pipeline)
      compute.dispatchWorkgroups(...field.size.map((size, i) => Math.ceil(size / [8, 8, 4][i])))
    }
    compute.end()
  }

  fog.turn ^= 1
  encoder.clearBuffer(fog.buffers[0])
  if (ball.size < .02) encoder.clearBuffer(smears)      // a new ball is clean
  if (blood.count) concrete.turn ^= 1
  else concrete.marks.forEach(buffer => encoder.clearBuffer(buffer))
  const smoke = encoder.beginComputePass()
  smoke.setBindGroup(0, sceneGroup)
  smoke.setBindGroup(2, field.solid)
  smoke.setBindGroup(3, fog.wind[0])
  if (blood.count) {
    smoke.setBindGroup(1, particleGroup)
    smoke.setPipeline(windPushPipeline)
    smoke.dispatchWorkgroups(Math.ceil(blood.count / 64))
  }
  smoke.setBindGroup(1, emptyGroup)
  const air = fog.air.map(size => Math.ceil(size / 4))
  smoke.setPipeline(windBlowPipeline)
  smoke.dispatchWorkgroups(...air)
  smoke.setBindGroup(3, fog.wind[1])
  for (let i = 0; i < 4; i++) {
    smoke.setPipeline(windEvenPipeline)
    smoke.dispatchWorkgroups(...air)
    smoke.setPipeline(windOddPipeline)
    smoke.dispatchWorkgroups(...air)
  }
  smoke.setPipeline(windFlowPipeline)
  smoke.dispatchWorkgroups(...air)
  smoke.setBindGroup(2, field.read)
  if (blood.count) {
    smoke.setBindGroup(1, reach.write)
    smoke.setPipeline(reachPipeline)
    smoke.dispatchWorkgroups(...reach.blocks.map(blocks => Math.ceil(blocks / 8)))
    smoke.setBindGroup(1, concrete.mark[concrete.turn])
    smoke.setBindGroup(3, concrete.read)
    smoke.setPipeline(markPipeline)
    smoke.dispatchWorkgroups(...concrete.size.map(pixels => Math.ceil(pixels / 8)))
  }
  if (ball.size > .02) {
    smoke.setBindGroup(1, lightGroup)
    smoke.setPipeline(lightMapPipeline)
    smoke.dispatchWorkgroups(...LIGHT.slice(0, 2).map(size => Math.ceil(size / 8)))
  }
  smoke.setBindGroup(1, shadowGroup)
  smoke.setBindGroup(3, fog.light[fog.turn])
  smoke.setPipeline(fogLightPipeline)
  smoke.dispatchWorkgroups(...fog.size.map((size, i) => Math.ceil(size / [8, 8, 4][i])))
  smoke.setBindGroup(3, fog.sum[fog.turn])
  smoke.setPipeline(fogSumPipeline)
  smoke.dispatchWorkgroups(Math.ceil(fog.size[0] / 8), Math.ceil(fog.size[1] / 8))
  smoke.end()

  const screen = context.getCurrentTexture().createView({ format })
  const pass = encoder.beginRenderPass({
    colorAttachments: [{
      view: color.createView(), resolveTarget: small ? small.createView({ format }) : screen,
      loadOp: 'clear', storeOp: 'discard',
    }],
    depthStencilAttachment: { view: depth.createView(), depthClearValue: 1, depthLoadOp: 'clear', depthStoreOp: 'discard' },
    ...small ? {} : stamp('end'),
  })
  pass.setBindGroup(0, sceneGroup)
  pass.setBindGroup(1, shadowGroup)
  pass.setBindGroup(2, field.read)
  pass.setBindGroup(3, backdrop[concrete.turn])
  pass.setPipeline(logoPipeline)
  pass.draw(14, BOXES.length)
  pass.setPipeline(wallPipeline)
  pass.draw(30)
  if (spots.count) {
    pass.setPipeline(spotPipeline)
    pass.setVertexBuffer(0, spotBuffer)
    pass.draw(4, Math.min(spots.count, SPOTS))
  }
  if (blood.count) {
    pass.setPipeline(bloodPipeline)
    pass.draw(3)
  }
  if (blood.drops) {
    pass.setPipeline(streakPipeline)
    pass.setVertexBuffer(0, dropBuffer)
    pass.draw(4, blood.drops)
  }
  if (ball.size > .02) {
    pass.setPipeline(ballPipeline)
    pass.draw(4)
  }
  pass.end()
  if (small) {
    upscaler.encode(encoder, { color: small }, { near: .1, far: 20, perspective: true })
    const present = encoder.beginRenderPass({ colorAttachments: [{ view: screen, loadOp: 'clear', storeOp: 'store' }], ...stamp('end') })
    present.setPipeline(presentPipeline)
    present.setBindGroup(0, sceneGroup)
    present.setBindGroup(1, sharp)
    present.draw(3)
    present.end()
  }
  if (clock.on) {
    encoder.resolveQuerySet(clock.queries, 0, 2, clock.times, 0)
    encoder.copyBufferToBuffer(clock.times, 0, clock.read, 0, 16)
  }
  device.queue.submit([encoder.finish()])
  waiting++
  const complete = concrete.samples === HATCH_SAMPLES
  device.queue.onSubmittedWorkDone().then(() => {
    waiting--
    finished++
    if (complete && buffers.length && !shown) show()
  })
  if (clock.on) readClock()
}
await ready
since = performance.now()
requestAnimationFrame(frame)

// ---- math: column-major matrices, right-handed, depth 0..1 ----

function normalize(v) { const l = Math.hypot(...v); return v.map(x => x / l) }
function cross(a, b) { return [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]] }
function dot(a, b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2] }

function multiply(a, b) {
  return Array.from({ length: 16 }, (_, i) => {
    const row = i % 4, col = i - row
    return a[row] * b[col] + a[row + 4] * b[col + 1] + a[row + 8] * b[col + 2] + a[row + 12] * b[col + 3]
  })
}
function lookAt(eye, target) {
  const z = normalize(eye.map((v, i) => v - target[i]))
  const x = normalize(cross([0, 1, 0], z))
  const y = cross(z, x)
  return [x[0], y[0], z[0], 0, x[1], y[1], z[1], 0, x[2], y[2], z[2], 0, -dot(x, eye), -dot(y, eye), -dot(z, eye), 1]
}
// focal: distance to a plane divided by half the height that is visible on it.
function perspective(focal, aspect, near, far) {
  return [focal / aspect, 0, 0, 0, 0, focal, 0, 0, 0, 0, far / (near - far), -1, 0, 0, near * far / (near - far), 0]
}
function orthographic(half, near, far) {
  return [1 / half, 0, 0, 0, 0, 1 / half, 0, 0, 0, 0, 1 / (near - far), 0, 0, 0, near / (near - far), 1]
}
