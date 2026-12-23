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
  ball: vec4f,      // where it is, and how bright it glows
}
@group(0) @binding(0) var<uniform> scene: Scene;
@group(1) @binding(0) var shadowMap: texture_depth_2d;
@group(1) @binding(1) var shadowSampler: sampler_comparison;
@group(2) @binding(0) var field: texture_3d<f32>;       // x: density of the blood, y: stains it left
@group(2) @binding(1) var fieldSampler: sampler;
@group(2) @binding(2) var outline: texture_2d<f32>;     // distance to the outline of the letter, 1 is half a metre

const LAMP = vec3f(.88, 1., .94);         // cold, slightly sick
const HATCH = vec2f(1.15, .62);           // half size of the opening in the ceiling
const BAR_GAP = .29;
const BAR = .034;                         // radius of a bar
const BAR_RISE = .13;                     // how far up the shaft the bars sit
const SHAFT = 6.;                         // light in the beam
const SKY = 2.2;                          // light that the hatch spreads through the whole cell
const LETTER_DEPTH = .253;                // half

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

// Shadow of the letter: sharp at the contact, softer further away.
fn shadow(p: vec3f, n: vec3f, pixel: vec2f) -> f32 {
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
  let radius = clamp(gap / hits * .1, .001, .03);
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
  glow: f32,        // light from the ball that comes through from behind
}

fn fieldAt(p: vec3f) -> vec2f {
  return textureSampleLevel(field, fieldSampler, p / vec3f(scene.tank.x, scene.top, scene.tank.z) + vec3f(.5, 0, .5), 0).xy;
}

// The nearest point of the letter: the direction away from it, and the distance, negative inside.
fn letterAt(p: vec3f) -> vec4f {
  let size = vec2f(textureDimensions(outline));
  let at = ((p.xy / scene.cell.xy + scene.origin.xy) * 8. + .5) / size;
  let e = 1.5 / size;
  let flat = textureSampleLevel(outline, fieldSampler, at, 0).x * .5;
  let deep = abs(p.z) - LETTER_DEPTH;
  if (flat < 0. && deep > flat) { return vec4f(0, 0, sign(p.z), deep); }
  let side = vec2f(
    textureSampleLevel(outline, fieldSampler, at + vec2f(e.x, 0), 0).x - textureSampleLevel(outline, fieldSampler, at - vec2f(e.x, 0), 0).x,
    textureSampleLevel(outline, fieldSampler, at + vec2f(0, e.y), 0).x - textureSampleLevel(outline, fieldSampler, at - vec2f(0, e.y), 0).x);
  let n = side / (length(side) + 1e-4);
  if (deep < 0.) { return vec4f(n, 0, flat); }
  let d = length(vec2f(flat, deep));
  return vec4f(vec3f(n * flat, sign(p.z) * deep) / max(d, 1e-4), d);
}
fn toLetter(p: vec3f) -> f32 {
  let at = ((p.xy / scene.cell.xy + scene.origin.xy) * 8. + .5) / vec2f(textureDimensions(outline));
  let d = vec2f(textureSampleLevel(outline, fieldSampler, at, 0).x * .5, abs(p.z) - LETTER_DEPTH);
  return length(max(d, vec2f(0))) + min(max(d.x, d.y), 0.);
}

// A film of blood where it has been. n is the normal of the bare shape.
fn stained(s: Surface, p: vec3f, n: vec3f) -> Surface {
  // The field is coarse. Looking a little beside the point gives the stain a ragged edge.
  let ragged = vec3f(noise(p * 13.), noise(p * vec3f(9., 4., 9.) + 5.), noise(p * 13. + 9.)) - .5;
  let stain = fieldAt(p + n * .02 + (ragged - n * dot(ragged, n)) * .08).y;
  if (stain < .01) { return s; }
  let runs = fbm(vec3f(p.x * 11., p.y * .9, p.z * 11.) + 40., 3) + (fbm(p * vec3f(34., 12., 34.), 2) - .37) * .3;
  let film = smoothstep(.0, .3, stain - runs * .95);
  let thick = smoothstep(.1, .7, stain - runs);
  let red = mix(vec3f(.062, .0011, .0006), vec3f(.042, .0007, .0004), thick);
  return Surface(mix(s.albedo, red * (.6 + s.albedo * 1.6), film), normalize(mix(s.normal, n, film * .4)), mix(s.gloss, .07, film), s.open, s.glow);
}

