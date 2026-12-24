// A concrete cell behind glass. The glass is the screen, so the cell fills it exactly.
// x: left to right, y: up from the floor, z: towards the viewer. The glass is at z = +tank.z / 2.

struct Scene {
  viewProj: mat4x4f,
  sunProj: mat4x4f,
  eye: vec3f,
  time: f32,
  sun: vec3f,       // direction towards the light
  lamp: f32,        // brightness, flickers
  tank: vec3f,      // inner size
  dt: f32,          // seconds since the last frame
  origin: vec3f,    // of the simulation grid, in cells
  radius: f32,      // of a particle
  cell: vec3f,      // size of a grid cell
  age: f32,         // seconds since the particles were where the buffer says
  hatch: vec2f,     // centre of the opening in the ceiling
  count: f32,       // particles
  pixels: f32,      // height of the picture
  top: f32,         // height of the blood's field, it reaches up into the shaft
  size: f32,        // radius of the ball, 0 when there is none
  scaled: f32,      // 1 when the picture is scaled up afterwards
  wiped: f32,       // spots of blood from before this time are gone
  ball: vec4f,      // where it is, and how bright it glows
  push: vec3f,      // how fast it moves
  frame: f32,       // counts up to 1024 and starts again
  up: vec3f,        // away from gravity: it leans when the phone does
}
@group(0) @binding(0) var<uniform> scene: Scene;
@group(1) @binding(0) var shadowMap: texture_depth_2d;
@group(1) @binding(1) var shadowSampler: sampler_comparison;
@group(2) @binding(0) var field: texture_3d<f32>;       // x: density of the blood, y: stains it left, w: the same times when
@group(2) @binding(1) var fieldSampler: sampler;
@group(2) @binding(2) var outline: texture_2d<f32>;     // distance to the outline of the logo, 1 is half a metre

const LAMP = vec3f(.88, 1., .94);         // cold, slightly sick
const HATCH = vec2f(1.15, .62);           // half size of the opening in the ceiling
const BAR_GAP = .29;
const BAR = .034;                         // radius of a bar
const BAR_RISE = .13;                     // how far up the shaft the bars sit
const SHAFT = 6.;                         // light in the beam
const SKY = 2.2;                          // light that the hatch spreads through the whole cell

// ---- noise ----

fn grain(pixel: vec2f) -> f32 {
  return fract(52.9829 * fract(dot(pixel, vec2f(.06711, .00584))));
}

fn hash(p: vec3i) -> f32 {
  var h = u32(p.x) * 374761393u + u32(p.y) * 668265263u + u32(p.z) * 1440662683u;
  h = (h ^ (h >> 13)) * 1274126177u;
  return f32((h ^ (h >> 16)) & 0xffffff) / 16777215.;
}

fn noise(p: vec3f) -> f32 {
  let i = vec3i(floor(p));
  let f = fract(p);
  let u = f * f * (3. - 2. * f);
  let a = mix(hash(i), hash(i + vec3i(1, 0, 0)), u.x);
  let b = mix(hash(i + vec3i(0, 1, 0)), hash(i + vec3i(1, 1, 0)), u.x);
  let c = mix(hash(i + vec3i(0, 0, 1)), hash(i + vec3i(1, 0, 1)), u.x);
  let d = mix(hash(i + vec3i(0, 1, 1)), hash(i + vec3i(1, 1, 1)), u.x);
  return mix(mix(a, b, u.y), mix(c, d, u.y), u.z);
}

// Every octave is turned, otherwise the grid of the noise shows.
const TURN = mat3x3f(0., .8, .6, -.8, .36, -.48, -.6, -.48, .64);
fn fbm(p: vec3f, octaves: i32) -> f32 {
  var sum = 0.;
  var weight = .5;
  var q = p;
  for (var i = 0; i < octaves; i++) {
    sum += noise(q) * weight;
    weight *= .5;
    q = TURN * q * 2.03 + 17.;
  }
  return sum;
}

// Points on a ball around the origin, evenly spread for pairs of numbers from 0 to 1.
fn sphere(u: vec2f) -> vec3f {
  let y = u.x * 2. - 1.;
  return vec3f(sqrt(1. - y * y) * vec2f(cos(u.y * 6.2832), sin(u.y * 6.2832)), y);
}

