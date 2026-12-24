// ---- blood ----
// The particles are spread over a grid three or four times finer than the simulation's and blurred into a smooth
// density, see FINE and COARSE in main.js. There is blood wherever it exceeds LEVEL. Whatever the blood has touched
// stays stained.
// How fast it moves travels along with the density: in the upper bits while it is summed up, in the second half after that.

const LEVEL = .3;                         // the density at rest is 1
const REST = 8. / (FINER * FINER * FINER); // particles per voxel at rest
const STREAK = .05;                       // seconds
const STEPS = 8;
const FASTEST = 8.;                       // metres per second

// Four particles, as in sim/bath.blood: where they are, how full the tank is around them, how fast they move, and a
// number from 0 to 1 that each of them keeps.
struct Four { x: vec4f, y: vec4f, z: vec4f, around: vec4f, vx: vec4f, vy: vec4f, vz: vec4f, own: vec4f }
@group(1) @binding(2) var<storage, read> particles: array<Four>;
@group(1) @binding(4) var<storage, read_write> splats: array<atomic<u32>>;
@group(1) @binding(4) var<storage, read_write> counted: array<u32>;     // the same, once all are in
@group(1) @binding(5) var<storage, read_write> workA: array<u32>;
@group(1) @binding(6) var<storage, read_write> workB: array<u32>;
@group(1) @binding(7) var<storage, read_write> stains: array<u32>;
@group(1) @binding(8) var fieldOut: texture_storage_3d<rgba16float, write>;
@group(1) @binding(9) var<storage, read_write> fine: array<u32>;

fn placeOf(i: u32) -> vec3f { return vec3f(particles[i / 4].x[i % 4], particles[i / 4].y[i % 4], particles[i / 4].z[i % 4]); }
fn speedOf(i: u32) -> vec3f { return vec3f(particles[i / 4].vx[i % 4], particles[i / 4].vy[i % 4], particles[i / 4].vz[i % 4]); }

// From the simulation's grid to metres, moved on to the moment of this frame.
fn world(p: vec3f, v: vec3f) -> vec3f {
  let half = vec2f(scene.tank.x, scene.tank.z) * .5 - .01;
  let q = (p + v * scene.age - scene.origin) * scene.cell;
  return vec3f(clamp(q.x, -half.x, half.x), max(q.y, .01), clamp(q.z, -half.y, half.y));
}

const TICKS = 16.;                        // a second, for the time in a stain
fn coverOf(stain: u32) -> f32 { return f32(stain & 0xffff) / 65534.; }
fn ageOf(stain: u32) -> f32 {
  let now = scene.time * TICKS;
  return (f32((u32(now) - (stain >> 16)) & 0xffff) + fract(now)) / (TICKS * LIFE);
}
fn stainOf(cover: f32, age: f32) -> u32 {
  let now = scene.time * TICKS;
  return u32(cover * 65534. + .5) | ((u32(now) - u32(max(age * TICKS * LIFE - fract(now), 0.) + .5)) << 16);
}

const RUNS = .07;                         // blood runs down until it is this old, about four seconds
const STILL = .077;                       // under blood that lies still a stain is at least this old, so nothing runs down from it

fn index(at: vec3i, size: vec3i) -> i32 {
  let p = clamp(at, vec3i(0), size - 1);
  return p.x + size.x * (p.y + size.y * p.z);
}