fn shade(p: vec3f, s: Surface, pixel: vec2f) -> vec3f {
  let view = normalize(scene.eye - p);
  let direct = beam(p) * shadow(p, s.normal, pixel) * scene.lamp;
  var light = LAMP * max(dot(s.normal, scene.sun), 0.) * direct * SHAFT;

  // Light that bounces off the lit patch of floor. Once there is blood, it comes back red.
  let pool = vec3f(0, .1, -.35) - p;
  let bounce = max(dot(s.normal, normalize(pool)) * .75 + .25, 0.) / (.9 + dot(pool, pool));
  let flooded = fieldAt(vec3f(0, .06, -.6)).y;
  light += mix(vec3f(.8, .82, .72), vec3f(.95, .66, .58), flooded) * (bounce * 2.6 + .11) * scene.lamp * s.open;

  // The hatch is a window: everything that faces it gets some of its light.
  let window = vec3f(scene.hatch.x, scene.tank.y + .1, scene.hatch.y) - p;
  let to = normalize(window);
  light += LAMP * SKY * (max(dot(s.normal, to), 0.) * .8 + .2) * max(to.y + .1, 0.) / (.6 + dot(window, window) * .45) * scene.lamp * s.open;

  let shine = pow(max(dot(s.normal, normalize(view + scene.sun)), 0.), 60.) * direct * 5.;
  let sheen = pow(max(dot(reflect(-view, s.normal), normalize(vec3f(scene.hatch.x, scene.tank.y, scene.hatch.y) - p)), 0.), 24.) * scene.lamp * .35;
  let ball = ballAt(p + s.normal * .03, pixel);
  let at = normalize(scene.ball.xyz - p);
  light += ball * (max(dot(s.normal, at), 0.) * .92 + .08 * s.open);
  let spark = pow(max(dot(s.normal, normalize(view + at)), 0.), 40.) * 2.;

  return s.albedo * light + LAMP * (shine + sheen * s.open) * s.gloss + ball * (spark * s.gloss + s.glow * vec3f(1., .02, .014));
}