// ---- the view ----

// The whole picture.
struct Screen {
  @builtin(position) clip: vec4f,
  @location(0) at: vec2f,
}
@vertex fn screenVertex(@builtin(vertex_index) i: u32) -> Screen {
  let at = vec2f(f32(i & 1), f32(i >> 1)) * 4. - 1.;
  return Screen(vec4f(at, 0, 1), at);
}
// Where a pixel lies on the glass.
fn glass(pixel: vec2f) -> vec3f {
  return vec3f(vec2f(pixel.x, -pixel.y) * scene.tank.y / scene.pixels + vec2f(-scene.tank.x * .5, scene.tank.y), scene.tank.z * .5);
}

// ---- light ----

fn spiral(i: i32, count: i32, spin: f32) -> vec2f {
  let a = f32(i) * 2.39996 + spin;
  return sqrt((f32(i) + .5) / f32(count)) * vec2f(cos(a), sin(a));
}

// Where the light that reaches p passed the bars, relative to the centre of the hatch.
fn hatch(p: vec3f) -> vec2f {
  let slope = scene.sun.xz / scene.sun.y;
  return p.xz + slope * (scene.tank.y + BAR_RISE - p.y) - scene.hatch;
}

// 1 between the bars, 0 on them.
fn bars(h: vec2f, blur: f32) -> f32 {
  let along = abs(fract(h.x / BAR_GAP) - .5) * BAR_GAP;
  let across = abs(h.y);
  let bar = smoothstep(vec2f(BAR - blur), vec2f(BAR + blur), vec2f(along, across));
  return bar.x * bar.y;
}
// The light that falls through the hatch. It blurs with the distance below the bars.
fn beam(p: vec3f) -> f32 {
  let h = hatch(p);
  let below = scene.tank.y + BAR_RISE - p.y;
  let blur = .006 + .016 * max(below, 0.);
  let frame = smoothstep(vec2f(blur), vec2f(-blur), abs(h) - HATCH);
  return frame.x * frame.y * select(bars(h, blur), 1., below < 0.);
}

fn sunSpace(p: vec3f) -> vec3f {
  let q = (scene.sunProj * vec4f(p, 1)).xyz;
  return vec3f(q.xy * vec2f(.5, -.5) + .5, q.z);
}

// In the shadow map the particles are hexagons. On the blood itself that would show, so no shadow there is sharper than
// this times their radius.
const HEXAGON = .3;

// Sharp at the contact, softer further away.
fn shadow(p: vec3f, n: vec3f, sharpest: f32, pixel: vec2f) -> f32 {
  let q = sunSpace(p + n * .015);
  if (any(abs(q.xy - .5) > vec2f(.5)) || q.z > 1.) { return 1.; }
  let size = vec2f(textureDimensions(shadowMap));
  let spin = 6.2832 * grain(pixel);
  var gap = 0.;
  var hits = 0.;
  for (var i = 0; i < 12; i++) {
    let at = clamp(q.xy + spiral(i, 12, spin) * .03, vec2f(0), vec2f(.999));
    let d = q.z - textureLoad(shadowMap, vec2i(at * size), 0);
    if (d > .002) { gap += d; hits += 1.; }
  }
  if (hits == 0.) { return 1.; }
  let radius = clamp(gap / hits * .1, sharpest, .03);
  var lit = 0.;
  for (var i = 0; i < 20; i++) {
    lit += textureSampleCompareLevel(shadowMap, shadowSampler, q.xy + spiral(i, 20, spin) * radius, q.z - .001);
  }
  return lit / 20.;
}

struct Surface {
  albedo: vec3f,
  normal: vec3f,
  gloss: f32,
  open: f32,        // ambient occlusion
  sky: f32,         // how much of the light from the hatch gets there past the logo
  glow: f32,        // light from the ball that comes through from behind, only blood has it
}