@compute @workgroup_size(64) fn splat(@builtin(global_invocation_id) id: vec3u) {
  if (f32(id.x) >= scene.count) { return; }
  let p = placeOf(id.x);
  let v = speedOf(id.x);
  let around = particles[id.x / 4].around[id.x % 4];
  let spin = particles[id.x / 4].own[id.x % 4] * 6.2832;
  let size = vec3i(textureDimensions(fieldOut));
  // Blood clings to the logo: close to it, it lies down on the surface and spreads out there.
  let here = world(p, v);
  var near = nearLogo(here);
  var film = smoothstep(1.04, .4, near.w / scene.cell.x);
  // Single drops do the same on the walls, instead of rolling down as beads.
  let thin = smoothstep(.6, .2, around);
  let side = scene.tank.x * .5 - abs(here.x);
  let back = here.z + scene.tank.z * .5;
  // Where the logo stands in the pool there is nothing to cling to.
  film *= max(thin, smoothstep(.45, .6, tall(here)));
  if (min(side, back) < near.w) {
    near = select(vec4f(0, 0, 1, back), vec4f(-sign(here.x), 0, 0, side), side < back);
    film = smoothstep(1.04, .4, near.w / scene.cell.x) * thin * smoothstep(.1, .3, tall(here));
  }
  // Blood that has come to rest low down is a pool, so it spreads out level.
  let rest = (1. - film) * smoothstep(1., .7, tall(here)) * smoothstep(16., 6., length(v));
  let up = normalize(mix(scene.up, near.xyz, film) + 1e-5);
  let across = normalize(cross(up, vec3f(.3, .5, .8)) + 1e-5);
  let along = cross(up, across);
  let spread = scene.cell.x * (.5 * film + 1.8 * rest);
  // Fast blood is drawn out into strands: every particle covers the way of the last few milliseconds.
  // Where there is little of it, it counts for more, or it would drop below LEVEL and vanish in mid air.
  // A single particle in the air is a drop, some are larger than others.
  let alone = smoothstep(.2, .09, around) * smoothstep(.5, 2., length(v * scene.cell));
  // On concrete it leaves an even line, long enough to close the gap between two pictures.
  let streak = STREAK * mix(1., mix(.35, .67, film), alone);
  let long = length(v * scene.cell) * streak / (scene.cell.x / 4.);
  let weight = mix(1., mix(2.6, mix(1.5, 2.3, fract(spin * 7.)), alone) * max(1., long / 3.4), smoothstep(.4, .12, around));
  let fast = min(length(v * scene.cell) / FASTEST, 1.);
  for (var s = 0; s < STEPS; s++) {
    let turn = spiral(s, STEPS, spin) * spread;
    let back = f32(s) / f32(STEPS - 1);
    let share = weight * mix(1.4 - .8 * back, 1., film) / f32(STEPS);      // drops in the air get a tail
    var q = world(p - v * back * streak, v) - near.xyz * max(near.w, 0.) * film + across * turn.x + along * turn.y;
    // What would lie behind a wall, in the logo or under the floor is in front of it, or blood would pile up there.
    q -= 2. * min(near.w * (1. - film) + dot(across * turn.x + along * turn.y, near.xyz), 0.) * near.xyz;
    let behind = max(abs(q) - vec3f(scene.tank.x, 99., scene.tank.z) * .5, vec3f(0));
    q -= 2. * behind * sign(q);
    q.y = abs(q.y);
    let at = (q / vec3f(scene.tank.x, scene.top, scene.tank.z) + vec3f(.5, 0, .5)) * vec3f(size) - .5;
    let base = vec3i(floor(at));
    let part = fract(at);
    for (var c = 0; c < 8; c++) {
      let corner = vec3i(c & 1, (c >> 1) & 1, c >> 2);
      let w = mix(1. - part, part, vec3f(corner));
      let much = w.x * w.y * w.z * share;
      atomicAdd(&splats[index(base + corner, size)], u32(much * 4096. + .5) + (u32(much * fast * 256. + .5) << 20));
    }
  }
}
@compute @workgroup_size(8, 8, 4) fn blurX(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var sum = vec2f(0);
  for (var i = -4; i <= 4; i++) {
    let both = counted[index(at + vec3i(i, 0, 0), size)];
    sum += vec2f(vec2u(both & 0xfffff, both >> 20)) * BLUR[abs(i)];
  }
  workA[index(at, size)] = pack2x16float(sum / vec2f(4096, 256) / REST);
}
@compute @workgroup_size(8, 8, 4) fn blurY(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var sum = vec2f(0);
  for (var i = -4; i <= 4; i++) { sum += unpack2x16float(workA[index(at + vec3i(0, i, 0), size)]) * BLUR[abs(i)]; }
  workB[index(at, size)] = pack2x16float(sum);
}
@compute @workgroup_size(8, 8, 4) fn blurZ(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var sum = vec2f(0);
  for (var i = -4; i <= 4; i++) { sum += unpack2x16float(workB[index(at + vec3i(0, 0, i), size)]) * BLUR[abs(i)]; }
  fine[index(at, size)] = pack2x16float(sum);
}