// Smoke between the glass and p, lit by the beam and cut by the letter.
fn air(color: vec3f, p: vec3f, pixel: vec2f) -> vec3f {
  let ray = p - scene.eye;
  let start = scene.eye + ray * (scene.eye.z - scene.tank.z * .5) / (scene.eye.z - p.z);
  let path = p - start;
  let far = length(path);
  let jitter = hash(vec3i(vec2i(pixel), i32(fract(scene.time) * 60.) + 99));
  var glow = 0.;
  for (var i = 0; i < 22; i++) {
    let q = start + path * (f32(i) + jitter) / 22.;
    let lit = beam(q);
    if (lit < .01) { continue; }
    let s = sunSpace(q);
    let smoke = .25 + 1.5 * pow(noise(q * vec3f(2.3, 1.7, 2.3) + vec3f(.06, -.13, .04) * scene.time), 2.);
    glow += lit * smoke * textureSampleCompareLevel(shadowMap, shadowSampler, s.xy, s.z);
  }
  glow *= far / 22. * scene.lamp;
  return color * exp(-far * .16) + LAMP * glow * .115 + halo(start, path / far, far);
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
  let t = floor(fract(scene.time) * 24.);
  let film = hash(vec3i(vec2i(pixel), i32(t))) - .5;
  return vec4f(max(c + film * (.004 + .035 * sqrt(max(c.g, 0.))), vec3f(0)), 1);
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

// ---- letter ----

struct Letter {
  @builtin(position) clip: vec4f,
  @location(0) p: vec3f,
  @location(1) @interpolate(flat) n: vec3f,
}

@vertex fn letterVertex(@location(0) p: vec3f, @location(1) n: vec3f) -> Letter {
  return Letter(scene.viewProj * vec4f(p, 1), p, n);
}

@vertex fn shadowVertex(@location(0) p: vec3f) -> @builtin(position) vec4f {
  return scene.sunProj * vec4f(p, 1);
}

@fragment fn letterFragment(v: Letter) -> @location(0) vec4f {
  let e = max(length(fwidth(v.p)) * .5, .0015);
  let h = relief(v.p);
  let slope = vec3f(relief(v.p + vec3f(e, 0, 0)), relief(v.p + vec3f(0, e, 0)), relief(v.p + vec3f(0, 0, e))) - h;
  let normal = bend(v.n, slope / e);

  // Water that ran down the faces, and worn, paler edges.
  let runs = smoothstep(.5, .8, fbm(vec3f(v.p.x * 8., v.p.y * .6, v.p.z * 8.), 3));
  let worn = f32(abs(v.n.z) > .05 && abs(v.n.z) < .95) * smoothstep(.35, .6, noise(v.p * 17.));
  let albedo = vec3f(.33) * tone(v.p * 1.4 + 20.) * (1. - .45 * runs) * (1. + .35 * worn);

  let open = mix(.6, 1., smoothstep(0., .9, v.p.y));
  let color = shade(v.p, stained(Surface(albedo, normal, .03, open, 0.), v.p, v.n), v.clip.xy);
  return develop(air(color, v.p, v.clip.xy), v.p, v.clip.xy);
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
  let at = select(p.xz + size * .5, select(vec2f(p.x + size.x * .5, p.y), vec2f(p.z + size.x * .5, p.y), n.x != 0.), n.y == 0.);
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

fn wallTone(p: vec3f, n: vec3f) -> vec3f {
  let f = form(p, n);
  var c = tone(p) * mix(.84, 1.12, f.id);
  let upright = f32(n.y == 0.);
  // Joints leak a little cement, tie holes are deep and weep.
  c *= 1. - .55 * smoothstep(.006, .002, f.seam) - .16 * smoothstep(.07, 0., f.seam) * noise(p * 9.);
  c *= 1. - upright * .8 * smoothstep(.021, .015, f.tie);
  let weep = smoothstep(.02, .004, abs(f.below.x + (noise(p * 14.) - .5) * .02)) * smoothstep(0., -.03, f.below.y) * smoothstep(-.34, -.05, f.below.y);
  c *= 1. - upright * .4 * weep * step(.45, hash(vec3i(floor(p * 2.) + n * 3.)));
  // Water from the ceiling: every streak ends at its own height.
  let column = fbm(vec3f(p.x * 5.5, p.y * .22, p.z * 5.5), 4);
  let streak = smoothstep(0., .1, column - .4 - (scene.tank.y - p.y) * .085);
  c *= 1. - upright * .6 * streak;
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

// Rusty steel between the glare of the shaft above and the dark room below.
fn steel(q: vec3f, n: vec3f, ray: vec3f) -> vec3f {
  let scale = fbm(q * vec3f(38., 38., 13.), 4);
  let normal = normalize(n + (vec3f(noise(q * 45.), noise(q * 45. + 7.), noise(q * 45. + 19.)) - .5) * .35);
  let mirror = reflect(ray, normal);
  let glare = LAMP * mix(.05, 1.5, smoothstep(-.1, .55, mirror.y));
  let sky = LAMP * (.1 + 1.6 * smoothstep(-.5, .9, normal.y));
  let rust = mix(vec3f(.05, .045, .042), vec3f(.17, .085, .045), smoothstep(.35, .6, scale));
  let worn = smoothstep(.6, .3, scale);
  return (rust * sky + glare * mix(.03, .12, worn)) * scene.lamp;
}

// Looking up into the hatch: the lit concrete of the shaft with the bars in front of it.
// p is where the view passes the ceiling, h the same relative to the centre of the hatch.
fn lookUp(p: vec3f, h: vec2f, pixel: f32) -> vec3f {
  let ray = normalize(p - scene.eye);
  let t = (sign(ray.xz) * HATCH - h) / ray.xz;
  let back = t.y < t.x;
  let far = min(t.x, t.y);
  let q = p + ray * far;
  let n = select(vec3f(-sign(ray.x), 0, 0), vec3f(0, 0, 1), back);
  let rise = q.y - p.y;
  let local = vec3f(h.x, 0., h.y) + ray * far;

  // Concrete. Below the bars it lies in their shadow, and rust has run down from every one of them.
  let lit = max(dot(bend(n, vec3f(0, (fbm(q * 30., 3) - .45) * .5, 0)), scene.sun), 0.) + .07;
  let shade = mix(bars(hatch(q), .008), 1., smoothstep(-.005, .01, rise - BAR_RISE));
  let along = select(abs(local.z), abs(fract(local.x / BAR_GAP) - .5) * BAR_GAP, back);
  let stain = smoothstep(.05, .01, along + (noise(q * 40.) - .5) * .03) * smoothstep(BAR_RISE + .02, BAR_RISE - .03, rise);
  let touch = 1. - .75 * exp(-max(length(vec2f(along, rise - BAR_RISE)) - BAR, 0.) * 45.);
  let wet = smoothstep(.1, .5, fieldAt(q + n * .03).y - fbm(vec3f(q.xz * 11., q.y).xzy, 3) * .8);
  let skin = mix(vec3f(1), tone(q * 3.1), .4) * (1. - .3 * bubbles(q)) * mix(vec3f(1), vec3f(.3, .008, .006), wet);
  var color = skin * .42 * mix(vec3f(1), vec3f(.42, .22, .13), stain * .8) * touch;
  color *= LAMP * (lit * mix(.18, 1., shade)) * SHAFT * scene.lamp * mix(.3, 1.5, smoothstep(0., .6, rise));

  // The cross bar lies on top of the long bars, so it is drawn first.
  let width = pixel * (length(p - scene.eye) + .2);
  let up = p.y + BAR_RISE;
  let cross = rod(vec2f(h.y, p.y - up - BAR * 1.5), ray.zy, BAR * .8, width);
  if (cross.at < far) {
    color = mix(color, steel(p + ray * cross.at, vec3f(0, cross.n.y, cross.n.x), ray), cross.cover);
  }
  // Long bars, far to near.
  let toBars = h.x + ray.x * BAR_RISE / ray.y;
  let nearest = floor(toBars / BAR_GAP);
  for (var i = 1.; i > -1.5; i -= 1.) {
    let axis = (nearest + .5 + i * sign(ray.x)) * BAR_GAP;
    let long = rod(vec2f(h.x - axis, p.y - up), ray.xy, BAR, width);
    if (abs(axis) < HATCH.x && long.at < far) {
      let on = p + ray * long.at;
      let wet = smoothstep(.15, .5, fieldAt(on - ray * .03).y);
      color = mix(color, mix(steel(on, vec3f(long.n, 0), ray), vec3f(.07, .0015, .001) * (.5 + 2. * max(long.n.y, 0.)), wet), long.cover);
    }
  }
  return color;
}

@fragment fn wallFragment(v: Wall) -> @location(0) vec4f {
  let e = max(length(fwidth(v.p)) * .5, .0015);
  let h = wallRelief(v.p, v.n);
  let slope = vec3f(
    wallRelief(v.p + vec3f(e, 0, 0), v.n),
    wallRelief(v.p + vec3f(0, e, 0), v.n),
    wallRelief(v.p + vec3f(0, 0, e), v.n)) - h;
  let normal = bend(v.n, slope / e);
  let albedo = vec3f(.27) * wallTone(v.p, v.n);
  let pixel = length(fwidth(normalize(v.p - scene.eye))) * .6;

  // Corners are dark, and so is the floor under the letter.
  let size = scene.tank;
  let near = vec3f(size.x * .5 - abs(v.p.x), min(v.p.y, size.y - v.p.y), v.p.z + size.z * .5) + abs(v.n) * 9.;
  var open = (1. - .6 * exp(-near.x * 3.)) * (1. - .6 * exp(-near.y * 3.)) * (1. - .6 * exp(-near.z * 3.));
  let foot = length(max(abs(v.p.xz) - vec2f(.9, .2), vec2f(0)));
  open *= 1. - .6 * exp(-foot * 4.) * f32(v.n.y > .5);

  let puddle = smoothstep(.42, .6, fbm(v.p * vec3f(1.7, 1, 1.7) + 3., 3)) * f32(v.n.y > .5);
  let s = Surface(albedo * mix(1., .45, puddle), normalize(mix(normal, v.n, puddle * .9)), mix(.03, .5, puddle), open, 0.);
  var color = shade(v.p, stained(s, v.p, v.n), v.clip.xy);

  if (v.n.y < -.5) {
    // The rim is chipped and catches the light of the shaft.
    let opening = v.p.xz - scene.hatch;
    let chip = max(fbm(v.p * 8., 3) - .45, 0.) * .07;
    let past = abs(opening) - HATCH;
    let rim = max(past.x, past.y);
    color += albedo * LAMP * scene.lamp * (1.5 * exp(-max(rim, 0.) * 40.) + .25 * exp(-max(rim, 0.) * 6.));
    let broken = tone(v.p * 3.) * LAMP * scene.lamp * .16 * (.5 + noise(v.p * 50.));
    color = mix(color, broken, smoothstep(.004, -.004, rim - chip));
    if (rim < 0.) { color = mix(color, lookUp(v.p, opening, pixel), smoothstep(0., -.006, rim)); }
  }
  return develop(air(color, v.p, v.clip.xy), v.p, v.clip.xy);
}