fn fieldAt(p: vec3f) -> vec4f {
  return textureSampleLevel(field, fieldSampler, p / vec3f(scene.tank.x, scene.top, scene.tank.z) + vec3f(.5, 0, .5), 0);
}
// The same with cubic curves between the voxels, but not along `straight`. Straight lines are faster, but they give small
// drops corners and slanting streaks steps.
fn roundedAt(p: vec3f, straight: vec3f) -> vec4f {
  let size = vec3f(textureDimensions(field));
  let at = (p / vec3f(scene.tank.x, scene.top, scene.tank.z) + vec3f(.5, 0, .5)) * size - .5;
  let f = fract(at);
  let middle = 2. / 3. - f * f * (2. - f) * .5;
  let first = (1. - f) * (1. - f) * (1. - f) / 6. + middle;       // weight of the two voxels before p, in every direction
  let before = mix(at - f - .5 + middle / first, at + .5, straight) / size;
  let after = (at - f + 1.5 + f * f * f / 6. / (1. - first)) / size;
  let low = mix(first, vec3f(1), straight);
  var sum = vec4f(0);
  for (var i = 0; i < 8; i++) {
    let side = vec3<bool>((i & 1) != 0, (i & 2) != 0, (i & 4) != 0);
    let weight = select(low, 1. - low, side);
    let share = weight.x * weight.y * weight.z;
    if (share > 0.) { sum += share * textureSampleLevel(field, fieldSampler, select(before, after, side), 0); }
  }
  return sum;
}

// The nearest point of the logo: the direction away from it, and the distance, negative inside.
fn nearLogo(p: vec3f) -> vec4f {
  let size = vec2f(textureDimensions(outline));
  let at = ((p.xy / scene.cell.xy + scene.origin.xy) * 8. + .5) / size;
  let e = 1.5 / size;
  let flat = textureSampleLevel(outline, fieldSampler, at, 0).x * .5;
  let deep = abs(p.z) - LOGO_DEPTH;
  if (flat < 0. && deep > flat) { return vec4f(0, 0, sign(p.z), deep); }
  let side = vec2f(
    textureSampleLevel(outline, fieldSampler, at + vec2f(e.x, 0), 0).x - textureSampleLevel(outline, fieldSampler, at - vec2f(e.x, 0), 0).x,
    textureSampleLevel(outline, fieldSampler, at + vec2f(0, e.y), 0).x - textureSampleLevel(outline, fieldSampler, at - vec2f(0, e.y), 0).x);
  let n = side / (length(side) + 1e-4);
  if (deep < 0.) { return vec4f(n, 0, flat); }
  let d = length(vec2f(flat, deep));
  return vec4f(vec3f(n * flat, sign(p.z) * deep) / max(d, 1e-4), d);
}
fn toLogo(p: vec3f) -> f32 {
  let at = ((p.xy / scene.cell.xy + scene.origin.xy) * 8. + .5) / vec2f(textureDimensions(outline));
  let d = vec2f(textureSampleLevel(outline, fieldSampler, at, 0).x * .5, abs(p.z) - LOGO_DEPTH);
  return length(max(d, vec2f(0))) + min(max(d.x, d.y), 0.);
}

// How much of a surface is covered in blood, 0 to 1.
fn bloody(s: Surface) -> f32 { return smoothstep(.4, .9, 1. - s.albedo.g / s.albedo.r); }

const LIFE = 55.;                         // for how long blood stays on the concrete, in seconds
// Beside a stain stands when it was touched, not how old it is: a number that grows would be rounded to and fro, and spots
// as old as the film below them would flicker.
fn clock() -> f32 { return fract(scene.time / LIFE); }
fn freshAt(p: vec3f) -> f32 { let stain = fieldAt(p).yw; return stain.x * (1. - clock()) + stain.y; }
// How much blood has been at p, and how much of its time there is over, both from 0 to 1.
fn aged(stain: vec2f) -> vec2f { return vec2f(stain.x, clock() - stain.y / max(stain.x, 1e-3)); }
fn stainAt(p: vec3f, n: vec3f) -> vec2f { return aged(fieldAt(p + n * .02).yw); }
// The film ends where there was hardly enough blood to see it, in its rivulets a little later.
fn rim(runs: f32) -> f32 { return .1 + .25 * runs; }
fn filmed(stain: vec2f, runs: f32) -> f32 { return smoothstep(0., .1, stain.x - rim(runs)); }
// The film it left there. n is the normal of the bare shape.
fn stained(s: Surface, stain: vec2f, n: vec3f, runs: f32) -> Surface {
  let film = filmed(stain, runs);
  if (film == 0.) { return s; }
  // It dries: first it is red and wet, then brown and dull. And it soaks in: little by little the concrete shows through,
  // last where the rivulets were.
  let thin = smoothstep(.35, .65, runs);
  let dry = smoothstep(.04, .3, stain.y * mix(.8, 1.4, thin));
  let depth = 5. * pow(1. - stain.y, 3.5) * mix(1.3, .55, thin) * mix(.4, 1., smoothstep(.0, .5, stain.x - rim(runs)));
  let through = exp(-mix(vec3f(1.1, 2.4, 2.7), vec3f(2.2, 2.8, 3.1), dry) * depth);
  let red = mix(mix(vec3f(.042, .0007, .0004), vec3f(.062, .0011, .0006), thin), vec3f(.026, .0032, .0024), dry);
  let hides = 1. - through.r;
  return Surface(mix(s.albedo, s.albedo * through + red * (.6 + s.albedo * 1.6) * hides, film),
    normalize(mix(s.normal, n, film * mix(.4, .1, dry))), mix(s.gloss, mix(.07, .02, dry), film * hides), s.open, s.sky, s.glow);
}