// The same once more, twice as wide. Pools and streams take this one, it is as smooth as thick blood.
@compute @workgroup_size(8, 8, 4) fn softX(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var sum = 0.;
  for (var i = -3; i <= 3; i++) { sum += min(unpack2x16float(fine[index(at + vec3i(i * 2, 0, 0), size)]).x, 1.2) * SOFT[abs(i)]; }
  workA[index(at, size)] = bitcast<u32>(sum);
}
@compute @workgroup_size(8, 8, 4) fn softY(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var sum = 0.;
  for (var i = -3; i <= 3; i++) { sum += bitcast<f32>(workA[index(at + vec3i(0, i * 2, 0), size)]) * SOFT[abs(i)]; }
  workB[index(at, size)] = bitcast<u32>(sum);
}

@compute @workgroup_size(8, 8, 4) fn softZ(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  let here = index(at, size);
  var soft = 0.;
  for (var i = -3; i <= 3; i++) { soft += bitcast<f32>(workB[index(at + vec3i(0, 0, i * 2), size)]) * SOFT[abs(i)]; }
  let both = unpack2x16float(fine[here]);
  let sharp = both.x;

  // A stain runs down slowly and gets thinner on its way. The lower half of its number is how much blood there was, the
  // upper half when it was last touched.
  // Nothing runs down from blood that lies still, or it would never end.
  // It comes from the voxel above. When the phone leans, that is the one beside it in some of the frames.
  let lean = abs(scene.up);
  let steps = lean.x + lean.y + lean.z;
  let turn = fract(scene.frame * .618) * steps;
  let side = select(select(vec3f(0, 1, 0), vec3f(0, 0, sign(scene.up.z)), turn < lean.x + lean.z), vec3f(sign(scene.up.x), 0, 0), turn < lean.x);
  let higher = index(at + vec3i(side), size);
  let above = stains[higher];
  let there = unpack2x16float(fine[higher]);
  let feeds = ageOf(above) < RUNS && (there.x < LEVEL * .5 || there.y * FASTEST > there.x * .2);
  let had = coverOf(stains[here]);
  let more = select(0., max(coverOf(above) * exp(-1.88 / FINER * scene.cell.y) - had, 0.) * min(scene.dt * 3.5 * FINER * steps, 1.), feeds);
  let touches = smoothstep(.3, 3., sharp / LEVEL);
  var stain = vec2f(max(had + more, touches), 0);
  stain.y = min((had * ageOf(stains[here]) + more * ageOf(above)) / max(stain.x, 1e-4), 1. - smoothstep(.15, .45, touches));
  if (stain.y >= 1.) { stain.x = 0.; }
  stains[here] = stainOf(stain.x, stain.y);

  // Smooth where there is much blood, sharp in thin strands and on the logo.
  let p = ((vec3f(at) + .5) / vec3f(size) - vec3f(.5, 0, .5)) * vec3f(scene.tank.x, scene.top, scene.tank.z);
  let skin = smoothstep(.8, .24, toLogo(p) / scene.cell.x) * smoothstep(.4, .55, tall(p));
  let sum = max(soft * (1. - skin), sharp * mix(.8, 1., skin));
  // The logarithm of a blurred drop is a round parabola. Interpolated, it stays round, the density itself does not.
  let level = LEVEL * max(1. + .25 * log(max(sum, 1e-6) / LEVEL), 0.);
  textureStore(fieldOut, at, vec4f(level, stain.x, both.y / max(sharp, 1e-3) * FASTEST, stain.x * (clock() - stain.y)));
}

