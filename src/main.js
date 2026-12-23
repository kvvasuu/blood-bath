import { mesh, DEPTH as LETTER_DEPTH } from './k.js'
import sceneCode from './scene.wgsl?raw'
import bloodCode from './blood.wgsl?raw'
import ballCode from './ball.wgsl?raw'
import fogCode from './fog.wgsl?raw'
import hatchCode from './hatch.wgsl?raw'

// The glass is the screen: the cell takes its proportions and the camera looks straight at the back wall.
const HEIGHT = 3, MIN_WIDTH = 2.6, DEPTH = 2, SHAFT = .625   // metres, the shaft is the same as in bath.js
const EYE_DISTANCE = 3.4
const HATCH = [1.15, .62], BARS = { gap: .29, radius: .034, rise: .13 }   // the same as in scene.wgsl
const MAX_PARTICLES = 100000, FINER = 4   // voxels of the surface per cell of the simulation
const BALL = { radius: .11, skin: .4, z: .3, deep: .64 }   // skin: keeps blood off, in grid cells. z: how far in front it floats, and when it is under
const SAMPLES = 4
const HATCH_SAMPLES = 128   // for every pixel of the hatch, two in a frame
const FOG = [96, 48], WIND = .08   // cells from the floor to the ceiling and from the glass to the back wall, and the size of the cells of moving air

// ---- device ----

const canvas = document.querySelector('canvas')
const adapter = await navigator.gpu?.requestAdapter()
if (!adapter) {
  canvas.outerHTML = '<p>This demo needs a browser with WebGPU.</p>'
  throw Error('WebGPU unavailable')
}
const device = await adapter.requestDevice()
const context = canvas.getContext('webgpu')
const canvasFormat = navigator.gpu.getPreferredCanvasFormat()
const format = canvasFormat + '-srgb'
context.configure({ device, format: canvasFormat, viewFormats: [format] })

const module = device.createShaderModule({ code: [sceneCode, hatchCode, bloodCode, ballCode, fogCode].join('\n') })

// ---- resources ----

const letter = mesh()
const letterBuffer = device.createBuffer({ size: letter.byteLength, usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST })
device.queue.writeBuffer(letterBuffer, 0, letter)

// The particles, in blocks of four as the simulation has them.
const particleBuffer = device.createBuffer({ size: MAX_PARTICLES * 32, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST })

const scene = new Float32Array(68)
const sceneBuffer = device.createBuffer({ size: scene.byteLength, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST })
const shadowMap = device.createTexture({
  size: [2048, 2048], format: 'depth32float',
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
  ...[9, 10, 11, 12].map(binding => ({ binding, visibility: FRAGMENT, texture: { sampleType: 'unfilterable-float' } })),
] })
const concreteLayout = device.createBindGroupLayout({ entries: [6, 7].map(binding => ({ binding, visibility: FRAGMENT, texture: {} })) })
const reachLayout = device.createBindGroupLayout({ entries: [{ binding: 0, visibility: COMPUTE, storageTexture: { format: 'r32float' } }] })
const fogPassLayout = device.createBindGroupLayout({ entries: [
  { binding: 1, visibility: COMPUTE, texture: { viewDimension: '3d' } },
  { binding: 2, visibility: COMPUTE, storageTexture: { format: 'rgba16float', viewDimension: '3d' } },
  { binding: 3, visibility: COMPUTE, texture: { viewDimension: '3d' } },
] })
const windLayout = device.createBindGroupLayout({ entries: [
  { binding: 1, visibility: COMPUTE, texture: { viewDimension: '3d' } },
  { binding: 2, visibility: COMPUTE, storageTexture: { format: 'rgba16float', viewDimension: '3d' } },
  ...[4, 5].map(binding => ({ binding, visibility: COMPUTE, buffer: { type: 'storage' } })),
] })
const particleLayout = device.createBindGroupLayout({ entries: [{ binding: 2, visibility: VERTEX | COMPUTE, buffer: { type: 'read-only-storage' } }] })
const particleGroup = device.createBindGroup({ layout: particleLayout, entries: [{ binding: 2, resource: { buffer: particleBuffer } }] })
const sceneGroup = device.createBindGroup({ layout: sceneLayout, entries: [{ binding: 0, resource: { buffer: sceneBuffer } }] })
const shadowGroup = device.createBindGroup({ layout: shadowLayout, entries: [
  { binding: 0, resource: shadowMap.createView() },
  { binding: 1, resource: device.createSampler({ compare: 'less', magFilter: 'linear', minFilter: 'linear' }) },
] })