fn shade(p: vec3f, s: Surface, pixel: vec2f) -> vec3f {
  var direct = beam(p) * step(0., dot(s.normal, scene.sun) + .2);
  if (direct > 0.) { direct *= shadow(p, s.normal, select(.001, HEXAGON * scene.radius, s.glow > 0.), pixel) * scene.lamp; }
  let shine = pow(max(dot(s.normal, normalize(normalize(scene.eye - p) + scene.sun)), 0.), 60.) * 5.;
  // Up in the shaft the light comes from its bright walls, from all around.
  let around = LAMP * scene.lamp * 1.6 * smoothstep(-.05, .3, p.y - scene.tank.y) * (.7 + .3 * s.normal.y);
  return dusk(p, s) + s.albedo * around + LAMP * direct * (s.albedo * max(dot(s.normal, scene.sun), 0.) * SHAFT + shine * s.gloss);
}

// The light outside the beam.
fn dusk(p: vec3f, s: Surface) -> vec3f {
  let view = normalize(scene.eye - p);
  // Light that bounces off the lit patch of floor. Once there is blood, it comes back red.
  let pool = vec3f(0, .1, -.35) - p;
  let bounce = max(dot(s.normal, normalize(pool)) * .75 + .25, 0.) / (.9 + dot(pool, pool));
  let flooded = freshAt(vec3f(0, .06, -.6));
  var light = mix(vec3f(.8, .82, .72), vec3f(.95, .66, .58), flooded) * (bounce * 2.6 + .11) * scene.lamp * s.open;

  // The hatch is a window: everything that faces it gets some of its light.
  let window = vec3f(scene.hatch.x, scene.tank.y + .1, scene.hatch.y) - p;
  let to = normalize(window);
  light += LAMP * SKY * (max(dot(s.normal, to), 0.) * .8 + .2) * max(to.y + .1, 0.) / (.6 + dot(window, window) * .45) * scene.lamp * s.open * s.sky;

  let sheen = pow(max(dot(reflect(-view, s.normal), normalize(vec3f(scene.hatch.x, scene.tank.y, scene.hatch.y) - p)), 0.), 24.) * scene.lamp * .35;
  let ball = ballAt(p, s.normal);
  let at = normalize(scene.ball.xyz - p);
  // Blood swallows strong light. Right beside the ball it stays dark, so it keeps its shape, and it shines wet.
  let wet = bloody(s);
  let soaked = ball / (1. + .25 * wet * ball.r);
  light += soaked * (max(dot(s.normal, at), 0.) * .92 + .08 * s.open);
  let spark = pow(max(dot(s.normal, normalize(view + at)), 0.), 40.) * 2.;

  return s.albedo * light + LAMP * sheen * s.open * s.sky * s.gloss + ball * spark * max(s.gloss, .025 * wet) + soaked * s.glow * vec3f(1., .02, .014);
}