// The camera stands still, so the concrete it sees has a stain of its own for every pixel. From the voxels their edges would
// be stairs.
const NEW = 0xffffffffu;                  // a pixel that nothing is known about yet, the picture has changed its size
@group(1) @binding(10) var<storage, read> marksBefore: array<u32>;      // those of the last frame
@group(1) @binding(11) var<storage, read_write> marksOut: array<u32>;
@group(3) @binding(15) var<storage, read> marks: array<u32>;
fn markAt(at: vec2i) -> vec2f {
  let mark = marks[at.x + at.y * i32(textureDimensions(bakedTurn).x)];
  return vec2f(coverOf(mark), ageOf(mark));
}

const SPREAD = .0009;                     // how far it spreads to the sides on a metre down, in square metres
const AROUND_IT = array(vec2f(0, -1), vec2f(0, 0), vec2f(0, 1), vec2f(-1, 0), vec2f(1, 0));
// What three pixels in a row give to the one in the middle, when all of it moves on by f of a pixel, up to a half, and spreads.
fn shares(f: f32, spread: f32) -> vec3f { return vec3f(spread + f * f + f, 2. - 2. * (spread + f * f), spread + f * f - f) * .5; }
fn wetness(stain: vec2f) -> f32 { return stain.x * pow(max(1. - stain.y, 0.), 3.); }
@compute @workgroup_size(8, 8) fn mark(@builtin(global_invocation_id) id: vec3u) {
  let size = vec2i(textureDimensions(bakedTurn));
  let at = vec2i(id.xy);
  if (any(at >= size)) { return; }
  // Pores and what has broken off count as if they were filled, or blood would stop there and leave dry lines below.
  var place = placeAt(at);
  if (place.code == 0) { place = wholeAt(glass(vec2f(at) + .5) - scene.eye, place); }
  let q = place.p + place.n * .02;
  let here = at.x + at.y * size.x;
  let old = marksBefore[here];
  var stain = vec2f(coverOf(old), ageOf(old));
  if (old == NEW) {
    stain = stainAt(q, vec3f(0));
    stain.y = max(stain.y, STILL);
  }

  // It runs down 30 cm in a second, along the wall and slower where that leans. On the screen that is seldom a whole number of
  // pixels, so it is a part of three. It also spreads to the sides, that closes narrow gaps, and gets thinner on its way, least
  // in the rivulets.
  let down = place.n * dot(place.n, scene.up) - scene.up;
  let steep = length(down);
  if (steep > .25) {
    let far = scene.dt * .3;
    let pixel = pixelAt(place.p);
    let ray = place.p - scene.eye;
    let seen = down.xy - ray.xy * down.z / ray.z;
    let way = vec2f(seen.x, -seen.y) * far / pixel;
    let f = way - round(way);
    let aside = min(SPREAD * far / (pixel * pixel), .2);
    let y = shares(f.y, .25);
    let x = shares(f.x, max(2. * aside, abs(f.x)) - f.x * f.x);      // as little as it takes, or its edges would blur
    let parts = array(y.x, y.y + x.y - 1., y.z, x.x, x.z);
    var comes = vec2f(0);
    for (var i = 0; i < 5; i++) {
      let step = AROUND_IT[i] - round(way);
      let start = at + select(vec2i(step), vec2i(0), dot(step, way) > 0.);      // nothing comes from below
      if (any(start < vec2i(0)) || any(start >= size) || i32(round(textureLoad(bakedTurn, start, 0).a * 8. - 4.)) != place.code) { continue; }
      let mark = marksBefore[start.x + start.y * size.x];
      let age = ageOf(mark);
      if (mark == NEW || age > RUNS) { continue; }
      comes += parts[i] * coverOf(mark) * vec2f(1, age);
    }
    let thins = mix(1.5, 8., smoothstep(.35, .65, textureLoad(bakedRuns, at, 0).x));
    comes = vec2f(comes.x * exp(-thins * far * steep), comes.y / max(comes.x, 1e-4));
    if (wetness(comes) > wetness(stain)) { stain = comes; }      // over blood that is dry already
  }

  var level = density(q) / LEVEL;
  if (level > .6 && level < 1.4) { level = roundedAt(q, abs(place.n)).x / LEVEL; }      // the edge of the blood
  // On dry blood it leaves a sharp edge, with wet blood it merges. And nothing runs down from blood that lies still.
  let oldest = max(.25 * smoothstep(1.25, 1., level) + .75 * smoothstep(1., .94, level), STILL * smoothstep(.4, .1, fieldAt(q).z));
  stain = vec2f(max(stain.x, smoothstep(.3, 3., exp(4. * (level - 1.)))), min(stain.y, oldest));
  marksOut[here] = stainOf(select(stain.x, 0., stain.y >= 1.), stain.y);
}