// The density of the blood, and the buffers to compute it in.
const linear = device.createSampler({ magFilter: 'linear', minFilter: 'linear' })
const nothing = device.createTexture({ size: [1, 1, 1], dimension: '3d', format: 'rgba16float', usage: GPUTextureUsage.TEXTURE_BINDING }).createView()
let field
function createField(size, shape) {
  field?.texture.destroy()
  field?.letter.destroy()
  field?.buffers.forEach(buffer => buffer.destroy())
  const texture = device.createTexture({ size, dimension: '3d', format: 'rgba16float', usage: GPUTextureUsage.STORAGE_BINDING | GPUTextureUsage.TEXTURE_BINDING })
  const buffers = [0, 1, 2, 3, 4].map(() => device.createBuffer({ size: size[0] * size[1] * size[2] * 4, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST }))
  const letter = device.createTexture({ size: shape.size, format: 'r8snorm', usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST })
  device.queue.writeTexture({ texture: letter }, Int8Array.from(shape.distance, d => Math.max(-1, Math.min(1, d * 2)) * 127), { bytesPerRow: shape.size[0] }, shape.size)
  const storage = [particleBuffer, ...buffers].map((buffer, i) => ({ binding: [2, 4, 5, 6, 7, 9][i], resource: { buffer } }))
  const solidView = { binding: 2, resource: letter.createView() }, sampler = { binding: 1, resource: linear }
  field = {
    size, texture, letter, buffers,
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
  const pass = (from, to, wind) => device.createBindGroup({ layout: fogPassLayout, entries: [{ binding: 1, resource: from }, { binding: 2, resource: to }, { binding: 3, resource: wind }] })
  const blow = (from, to) => device.createBindGroup({ layout: windLayout, entries: [{ binding: 1, resource: from }, { binding: 2, resource: to }, ...buffers.map((buffer, i) => ({ binding: 4 + i, resource: { buffer } }))] })
  fog = {
    size, air, textures, buffers, turn: 0,
    wind: [blow(c, d), blow(d, c)],
    light: [pass(a, b, c), pass(b, a, c)],
    sum: [pass(b, sum, c), pass(a, sum, c)],
    read: device.createBindGroup({ layout: fogLayout, entries: [{ binding: 0, resource: sum }, ...[...concrete.views, reach.texture.createView(), ...concrete.hatch].map((resource, i) => ({ binding: 6 + i, resource }))] }),
  }
}

// The bare concrete as the camera sees it.
let concrete
// How far the view gets before it comes near blood, for every 8 by 8 pixels.
let reach
function createConcrete(size) {
  concrete?.textures.forEach(texture => texture.destroy())
  const usage = GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING
  // The ceiling takes the upper rows of the picture.
  const ceiling = [size[0], Math.ceil(size[1] * DEPTH / (DEPTH + EYE_DISTANCE) / 2)]
  const textures = [0, 1, 2, 3, 4, 5].map(i => device.createTexture(i < 3 ? { size, format: 'rgba8unorm', usage } : { size: ceiling, format: 'rgba16float', usage }))
  const views = textures.map(texture => texture.createView())
  concrete = {
    size, textures, views: views.slice(0, 3), hatch: views.slice(3), baked: false, samples: 0,
    read: device.createBindGroup({ layout: concreteLayout, entries: [6, 7].map((binding, i) => ({ binding, resource: views[i] })) }),
  }
  reach?.texture.destroy()
  const blocks = size.map(pixels => Math.ceil(pixels / 8))
  const texture = device.createTexture({ size: blocks, format: 'r32float', usage: GPUTextureUsage.STORAGE_BINDING | GPUTextureUsage.TEXTURE_BINDING })
  reach = { blocks, texture, write: device.createBindGroup({ layout: reachLayout, entries: [{ binding: 0, resource: texture.createView() }] }) }
}
function bakeConcrete(encoder) {
  const depth = device.createTexture({ size: concrete.size, format: 'depth24plus', usage: GPUTextureUsage.RENDER_ATTACHMENT })
  const pass = encoder.beginRenderPass({
    colorAttachments: concrete.views.map(view => ({ view, loadOp: 'clear', storeOp: 'store' })),
    depthStencilAttachment: { view: depth.createView(), depthClearValue: 1, depthLoadOp: 'clear', depthStoreOp: 'discard' },
  })
  pass.setBindGroup(0, sceneGroup)
  pass.setPipeline(letterBakePipeline)
  pass.setVertexBuffer(0, letterBuffer)
  pass.draw(letter.length / 6)
  pass.setPipeline(wallBakePipeline)
  pass.draw(30)
  pass.end()
  concrete.baked = true
}
// Works two more samples into the picture of the hatch.
function lightHatch(encoder) {
  const pass = encoder.beginRenderPass({ colorAttachments: concrete.hatch.map(view => ({ view, loadOp: concrete.samples ? 'load' : 'clear', storeOp: 'store' })) })
  pass.setPipeline(hatchPipeline)
  pass.setBindGroup(0, sceneGroup)
  pass.setBindGroup(1, emptyGroup)
  pass.setBindGroup(2, emptyGroup)
  pass.setBindGroup(3, concrete.read)
  for (let i = 0; i < 2; i++) {
    const share = 1 / ++concrete.samples
    pass.setBlendConstant([share, share, share, share])
    pass.draw(3, 1, 0, concrete.samples)
  }
  pass.end()
}

// ---- pipelines ----

const letterVertices = [{ arrayStride: 24, attributes: [
  { shaderLocation: 0, offset: 0, format: 'float32x3' },
  { shaderLocation: 1, offset: 12, format: 'float32x3' },
] }]
const emptyLayout = device.createBindGroupLayout({ entries: [] })
const emptyGroup = device.createBindGroup({ layout: emptyLayout, entries: [] })
const layout = (...bindGroupLayouts) => device.createPipelineLayout({ bindGroupLayouts })
const visible = layout(sceneLayout, shadowLayout, fieldLayout, fogLayout)
const over = srcFactor => ({ color: { srcFactor, dstFactor: 'one-minus-src-alpha' }, alpha: { srcFactor: 'zero', dstFactor: 'one' } })
const average = { srcFactor: 'constant', dstFactor: 'one-minus-constant' }

// Into the picture.
const draw = (name, { buffers = [], blend, topology, depthWriteEnabled = true } = {}) => device.createRenderPipelineAsync({
  layout: visible,
  vertex: { module, entryPoint: name + 'Vertex', buffers },
  fragment: { module, entryPoint: name + 'Fragment', targets: [{ format, blend }] },
  primitive: { topology },
  depthStencil: { format: 'depth24plus', depthCompare: 'less', depthWriteEnabled },
  multisample: { count: SAMPLES },
})
// Into the three textures of the bare concrete.
const bake = (name, buffers = []) => device.createRenderPipelineAsync({
  layout: layout(sceneLayout),
  vertex: { module, entryPoint: name + 'Vertex', buffers },
  fragment: { module, entryPoint: name + 'Bake', targets: Array(3).fill({ format: 'rgba8unorm' }) },
  depthStencil: { format: 'depth24plus', depthCompare: 'less', depthWriteEnabled: true },
})
// Into the shadow map.
const shade = (entryPoint, { layouts = [], buffers = [], topology, fragment } = {}) => device.createRenderPipelineAsync({
  layout: layout(sceneLayout, ...layouts),
  vertex: { module, entryPoint, buffers },
  fragment: fragment && { module, entryPoint: fragment, targets: [] },
  primitive: { topology },
  depthStencil: { format: 'depth32float', depthCompare: 'less', depthWriteEnabled: true },
})
const compute = (entryPoints, ...layouts) => entryPoints.map(entryPoint =>
  device.createComputePipelineAsync({ layout: layout(sceneLayout, ...layouts), compute: { module, entryPoint } }))

// All at once. One after the other they would take five seconds on the first visit.
const topology = 'triangle-strip'
const [
  letterBakePipeline, wallBakePipeline, hatchPipeline,
  letterPipeline, wallPipeline, bloodPipeline, ballPipeline,
  shadowPipeline, dropPipeline, ballShadowPipeline,
  fogLightPipeline, fogSumPipeline, reachPipeline,
  windPushPipeline, windBlowPipeline, windEvenPipeline, windOddPipeline, windFlowPipeline,
  splatPipeline, ...blurPipelines
] = await Promise.all([
  bake('letter', letterVertices),
  bake('wall'),
  device.createRenderPipelineAsync({
    layout: layout(sceneLayout, emptyLayout, emptyLayout, concreteLayout),
    vertex: { module, entryPoint: 'hatchVertex' },
    fragment: { module, entryPoint: 'hatchFragment', targets: Array(3).fill({ format: 'rgba16float', blend: { color: average, alpha: average } }) },
  }),
  draw('letter', { buffers: letterVertices }),
  draw('wall'),
  draw('blood', { blend: over('src-alpha') }),
  draw('ball', { blend: over('one'), topology, depthWriteEnabled: false }),
  shade('shadowVertex', { buffers: letterVertices }),
  shade('dropVertex', { layouts: [particleLayout, fieldLayout], topology }),
  shade('ballShadowVertex', { topology, fragment: 'ballShadowFragment' }),
  ...compute(['fogLight', 'fogSum'], shadowLayout, fieldLayout, fogPassLayout),
  ...compute(['reach'], reachLayout, fieldLayout),
  ...compute(['windPush'], particleLayout, fieldLayout, windLayout),
  ...compute(['windBlow', 'windEven', 'windOdd', 'windFlow'], emptyLayout, fieldLayout, windLayout),
  ...compute(['splat', 'blurX', 'blurY', 'blurZ', 'softX', 'softY', 'softZ'], splatLayout, fieldLayout),
])

// ---- simulation ----

const status = document.querySelector('output')
const worker = new Worker(new URL('./bath.js', import.meta.url), { type: 'module' })
const blood = { id: 0, count: 0, at: 0, ms: 0 }
let letterMap = null   // distance to the outline of the letter, 8 samples per cell

worker.onerror = e => console.error('simulation:', e.message)
worker.onmessage = ({ data }) => {
  if (data.id !== blood.id) return
  if (data.shape) {
    const { n, cell, shape } = data
    createField(n.map(cells => (cells - 2) * FINER), shape)
    letterMap = shape
    scene.set([n[0] / 2, 1, n[2] / 2, cell[0] * .4, ...cell], 44)
    scene[56] = (n[1] - 2) * cell[1]
    return
  }
  const { buffer, count, at, ms } = data
  device.queue.writeBuffer(particleBuffer, 0, buffer, 0, count * 32)
  worker.postMessage({ buffer }, [buffer])
  Object.assign(blood, { count, at, ms: blood.ms + (ms - blood.ms) * .05 })
  scene[54] = count
}
setInterval(() => {
  status.textContent = blood.count ? `${blood.count.toLocaleString('en')} particles · ${blood.ms.toFixed(1)} ms a step · Blood → wasm · move to stir, click for light` : ''
}, 500)

// ---- pointer: it carries a ball that the blood bounces off, a click makes it glow ----

const ball = { target: null, at: [0, 0, 0], speed: [0, 0, 0], size: 0, on: false, glow: 0 }
function point(e) {
  ball.target = [(e.clientX / canvas.clientWidth - .5) * scene[40], (.5 - e.clientY / canvas.clientHeight) * scene[41]]
}
canvas.addEventListener('pointerdown', point)
canvas.addEventListener('pointermove', point)
canvas.addEventListener('pointerleave', () => { ball.target = null })
canvas.addEventListener('click', () => { ball.on = !ball.on })

const step = (a, b, x) => { const t = Math.min(1, Math.max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
function moveBall(dt) {
  const { target, at } = ball, { radius } = BALL, skin = BALL.skin * scene[48], [width, height] = scene.subarray(40)
  ball.size += ((target ? 1 : 0) - ball.size) * (1 - Math.exp(-dt * 12))
  ball.glow += ((target && ball.on ? 1 : 0) - ball.glow) * (1 - Math.exp(-dt * 9))
  if (target && letterMap) {
    // It stays behind the pointer and inside the cell.
    const place = z => target.map((v, i) => {
      const room = [width, height][i] / 2 - radius
      return Math.min(room, Math.max(-room, v * (DEPTH / 2 + EYE_DISTANCE - z) / EYE_DISTANCE)) + i * height / 2
    })
    // Under the surface it comes closer to the glass, or the blood would hide it. In front of the letter it makes way.
    const level = blood.count / 5.7 * scene[48] * scene[49] * scene[50] / (width * DEPTH)
    let z = BALL.z, [x, y] = place(z)
    z += (BALL.deep - z) * step(level + .3, level - .05, y)
    ;[x, y] = place(z)
    const { size, distance } = letterMap, near = radius + skin
    const letter = distance[Math.round((x / scene[48] + scene[44]) * 8) + Math.round((y / scene[49] + 1) * 8) * size[0]]
    if (letter < near) z = Math.max(z, LETTER_DEPTH / 2 + Math.sqrt(near ** 2 - Math.max(letter, 0) ** 2))
    ;[x, y] = place(z)
    const fresh = ball.size < .05, ease = fresh ? 1 : 1 - Math.exp(-dt * 30)
    ;[x, y, z].forEach((v, i) => {
      const move = (v - at[i]) * ease
      ball.speed[i] = fresh || !dt ? 0 : move / dt
      at[i] += move
    })
  }
  worker.postMessage({ ball: target && { at: [...at], radius: (radius + skin) * ball.size } })
  scene[57] = radius * ball.size
  scene.set([...at, ball.glow, ...ball.speed], 60)
}

// ---- frame ----

const calm = matchMedia('(prefers-reduced-motion: reduce)')
let color, depth, room, restart, last = 0

function resize() {
  const dpr = Math.min(devicePixelRatio, 2), limit = device.limits.maxTextureDimension2D
  const width = Math.min(limit, Math.max(1, Math.round(canvas.clientWidth * dpr)))
  const height = Math.min(limit, Math.max(1, Math.round(canvas.clientHeight * dpr)))
  if (color?.width === width && color.height === height) return
  color?.destroy()
  depth?.destroy()
  canvas.width = width
  canvas.height = height
  const target = { size: [width, height], sampleCount: SAMPLES, usage: GPUTextureUsage.RENDER_ATTACHMENT }
  color = device.createTexture({ ...target, format })
  depth = device.createTexture({ ...target, format: 'depth24plus' })

  const aspect = width / height
  const tank = [Math.max(HEIGHT * aspect, MIN_WIDTH), 0, DEPTH]
  tank[1] = tank[0] / aspect
  createConcrete([width, height])
  createFog(tank)
  const eye = [0, tank[1] / 2, DEPTH / 2 + EYE_DISTANCE]
  const sun = normalize([-.7 / tank[1], 1, 1.15 / tank[1]])
  const letterCenter = [0, 1.22, 0]
  scene.set(multiply(perspective(2 * EYE_DISTANCE / tank[1], aspect, .1, 20), lookAt(eye, [0, eye[1], 0])), 0)
  scene.set(multiply(orthographic(1.7, .1, 12), lookAt(letterCenter.map((v, i) => v + sun[i] * 6), letterCenter)), 16)
  scene.set(eye, 32)
  scene.set(sun, 36)
  scene.set(tank, 40)

  const hatch = [0, 2].map((axis, i) => {
    const free = tank[axis] / 2 - HATCH[i] - .06
    return Math.min(free, Math.max(-free, sun[axis] / sun[1] * (tank[1] - 1.5)))
  })
  scene.set(hatch, 52)
  scene[55] = height
  scene[56] = tank[1]

  room = { tank, eye, hatch: { x: hatch[0], z: hatch[1], width: HATCH[0], depth: HATCH[1] }, bars: BARS }
  pour()
}

// Starts with an empty cell. Waits until the window or the slider has stopped changing.
function pour() {
  blood.id++
  blood.count = 0
  createField([1, 1, 1], { size: [1, 1], distance: [0] })
  letterMap = null
  clearTimeout(restart)
  restart = setTimeout(() => worker.postMessage({ ...room, particles: slider.valueAsNumber, id: blood.id }), 200)
}
const slider = document.querySelector('input')
const showCount = () => { slider.nextElementSibling.textContent = slider.valueAsNumber.toLocaleString('en') }
slider.max = MAX_PARTICLES
slider.addEventListener('input', () => { showCount(); pour() })
showCount()

// A tired lamp: a slow waver, and now and then a short dip.
function lamp(t) {
  if (calm.matches) return 1
  const dip = Math.max(0, Math.sin(t * .53) * Math.sin(t * .31 + 1) - .72) * 3
  return 1 + .05 * Math.sin(t * 2.3) * Math.sin(t * 5.1) - dip * .5 * (.5 + .5 * Math.sin(t * 23) * Math.sin(t * 9.7))
}

function frame(now) {
  resize()
  scene[35] = now / 1000
  scene[39] = lamp(now / 1000)
  scene[43] = Math.min(now - last, 100) / 1000
  scene[67] = (scene[67] + 1) % 1024
  last = now
  moveBall(Math.min(scene[43], .05))
  scene[51] = Math.min(Math.max(performance.timeOrigin + now - blood.at, 0), 34) / 1000
  device.queue.writeBuffer(sceneBuffer, 0, scene)

  const encoder = device.createCommandEncoder()
  if (!concrete.baked) bakeConcrete(encoder)
  if (concrete.samples < HATCH_SAMPLES) lightHatch(encoder)
  const shadow = encoder.beginRenderPass({ colorAttachments: [], depthStencilAttachment: {
    view: shadowMap.createView(), depthClearValue: 1, depthLoadOp: 'clear', depthStoreOp: 'store',
  } })
  shadow.setPipeline(shadowPipeline)
  shadow.setBindGroup(0, sceneGroup)
  shadow.setVertexBuffer(0, letterBuffer)
  shadow.draw(letter.length / 6)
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
    for (const pipeline of blurPipelines) {
      compute.setPipeline(pipeline)
      compute.dispatchWorkgroups(...field.size.map((size, i) => Math.ceil(size / [8, 8, 4][i])))
    }
    compute.end()
  }

  fog.turn ^= 1
  encoder.clearBuffer(fog.buffers[0])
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
  }
  smoke.setBindGroup(1, shadowGroup)
  smoke.setBindGroup(3, fog.light[fog.turn])
  smoke.setPipeline(fogLightPipeline)
  smoke.dispatchWorkgroups(...fog.size.map((size, i) => Math.ceil(size / [8, 8, 4][i])))
  smoke.setBindGroup(3, fog.sum[fog.turn])
  smoke.setPipeline(fogSumPipeline)
  smoke.dispatchWorkgroups(Math.ceil(fog.size[0] / 8), Math.ceil(fog.size[1] / 8))
  smoke.end()

  const pass = encoder.beginRenderPass({
    colorAttachments: [{
      view: color.createView(), resolveTarget: context.getCurrentTexture().createView({ format }),
      loadOp: 'clear', storeOp: 'discard',
    }],
    depthStencilAttachment: { view: depth.createView(), depthClearValue: 1, depthLoadOp: 'clear', depthStoreOp: 'discard' },
  })
  pass.setBindGroup(0, sceneGroup)
  pass.setBindGroup(1, shadowGroup)
  pass.setBindGroup(2, field.read)
  pass.setBindGroup(3, fog.read)
  pass.setPipeline(letterPipeline)
  pass.setVertexBuffer(0, letterBuffer)
  pass.draw(letter.length / 6)
  pass.setPipeline(wallPipeline)
  pass.draw(30)
  if (blood.count) {
    pass.setPipeline(bloodPipeline)
    pass.draw(3)
  }
  if (ball.size > .02) {
    pass.setPipeline(ballPipeline)
    pass.draw(4)
  }
  pass.end()
  device.queue.submit([encoder.finish()])
  requestAnimationFrame(frame)
}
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