// Film: vignette, tone curve and grain.
fn develop(color: vec3f, p: vec3f, pixel: vec2f) -> vec4f {
  let on = scene.eye + (p - scene.eye) * (scene.eye.z - scene.tank.z * .5) / (scene.eye.z - p.z);
  let half = scene.tank.xy * .5;
  let edge = half - abs(on.xy - vec2f(0, half.y));
  let rim = min(edge.x, edge.y);
  var c = color * mix(.35, 1., smoothstep(0., .9, rim + .1));
  c = c * (2.51 * c + .03) / (c * (2.43 * c + .59) + .14);
  // Washed out like old film, but not the blood: grey would turn its red pink.
  let red = smoothstep(.45, .7, 1. - max(c.g, c.b) / max(c.r, 1e-4));
  c = mix(vec3f(dot(c, vec3f(.3, .6, .1))), c, mix(.85, 1., red));
  return vec4f(select(grainy(c, pixel), c, scene.scaled > 0.), 1);
}
fn grainy(c: vec3f, pixel: vec2f) -> vec3f {
  let film = hash(vec3i(vec2i(pixel), i32(fract(scene.time) * 24.))) - .5;
  return max(c + film * (.004 + .035 * sqrt(max(c.g, 0.))), vec3f(0));
}

// Puts the picture from the upscaler on the screen. It comes in sRGB, and the grain is as fine as the screen.
@group(1) @binding(0) var upscaled: texture_2d<f32>;
@fragment fn presentFragment(v: Screen) -> @location(0) vec4f {
  let c = max(textureLoad(upscaled, vec2i(v.clip.xy), 0).rgb, vec3f(0));
  return vec4f(grainy(select(pow((c + .055) / 1.055, vec3f(2.4)), c / 12.92, c <= vec3f(.04045)), v.clip.xy), 1);
}

// ---- concrete ----
// Everything is solid noise in metres, so it needs no texture coordinates.

// Air bubbles: at most one round hole per cell. Most are tiny, a few are large.
fn pores(at: vec3f) -> f32 {
  let p = TURN * at;
  let cell = vec3i(floor(p));
  let shift = vec3f(hash(cell + 7), hash(cell + 13), hash(cell + 29)) * .5 - .25;
  return smoothstep(0., .1, .34 * pow(hash(cell), 4.) - length(fract(p) - .5 - shift));
}
fn bubbles(p: vec3f) -> f32 {
  let crowd = smoothstep(.35, .7, noise(p * 2.7 + 9.));
  return max(pores(p * 21.), pores(p * 49. + 5.) * .7) * crowd;
}

// Height of the bare surface in metres.
fn relief(p: vec3f) -> f32 {
  return fbm(p * 4., 2) * .012 + fbm(p * 38., 3) * .0022 - bubbles(p) * .003;
}

// Clouds, blotches and sand.
fn tone(p: vec3f) -> vec3f {
  let warp = vec3f(noise(p * 1.9), noise(p * 1.9 + 31.), noise(p * 1.9 + 57.));
  let cloud = fbm(p * .9 + warp * 1.3, 5);
  let blotch = fbm(p * 7. + warp * 2., 4);
  let sand = noise(p * 130.);
  let value = mix(.5, 1.3, smoothstep(.25, .72, cloud)) * mix(.72, 1.16, smoothstep(.25, .7, blotch)) * mix(.88, 1.1, sand);
  return mix(vec3f(1.03, 1., .94), vec3f(.95, 1., 1.02), warp.x) * value * (1. - .6 * bubbles(p));
}

fn bend(n: vec3f, slope: vec3f) -> vec3f {
  return normalize(n - (slope - n * dot(slope, n)));
}

// ---- baked ----
// The bare concrete never changes and the camera stands still. So it is worked out once for every pixel of the
// screen, and a frame only has to light it.

struct Baked {
  @location(0) tone: vec4f,       // albedo, and how wet the floor is
  @location(1) turn: vec4f,       // how the relief bends a wall, or which way the logo faces, and which of them it is
  @location(2) runs: f32,         // the height of the rivulets that blood runs down in
  // The z of the logo, how open the place is, how much light from the hatch the logo leaves it, and the samples of the
  // pixel that the logo covers.
  @location(3) place: vec4f,
}
@group(3) @binding(6) var bakedTone: texture_2d<f32>;
@group(3) @binding(7) var bakedTurn: texture_2d<f32>;
@group(3) @binding(8) var bakedRuns: texture_2d<f32>;
@group(3) @binding(13) var bakedPlace: texture_2d<f32>;
// What the view sees up in the hatch.
@group(3) @binding(10) var hatchGlow: texture_2d<f32>;
@group(3) @binding(11) var hatchBody: texture_2d<f32>;
@group(3) @binding(12) var hatchTurn: texture_2d<f32>;