// The same particles seen from the light. They are hexagons: a round shape would need a fragment shader to cut it.
@vertex fn dropVertex(@builtin(vertex_index) i: u32, @builtin(instance_index) n: u32) -> @builtin(position) vec4f {
  let q = world(placeOf(n), speedOf(n));
  let turn = array(0., 1., 5., 2., 4., 3.)[i] * 1.0472;
  // The film on the logo has no thickness that could throw a shadow.
  let at = vec2f(cos(turn), sin(turn)) * 1.1 * step(.07, toLogo(q));
  let clip = scene.sunProj * vec4f(q, 1);
  return vec4f(clip.xy + at * scene.radius / 1.7, clip.z + .008, 1);
}

// ---- surface ----

// On a logarithmic scale: LEVEL is still the surface, blood at rest has 1.3 times as much.
fn density(p: vec3f) -> f32 { return fieldAt(p).x; }

fn rounded(p: vec3f) -> f32 { return roundedAt(p, vec3f(0)).x; }

fn slope(p: vec3f, e: f32) -> vec3f {
  return vec3f(
    density(p - vec3f(e, 0, 0)) - density(p + vec3f(e, 0, 0)),
    density(p - vec3f(0, e, 0)) - density(p + vec3f(0, e, 0)),
    density(p - vec3f(0, 0, e)) - density(p + vec3f(0, 0, e)));
}

// How much blood lies along the first 25 cm of a ray, in metres.
fn depthAlong(p: vec3f, d: vec3f) -> f32 {
  var sum = 0.;
  for (var i = 0; i < 6; i++) { sum += smoothstep(LEVEL * .7, LEVEL * 1.25, density(p + d * (f32(i) + .5) * .042)); }
  return sum * .042;
}

// What the cell looks like in the direction r: other blood, the hatch, the lit concrete, darkness.
fn mirror(p: vec3f, r: vec3f) -> vec3f {
  let half = scene.tank * .5;
  if (p.y > scene.tank.y - .03) { return LAMP * scene.lamp * mix(.03, 1.2, smoothstep(-.2, .9, r.y)); }
  let far = (sign(r) * half - (p - vec3f(0, half.y, 0))) / r;
  let t = min(far.x, min(far.y, far.z));
  // Other blood dims it softly, the logo shows as a dark shape with its lit and its bloody parts.
  var s = .08;
  var clear = 1.;
  for (var i = 0; i < 16 && s < t; i++) {
    let q = p + r * s;
    let away = toLogo(q);
    clear = min(clear, 1. - smoothstep(LEVEL * 1.05, LEVEL * 1.32, density(q)));
    if (away < .012 && s > .1) {
      let skin = mix(vec3f(.33), vec3f(.05, .001, .001), smoothstep(.2, .6, freshAt(q)));
      return skin * LAMP * scene.lamp * (.16 + 1.6 * beam(q)) * clear;
    }
    s += clamp(away, .03, .3);
  }
  return outside(p, r, far, t) * clear + vec3f(.03, .0007, .0005) * (1. - clear);
}
fn outside(p: vec3f, r: vec3f, far: vec3f, t: f32) -> vec3f {
  let q = p + r * t;
  if (t == far.y && r.y > 0.) {
    let h = q.xz - scene.hatch;
    let inside = max(1. - h * h / (HATCH * HATCH * 1.1), vec2f(0));
    return LAMP * scene.lamp * (.012 + 8. * inside.x * inside.y * smoothstep(0., 1.2, t));
  }
  if (t == far.z && r.z > 0.) { return vec3f(.004); }
  let n = -sign(r) * vec3f(vec3(t) == far);
  return LAMP * scene.lamp * .27 * (beam(q) * max(dot(n, scene.sun), 0.) * SHAFT + .16);
}