// Square roots, because eight bits are few for something this dark and this flat.
// Which way a wall faces tells it from the others and from the logo, which has no n here.
fn kind(n: vec3f) -> f32 { return dot(n, vec3f(1, 2, 3)) / 8. + .5; }

fn bake(p: vec3f, albedo: vec3f, turn: vec4f, wet: f32, place: vec4f) -> Baked {
  let runs = fbm(vec3f(p.x * 11., p.y * .9, p.z * 11.) + 40., 3) + (fbm(p * vec3f(34., 12., 34.), 2) - .37) * .3;
  return Baked(vec4f(sqrt(albedo), wet), turn, (runs + .2) / 1.3, place);
}
const BESIDE = array(vec2i(0), vec2i(1, 0), vec2i(-1, 0), vec2i(0, 1), vec2i(0, -1), vec2i(0));
// On an edge a pixel shows two surfaces and only one of them is baked. The other one asks the pixels beside it.
fn bakedPixel(pixel: vec2f, n: vec3f) -> vec2i {
  var at = vec2i(pixel);
  for (var i = 1; i < 6 && abs(textureLoad(bakedTurn, at, 0).a - kind(n)) > .05; i++) { at = vec2i(pixel) + BESIDE[i]; }
  return at;
}
fn baked(at: vec2i) -> Baked {
  let tone = textureLoad(bakedTone, at, 0);
  return Baked(vec4f(tone.rgb * tone.rgb, tone.a), textureLoad(bakedTurn, at, 0) * 2. - 1., textureLoad(bakedRuns, at, 0).x, textureLoad(bakedPlace, at, 0));
}

// ---- cell: back, left, right, floor, ceiling ----

struct Wall {
  @builtin(position) clip: vec4f,
  @location(0) p: vec3f,
  @location(1) @interpolate(flat) n: vec3f,
}

@vertex fn wallVertex(@builtin(vertex_index) i: u32) -> Wall {
  let normals = array(vec3f(0, 0, 1), vec3f(1, 0, 0), vec3f(-1, 0, 0), vec3f(0, 1, 0), vec3f(0, -1, 0));
  let quad = array(vec2f(-1, -1), vec2f(1, -1), vec2f(1, 1), vec2f(-1, -1), vec2f(1, 1), vec2f(-1, 1));
  let n = normals[i / 6];
  let u = select(vec3f(1, 0, 0), vec3f(0, 0, 1), n.x != 0.);
  let corner = -n + u * quad[i % 6].x + abs(cross(n, u)) * quad[i % 6].y;
  let p = corner * scene.tank * .5 + vec3f(0, scene.tank.y * .5, 0);
  return Wall(scene.viewProj * vec4f(p, 1), p, n);
}

// The formwork: large panels that divide the wall evenly, each with four tie holes.
struct Form {
  seam: f32,        // distance to the nearest joint
  tie: f32,         // distance to the nearest tie hole
  below: vec2f,     // position relative to that hole
  id: f32,
}
fn form(p: vec3f, n: vec3f) -> Form {
  let size = select(scene.tank.xz, select(scene.tank.xy, scene.tank.zy, n.x != 0.), n.y == 0.);
  let up = p.y - .45 * step(scene.tank.y, p.y);     // the shaft has a joint of its own
  let at = select(p.xz + size * .5, vec2f(select(p.x, p.z, n.x != 0.) + size.x * .5, up), n.y == 0.);
  let panel = size / max(round(size / vec2f(1.75, 1.)), vec2f(1));
  let local = fract(at / panel) * panel;
  let edge = min(local, panel - local);
  let quarter = panel * .5;
  let below = fract(local / quarter) * quarter - quarter * .5;
  let index = vec2i(floor(at / panel));
  return Form(min(edge.x, edge.y), length(below), below, hash(vec3i(index, i32(n.x * 2. + n.y * 5. + 9.))));
}