// How much of what lies at the distance t do the bars of the grate hide? p is where the ray passes the ceiling.
fn barred(p: vec3f, ray: vec3f, t: f32) -> f32 {
  let h = p.x - scene.hatch.x;
  let nearest = floor((h + ray.x * BAR_RISE / ray.y) / BAR_GAP);
  var hidden = 0.;
  for (var i = -1.; i < 1.5; i += 1.) {
    let long = rod(vec2f(h - (nearest + .5 + i) * BAR_GAP, -BAR_RISE), ray.xy, BAR, .002);
    if (long.at < t) { hidden = max(hidden, long.cover); }
  }
  return hidden;
}

// The way of the view from the glass until it leaves the cell. It may go on up the shaft, through an opening that is
// `wider` than the hatch.
struct Sight {
  start: vec3f,
  ray: vec3f,
  far: f32,
  roof: f32,        // where it passes the ceiling
}
fn sight(at: vec2f, wider: f32) -> Sight {
  let half = scene.tank * .5;
  let start = vec3f(at * half.xy + vec2f(0, half.y), half.z);
  let ray = normalize(start - scene.eye);
  let wall = (sign(ray) * half - (start - vec3f(0, half.y, 0))) / ray;
  var far = min(wall.x, min(wall.y, wall.z));
  let roof = select(99., wall.y, ray.y > 0.);
  let h = (start + ray * roof).xz - scene.hatch;
  // Its front edge is round and broken off, so the view gets in a little earlier there.
  if (far == roof && all(abs(h - vec2f(0, .04)) < HATCH + vec2f(0, .04) + wider)) {
    let side = (sign(ray.xz) * (HATCH + wider) - h) / ray.xz;
    far = roof + min(side.x, side.y);
  }
  return Sight(start, ray, far, roof);
}

// Most of the cell is empty. One ray for every 8 by 8 pixels finds out how far it gets without coming near blood, and
// the rays of the pixels start there. A field that ends softly makes that safe: it is wider than the gaps between them.
const BLOCK = 8.;
const NOWHERE = 99.;
@group(1) @binding(0) var reachOut: texture_storage_2d<r32float, write>;
@group(3) @binding(9) var reached: texture_2d<f32>;

@compute @workgroup_size(8, 8) fn reach(@builtin(global_invocation_id) id: vec3u) {
  let at = (vec2f(id.xy) + .5) * BLOCK / scene.pixels * 2. * vec2f(scene.tank.y / scene.tank.x, 1);
  let v = sight(vec2f(at.x - 1., 1. - at.y), .05);
  let step = scene.cell.x / 2.;
  var t = 0.;
  for (var i = 0; i < 120 && t < v.far && density(v.start + v.ray * t) < .002; i++) { t += step; }
  textureStore(reachOut, id.xy, vec4f(select(max(t - step, 0.), NOWHERE, t >= v.far)));
}
fn reachAt(pixel: vec2f) -> f32 {
  let at = vec2i(floor(pixel / BLOCK - .5));
  let last = vec2i(textureDimensions(reached)) - 1;
  var t = NOWHERE;
  for (var i = 0; i < 4; i++) { t = min(t, textureLoad(reached, clamp(at + vec2i(i & 1, i >> 1), vec2i(0), last), 0).x); }
  return t;
}

// Where the view meets the surface of the blood, from the distance `first` on, and how much of the pixel that is.
fn meet(start: vec3f, ray: vec3f, first: f32, far: f32) -> vec2f {
  let voxel = scene.cell.x / 4.;
  var t = first;
  var near = t;
  var here = density(start + ray * t);
  if (here >= LEVEL) { return vec2f(t, 1); }
  var closest = vec2f(t, here);
  for (var i = 0; i < 100; i++) {
    near = t;
    t = min(t + voxel * 1.5, far);
    let at = start + ray * t;
    here = density(at);
    if (here > closest.y) { closest = vec2f(t, here); }
    if (here >= LEVEL || t >= far || (abs(at.z) < LOGO_DEPTH && toLogo(at) < -voxel)) { break; }
  }
  if (closest.y < LEVEL * .8) { return vec2f(far, 0); }
  let missed = here < LEVEL;
  if (missed) {
    var beside = voxel * .75;
    for (var i = 0; i < 5; i++) {
      let a = density(start + ray * (closest.x - beside));
      let b = density(start + ray * (closest.x + beside));
      if (a > closest.y) { closest = vec2f(closest.x - beside, a); }
      if (b > closest.y) { closest = vec2f(closest.x + beside, b); }
      beside *= .5;
    }
    t = closest.x;
  } else {
    for (var i = 0; i < 4; i++) {
      let middle = (near + t) * .5;
      if (density(start + ray * middle) < LEVEL) { near = middle; } else { t = middle; }
    }
  }
  // The last bit of the way on the round surface.
  here = rounded(start + ray * t);
  if (!missed) {
    let rise = (density(start + ray * (t + voxel * .5)) - density(start + ray * (t - voxel * .5))) / voxel;
    t += clamp((LEVEL - here) / max(rise, .01), -voxel, voxel);
    here = rounded(start + ray * (t + voxel * .5));
  }
  // A view that just misses it still counts for a part within a pixel of the surface, that keeps edges smooth.
  let pixel = scene.tank.y / scene.pixels * (scene.eye.z - (start + ray * t).z) / (scene.eye.z - scene.tank.z * .5);
  let steep = length(slope(start + ray * t, voxel * .5)) / voxel;
  return vec2f(t, 1. - max(LEVEL - here, 0.) / (steep * pixel + 1e-5));
}

// Which way noise rises. It takes the same eight numbers as the noise itself.
fn rise(p: vec3f) -> vec3f {
  let i = vec3i(floor(p));
  let f = fract(p);
  let u = f * f * (3. - 2. * f);
  let a = hash(i);
  let b = hash(i + vec3i(1, 0, 0)) - a;
  let c = hash(i + vec3i(0, 1, 0)) - a;
  let d = hash(i + vec3i(0, 0, 1)) - a;
  let ab = hash(i + vec3i(1, 1, 0)) - a - b - c;
  let ac = hash(i + vec3i(1, 0, 1)) - a - b - d;
  let bc = hash(i + vec3i(0, 1, 1)) - a - c - d;
  let abc = hash(i + 1) - a - b - c - d - ab - ac - bc;
  return 6. * f * (1. - f) * (vec3f(b, c, d) + vec3f(ab, ab, ac) * u.yxx + vec3f(ac, bc, bc) * u.zzy + abc * u.yxx * u.zzy);
}