fn wallRelief(p: vec3f, n: vec3f) -> f32 {
  let f = form(p, n);
  let joint = smoothstep(.007, .001, f.seam) * .004;
  let tie = smoothstep(.024, .017, f.tie) * .012 * f32(n.y == 0.);
  return relief(p) + (f.id - .5) * .004 - joint - tie;
}

// Distance from the opening in the ceiling.
fn beside(p: vec3f) -> f32 {
  return length(max(abs(p.xz - scene.hatch) - HATCH, vec2f(0)));
}

// joint: how much of the pixel is a joint.
fn wallTone(p: vec3f, n: vec3f, joint: f32) -> vec3f {
  let f = form(p, n);
  var c = tone(p) * mix(.84, 1.12, f.id);
  let upright = f32(n.y == 0.);
  // Joints leak a little cement, tie holes are deep and weep.
  c *= 1. - .55 * joint - .16 * smoothstep(.07, 0., f.seam) * noise(p * 9.);
  c *= 1. - upright * .8 * smoothstep(.021, .015, f.tie);
  let weep = smoothstep(.02, .004, abs(f.below.x + (noise(p * 14.) - .5) * .02)) * smoothstep(0., -.03, f.below.y) * smoothstep(-.34, -.05, f.below.y);
  c *= 1. - upright * .4 * weep * step(.45, hash(vec3i(floor(p * 2.) + n * 3.)));
  // Water from the ceiling: every streak ends at its own height. It comes down the shaft too, and creeps over the edge.
  let column = fbm(vec3f(p.x * 5.5, p.y * .22, p.z * 5.5), 4);
  let streak = smoothstep(0., .1, column - .4 - (scene.tank.y - p.y) * .085);
  c *= 1. - .6 * streak * select(upright, exp(-9. * beside(p)), n.y < 0.);
  // Damp creeping up from the floor.
  let damp = smoothstep(.5, .0, p.y - fbm(p * 3., 3) * .45);
  c *= 1. - upright * .5 * damp;
  // Hairline cracks, only here and there.
  let across = dot(p, vec3f(.62, .5, .6)) / 2.6 + (fbm(p * 2.4, 5) - .5) * .3;
  let crack = smoothstep(.0016, .0004, abs(fract(across) - .5)) * smoothstep(.45, .6, noise(p * 1.1 + 71.));
  return c * (1. - .6 * crack);
}

// A round bar seen along its axis. o and d are the ray in the plane across it, relative to the axis.
struct Rod {
  cover: f32,       // how much of the pixel it fills
  at: f32,          // distance along the ray
  n: vec2f,
}
fn rod(o: vec2f, d: vec2f, radius: f32, pixel: f32) -> Rod {
  let closest = -dot(o, d) / dot(d, d);
  let miss = length(o + d * closest);
  let at = closest - sqrt(max(radius * radius - miss * miss, 0.)) / length(d);
  return Rod(smoothstep(pixel, -pixel, miss - radius), at, normalize(o + d * at));
}

@fragment fn wallBake(v: Wall) -> Baked {
  let e = max(length(fwidth(v.p)) * .5, .0015);
  let right = dpdx(v.p) / 3.;
  let down = dpdy(v.p) / 3.;
  var p = v.p;
  var n = v.n;
  var rust = 0.;
  if (v.n.y < -.5) {
    // Behind the opening lies the wall of the shaft. Rust runs down it from where the bars go in.
    p += normalize(v.p - scene.eye) * shaftAt(v.p);
    let q = p - vec3f(scene.hatch.x, scene.tank.y, scene.hatch.y);
    let back = HATCH.y + q.z < HATCH.x - abs(q.x);
    if (q.y > 0.) { n = select(vec3f(-sign(q.x), 0, 0), vec3f(0, 0, 1), back); }
    let along = select(abs(q.z), abs(fract(q.x / BAR_GAP) - .5) * BAR_GAP, back);
    rust = smoothstep(.05, .0, along + (noise(p * vec3f(50., 7., 50.)) - .5) * .06) * smoothstep(BAR_RISE + .03, BAR_RISE - .03, q.y);
    rust *= exp(-25. * beside(p));
  }
  // On a small screen a joint is thinner than a pixel and would break up into dashes, so this looks at nine places in each.
  var joint = 0.;
  for (var i = 0; i < 9; i++) { joint += smoothstep(.006, .002, form(p + right * f32(i % 3 - 1) + down * f32(i / 3 - 1), n).seam) / 9.; }
  var slope = vec3f(-wallRelief(p, n));
  for (var i = 0; i < 3; i++) { slope[i] += wallRelief(p + e * vec3f(vec3(i) == vec3(0, 1, 2)), n); }
  let puddle = smoothstep(.42, .6, fbm(p * vec3f(1.7, 1, 1.7) + 3., 3)) * f32(v.n.y > .5);
  slope /= e;
  let turn = vec4f(sign(slope) * sqrt(min(abs(slope) * .5, vec3f(1))) * .5 + .5, kind(v.n));
  // Right beside the logo hardly any light gets in.
  let open = openAt(v.p, v.n) * (1. - .6 * exp(-22. * max(boxes(v.p), 0.)));
  return bake(p, .27 * wallTone(p, n, joint) * mix(vec3f(1), vec3f(.5, .27, .15), rust * .7), turn, puddle, vec4f(0, open, 0));
}