struct Lit {
  @location(0) color: vec4f,
  @builtin(frag_depth) depth: f32,
}
@fragment fn bloodFragment(v: Screen) -> Lit {
  var t = reachAt(v.clip.xy);
  if (t == NOWHERE) { discard; }
  let half = scene.tank * .5;
  let way = sight(v.at, 0.);
  let start = way.start;
  let ray = way.ray;
  let far = way.far;
  let roof = way.roof;

  let voxel = scene.cell.x / 4.;
  let contact = density(start + ray * t) * f32(t == 0.);
  // A view that only grazes a drop goes on to what lies behind it.
  var cover = 0.;
  var next = t;
  for (var i = 0; i < 2 && next < far && cover < 1.; i++) {
    let hit = meet(start, ray, next, far);
    if (hit.y > cover) {
      t = hit.x;
      cover = hit.y;
    }
    next = hit.x + voxel * 3.;
  }
  if (t > roof) { cover *= (1. - barred(start + ray * roof, ray, t - roof)) * textureLoad(hatchGlow, vec2i(v.clip.xy), 0).a; }
  if (cover <= .02) { discard; }
  let p = start + ray * t;

  // Pressed against the glass it is flat, with a rounded edge, and nothing shines there.
  let flat = smoothstep(LEVEL, LEVEL * 1.27, contact);
  var n = normalize(slope(p, voxel) + slope(p, voxel * 2.) * .5 + ray * -1e-4);
  // Blood that moves is full of waves, drawn out along the way down. Without them it looks like a balloon.
  let speed = textureSampleLevel(field, fieldSampler, p / vec3f(scene.tank.x, scene.top, scene.tank.z) + vec3f(.5, 0, .5), 0).z;
  let wave = (p + vec3f(0, scene.time % 512. * 3.5, 0)) * vec3f(10, 5, 10);
  n = bend(n, (rise(wave) * .45 + rise(wave * 2.5 + 9.) * .16) * smoothstep(.3, 3., speed));
  n = normalize(mix(n, vec3f(0, 0, 1), flat));
  let view = -ray;

  // Thin blood is bright red, deep blood nearly black, and strong light shines through the edges.
  let deep = depthAlong(p, normalize(ray - n));
  // In the full light of the lamp it is darker than paint would be.
  let calm = smoothstep(.7, .97, dot(n, scene.up));
  let albedo = mix(vec3f(.04, .0005, .0003), vec3f(.06, .0008, .0004), exp(-deep * 15.)) * (1. - .25 * beam(p) * (1. - calm));
  var color = shade(p, Surface(albedo, n, 0., 1., 1., .005 + .032 * exp(-deep * 14.)), v.clip.xy);
  var lit = beam(p);
  if (lit > 0.) {
    let q = sunSpace(p + scene.sun * .22);
    var open = 0.;
    for (var i = 0; i < 12; i++) {
      let at = q.xy + spiral(i, 12, 6.2832 * grain(v.clip.xy)) * HEXAGON * scene.radius;
      open += textureSampleCompareLevel(shadowMap, shadowSampler, at, q.z);
    }
    lit *= open / 12.;
  }
  color += LAMP * SHAFT * scene.lamp * lit * vec3f(.014, .0001, .0001) * exp(-depthAlong(p, scene.sun) * 16.);

  // Behind the glass we look into it: light from above gets a little way down.
  color += vec3f(.032, .0005, .0004) * scene.lamp * flat * (.3 + exp(-depthAlong(p + vec3f(0, 0, -.05), vec3f(0, 1, 0)) * 14.));

  // The logo may hide the ball.
  var seen = 1.;
  if (scene.ball.z < 0.) { seen = pastLogo(p, .03); }
  color += glow(p, ray) * seen;

  let bounce = reflect(ray, n);
  // On the outline of a drop the mirror would be a bright line, thinner than a pixel.
  let fresnel = (.03 + mix(.4, .9, calm) * pow(1. - clamp(dot(n, view), mix(.4, .2, calm), 1.), 5.)) * smoothstep(.0, .12, half.z - p.z);
  // The lamp is far brighter than anything it lights: on falling blood it is a sharp white spot in a soft gloss.
  let lamp = max(dot(bounce, scene.sun), 0.);
  let glint = (pow(lamp, 350.) * mix(160., 14., calm) + pow(lamp, 30.) * 3. * (1. - calm)) * lit * scene.lamp;
  let to = scene.ball.xyz - p;
  let miss = length(cross(to, bounce)) + 9. * step(dot(to, bounce), 0.);
  // Pale concrete mirrored in a red stream looks pink, so only the calm pool mirrors it as it is.
  let tint = mix(vec3f(.8, .35, .3), vec3f(1), calm);
  color += ((mirror(p, bounce) * tint + LAMP * glint) * (1. - .8 * disk(miss) * seen) + image(miss) * seen) * fresnel;

  // Up the shaft it counts as part of the ceiling. The view grazes it, so a pixel there is a centimetre deep.
  let place = start + ray * min(t, roof - .03);
  let clip = scene.viewProj * vec4f(place, 1);
  return Lit(vec4f(develop(air(color, place, 1.), place, v.clip.xy).rgb, cover), clip.z / clip.w);
}