// The bare wall at p. Corners are dark, and so is everything close to the logo.
fn wallSurface(p: vec3f, n: vec3f, b: Baked) -> Surface {
  let size = scene.tank;
  let near = vec3f(size.x * .5 - abs(p.x), min(p.y, size.y - p.y), p.z + size.z * .5) + abs(n) * 9.;
  let open = (1. - .6 * exp(-near.x * 3.)) * (1. - .6 * exp(-near.y * 3.)) * (1. - .6 * exp(-near.z * 3.)) * b.place.y;
  let puddle = b.tone.a * f32(n.y > .5);
  let normal = normalize(mix(bend(n, b.turn.xyz * abs(b.turn.xyz) * 2.), n, puddle * .9));
  return Surface(b.tone.rgb * mix(1., .45, puddle), normal, mix(.03, .5, puddle), open, b.place.z, 0.);
}

@fragment fn wallFragment(v: Wall) -> @location(0) vec4f {
  let pixel = bakedPixel(v.clip.xy, v.n);
  let b = baked(pixel);
  var up = Traced(vec4f(0), vec4f(0), vec4f(0));
  if (v.n.y < -.5) {
    let at = vec2i(v.clip.xy);
    up = Traced(textureLoad(hatchGlow, at, 0), textureLoad(hatchBody, at, 0), textureLoad(hatchTurn, at, 0));
  }
  let share = up.glow.a;
  var color = vec3f(0);
  var red = 0.;
  let wall = wallSurface(v.p, v.n, b);
  if (share < 1.) {
    let s = stained(wall, markAt(pixel), v.n, b.runs);
    color = shade(v.p, s, v.clip.xy);
    red = bloody(s);
  }
  var light = up.glow.rgb;
  if (share > 0.) {
    // On the edge of a bar the pixel shows both, the bar and the wall behind it.
    let ray = normalize(v.p - scene.eye);
    let n = normalize(up.turn.xyz);
    let bare = up.body.rgb / share;
    let bar = up.body.a / share;
    let p = v.p + ray * up.turn.w / share;
    let far = shaftAt(v.p);
    let clean = Surface(bare, n, .03, wall.open, 1., 0.);
    var s = stained(clean, stainAt(v.p + ray * far, n), n, b.runs);
    if (bar > 0.) {
      let near = v.p + ray * clamp((up.turn.w / share - far * (1. - bar)) / bar, 0., far);
      let ragged = vec3f(noise(near * 38.), noise(near * 38. + 5.), noise(near * 38. + 9.)) - .5;
      let on = stained(clean, stainAt(near + ragged * .08, n), n, noise(near * 55.));
      s = Surface(mix(s.albedo, on.albedo, bar), mix(s.normal, on.normal, bar), mix(s.gloss, on.gloss, bar), wall.open, 1., 0.);
    }
    color = mix(color, dusk(p, s), share);
    red = mix(red, bloody(s), share);
    light *= mix(vec3f(1), s.albedo / bare, share);
  }
  return develop(air(color + light * scene.lamp, v.p, red), v.p, v.clip.xy);
}
