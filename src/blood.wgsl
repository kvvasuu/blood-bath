// ---- blood ----
// The particles are spread over a grid four times finer than the simulation's and blurred into a smooth
// density. There is blood wherever it exceeds LEVEL. Whatever the blood has touched stays stained.

const LEVEL = .3;                         // the density at rest is 1
const REST = 8. / 64.;                    // particles per voxel at rest
const STREAK = .05;                       // seconds
const STEPS = 8;
const BLUR = array(.2957, .2247, .0987, .025, .0037);
const SOFT = array(.3633, .2402, .0695, .0088);

@group(1) @binding(2) var<storage, read> positions: array<f32>;
@group(1) @binding(3) var<storage, read> velocities: array<f32>;
@group(1) @binding(4) var<storage, read_write> splats: array<atomic<u32>>;
@group(1) @binding(5) var<storage, read_write> workA: array<f32>;
@group(1) @binding(6) var<storage, read_write> workB: array<f32>;
@group(1) @binding(7) var<storage, read_write> stains: array<f32>;
@group(1) @binding(8) var fieldOut: texture_storage_3d<rgba16float, write>;
@group(1) @binding(9) var<storage, read_write> fine: array<f32>;
@group(1) @binding(10) var<storage, read> around: array<f32>;

// From the simulation's grid to metres, moved on to the moment of this frame.
fn world(p: vec3f, v: vec3f) -> vec3f {
  let half = vec2f(scene.tank.x, scene.tank.z) * .5 - .01;
  let q = (p + v * scene.age - scene.origin) * scene.cell;
  return vec3f(clamp(q.x, -half.x, half.x), max(q.y, .01), clamp(q.z, -half.y, half.y));
}

fn index(at: vec3i, size: vec3i) -> i32 {
  let p = clamp(at, vec3i(0), size - 1);
  return p.x + size.x * (p.y + size.y * p.z);
}

@compute @workgroup_size(64) fn splat(@builtin(global_invocation_id) id: vec3u) {
  if (f32(id.x) >= scene.count) { return; }
  let i = id.x * 3;
  let p = vec3f(positions[i], positions[i + 1], positions[i + 2]);
  let v = vec3f(velocities[i], velocities[i + 1], velocities[i + 2]);
  let size = vec3i(textureDimensions(fieldOut));
  // Blood clings to the letter: close to it, it lies down on the surface and spreads out there.
  let here = world(p, v);
  var near = letterAt(here);
  var film = smoothstep(1.04, .4, near.w / scene.cell.x);
  // Single drops do the same on the walls, instead of rolling down as beads.
  let thin = smoothstep(.6, .2, around[id.x]);
  let side = scene.tank.x * .5 - abs(here.x);
  let back = here.z + scene.tank.z * .5;
  if (min(side, back) < near.w) {
    near = select(vec4f(0, 0, 1, back), vec4f(-sign(here.x), 0, 0, side), side < back);
    film = smoothstep(1.04, .4, near.w / scene.cell.x) * thin * smoothstep(.1, .3, here.y);
  }
  // Blood that has come to rest low down is a pool, so it spreads out level.
  let rest = (1. - film) * smoothstep(1., .7, here.y) * smoothstep(16., 6., length(v));
  let up = normalize(mix(vec3f(0, 1, 0), near.xyz, film) + 1e-5);
  let across = normalize(cross(up, vec3f(.3, .5, .8)) + 1e-5);
  let along = cross(up, across);
  let spread = scene.cell.x * (.5 * film + 1.04 * rest);
  // Fast blood is drawn out into strands: every particle covers the way of the last few milliseconds.
  // Where there is little of it, it counts for more, or it would drop below LEVEL and vanish in mid air.
  let long = length(v * scene.cell) * STREAK / (scene.cell.x / 4.);
  let weight = mix(1., 2.6 * max(1., long / 3.4), smoothstep(.4, .12, around[id.x]));
  for (var s = 0; s < STEPS; s++) {
    let turn = spiral(s, STEPS, f32(id.x)) * spread;
    let back = f32(s) / f32(STEPS - 1);
    let share = weight * (1.4 - .8 * back) / f32(STEPS);      // drops get a tail
    let q = world(p - v * back * STREAK, v) - near.xyz * max(near.w, 0.) * film + across * turn.x + along * turn.y;
    let at = (q / vec3f(scene.tank.x, scene.top, scene.tank.z) + vec3f(.5, 0, .5)) * vec3f(size) - .5;
    let base = vec3i(floor(at));
    let part = fract(at);
    for (var c = 0; c < 8; c++) {
      let corner = vec3i(c & 1, (c >> 1) & 1, c >> 2);
      let w = mix(1. - part, part, vec3f(corner));
      atomicAdd(&splats[index(base + corner, size)], u32(w.x * w.y * w.z * share * 4096. + .5));
    }
  }
}
@compute @workgroup_size(8, 8, 4) fn blurX(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var sum = 0.;
  for (var i = -4; i <= 4; i++) { sum += f32(atomicLoad(&splats[index(at + vec3i(i, 0, 0), size)])) * BLUR[abs(i)]; }
  workA[index(at, size)] = sum / 4096. / REST;
}
@compute @workgroup_size(8, 8, 4) fn blurY(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var sum = 0.;
  for (var i = -4; i <= 4; i++) { sum += workA[index(at + vec3i(0, i, 0), size)] * BLUR[abs(i)]; }
  workB[index(at, size)] = sum;
}
@compute @workgroup_size(8, 8, 4) fn blurZ(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var sum = 0.;
  for (var i = -4; i <= 4; i++) { sum += workB[index(at + vec3i(0, 0, i), size)] * BLUR[abs(i)]; }
  fine[index(at, size)] = sum;
}

// The same once more, twice as wide. Pools and streams take this one, it is as smooth as thick blood.
@compute @workgroup_size(8, 8, 4) fn softX(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var sum = 0.;
  for (var i = -3; i <= 3; i++) { sum += min(fine[index(at + vec3i(i * 2, 0, 0), size)], 1.2) * SOFT[abs(i)]; }
  workA[index(at, size)] = sum;
}
@compute @workgroup_size(8, 8, 4) fn softY(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var sum = 0.;
  for (var i = -3; i <= 3; i++) { sum += workA[index(at + vec3i(0, i * 2, 0), size)] * SOFT[abs(i)]; }
  workB[index(at, size)] = sum;
}

@compute @workgroup_size(8, 8, 4) fn softZ(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fieldOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  let here = index(at, size);
  var soft = 0.;
  for (var i = -3; i <= 3; i++) { soft += workB[index(at + vec3i(0, 0, i * 2), size)] * SOFT[abs(i)]; }
  let sharp = fine[here];

  // A stain runs down slowly, gets thinner on its way and fades within a minute or two.
  let above = stains[index(at + vec3i(0, 1, 0), size)] * .97;
  let old = stains[here];
  let run = old + max(above - old, 0.) * min(scene.dt * 14., 1.);
  let stain = max(run * (1. - scene.dt * .015), smoothstep(LEVEL * .3, LEVEL * 3., sharp));
  stains[here] = stain;

  // Smooth where there is much blood, sharp in thin strands and on the letter.
  let p = ((vec3f(at) + .5) / vec3f(size) - vec3f(.5, 0, .5)) * vec3f(scene.tank.x, scene.top, scene.tank.z);
  let skin = smoothstep(.8, .24, toLetter(p) / scene.cell.x);
  let sum = max(soft * (1. - skin), sharp * mix(.8, 1., skin));
  // The logarithm of a blurred drop is a round parabola. Interpolated, it stays round, the density itself does not.
  let level = LEVEL * max(1. + .25 * log(max(sum, 1e-6) / LEVEL), 0.);
  textureStore(fieldOut, at, vec4f(level, stain, 0, 1));
}

// The same particles seen from the light.
struct Drop {
  @builtin(position) clip: vec4f,
  @location(0) at: vec2f,
}
@vertex fn dropVertex(@builtin(vertex_index) i: u32, @location(0) p: vec3f, @location(1) v: vec3f) -> Drop {
  let q = world(p, v);
  // The film on the letter has no thickness that could throw a shadow.
  let at = (vec2f(f32(i & 1), f32(i >> 1)) * 2. - 1.) * step(.07, toLetter(q));
  let clip = scene.sunProj * vec4f(q, 1);
  return Drop(vec4f(clip.xy + at * scene.radius / 1.7, clip.z + .008, 1), at);
}
@fragment fn dropFragment(v: Drop) {
  if (dot(v.at, v.at) > 1.) { discard; }
}

// ---- surface ----

// On a logarithmic scale: LEVEL is still the surface, blood at rest has 1.3 times as much.
fn density(p: vec3f) -> f32 { return fieldAt(p).x; }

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
  // Other blood dims it softly, the letter shows as a dark shape with its lit and its bloody parts.
  var s = .08;
  var clear = 1.;
  for (var i = 0; i < 16 && s < t; i++) {
    let q = p + r * s;
    let away = toLetter(q);
    clear = min(clear, 1. - smoothstep(LEVEL * 1.05, LEVEL * 1.32, density(q)));
    if (away < .012 && s > .1) {
      let skin = mix(vec3f(.33), vec3f(.05, .001, .001), smoothstep(.2, .6, fieldAt(q).y));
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

struct Screen {
  @builtin(position) clip: vec4f,
  @location(0) at: vec2f,
}
@vertex fn screenVertex(@builtin(vertex_index) i: u32) -> Screen {
  let at = vec2f(f32(i & 1), f32(i >> 1)) * 4. - 1.;
  return Screen(vec4f(at, 0, 1), at);
}

struct Lit {
  @location(0) color: vec4f,
  @builtin(frag_depth) depth: f32,
}
@fragment fn bloodFragment(v: Screen) -> Lit {
  // Follow the view from the glass until it leaves the cell. It may go on up the shaft.
  let half = scene.tank * .5;
  let start = vec3f(v.at * half.xy + vec2f(0, half.y), half.z);
  let ray = normalize(start - scene.eye);
  let wall = (sign(ray) * half - (start - vec3f(0, half.y, 0))) / ray;
  var far = min(wall.x, min(wall.y, wall.z));
  let roof = select(99., wall.y, ray.y > 0.);
  let gate = start + ray * roof;
  let h = gate.xz - scene.hatch;
  if (far == roof && all(abs(h) < HATCH)) {
    let side = (sign(ray.xz) * HATCH - h) / ray.xz;
    far = roof + min(side.x, side.y);
  }

  let voxel = scene.cell.x / 4.;
  var t = 0.;
  var near = 0.;
  var here = density(start);
  var cover = 1.;
  let contact = here;
  if (here < LEVEL) {
    var closest = vec2f(0, here);
    for (var i = 0; i < 200; i++) {
      near = t;
      t = min(t + voxel * select(.75, 2., here < .002), far);
      let at = start + ray * t;
      here = density(at);
      if (here > closest.y) { closest = vec2f(t, here); }
      if (here >= LEVEL || t >= far || (abs(at.z) < LETTER_DEPTH && toLetter(at) < -voxel)) { break; }
    }
    if (closest.y < LEVEL * .8) { discard; }
    if (here < LEVEL) {
      // It just missed. Within a pixel of the surface it still counts for a part, that keeps edges smooth.
      var reach = voxel * .4;
      for (var i = 0; i < 4; i++) {
        let a = density(start + ray * (closest.x - reach));
        let b = density(start + ray * (closest.x + reach));
        if (a > closest.y) { closest = vec2f(closest.x - reach, a); }
        if (b > closest.y) { closest = vec2f(closest.x + reach, b); }
        reach *= .5;
      }
      near = closest.x;
      t = closest.x;
      let pixel = scene.tank.y / scene.pixels * (scene.eye.z - (start + ray * t).z) / (scene.eye.z - half.z);
      let steep = length(slope(start + ray * t, voxel * .5)) / voxel;
      cover = 1. - max(LEVEL - closest.y, 0.) / (steep * pixel + 1e-5);
      if (cover <= .02) { discard; }
    }
    for (var i = 0; i < 6; i++) {
      let middle = (near + t) * .5;
      if (density(start + ray * middle) < LEVEL) { near = middle; } else { t = middle; }
    }
  }
  if (t > roof) { cover *= 1. - barred(gate, ray, t - roof); }
  if (cover <= .02) { discard; }
  let p = start + ray * t;

  // Pressed against the glass it is flat, with a rounded edge, and nothing shines there.
  let flat = smoothstep(LEVEL, LEVEL * 1.27, contact);
  var n = normalize(slope(p, voxel) + slope(p, voxel * 2.) * .5 + ray * -1e-4);
  // Falling blood has fine streaks that move down with it.
  let falling = (1. - abs(n.y)) * .14;
  let streak = vec3f(p.x * 26., (p.y + scene.time * 4.5) * 1.6, p.z * 26.);
  n = normalize(n + (vec3f(noise(streak), .5, noise(streak + 40.)) - .5) * falling);
  n = normalize(mix(n, vec3f(0, 0, 1), flat));
  let view = -ray;

  // Thin blood is bright red, deep blood nearly black, and strong light shines through the edges.
  let deep = depthAlong(p, normalize(ray - n));
  let albedo = mix(vec3f(.04, .0005, .0003), vec3f(.06, .0008, .0004), exp(-deep * 15.));
  var color = shade(p, Surface(albedo, n, 0., 1., .045), v.clip.xy);
  let q = sunSpace(p + scene.sun * .22);
  let lit = beam(p) * textureSampleCompareLevel(shadowMap, shadowSampler, q.xy, q.z);
  color += LAMP * SHAFT * scene.lamp * lit * vec3f(.014, .0001, .0001) * exp(-depthAlong(p, scene.sun) * 16.);

  // Behind the glass we look into it: light from above gets a little way down.
  color += vec3f(.032, .0005, .0004) * scene.lamp * flat * (.3 + exp(-depthAlong(p + vec3f(0, 0, -.05), vec3f(0, 1, 0)) * 14.));

  color += glow(p, ray, v.clip.xy);

  let bounce = reflect(ray, n);
  let calm = smoothstep(.7, .97, n.y);
  // On the outline of a drop the mirror would be a bright line, thinner than a pixel.
  let fresnel = (.03 + mix(.18, .9, calm) * pow(1. - clamp(dot(n, view), mix(.4, .2, calm), 1.), 5.)) * smoothstep(.0, .12, half.z - p.z);
  let glint = pow(max(dot(bounce, scene.sun), 0.), 350.) * lit * scene.lamp * 14.;
  let to = scene.ball.xyz - p;
  let miss = length(cross(to, bounce)) + 9. * step(dot(to, bounce), 0.);
  // Pale concrete mirrored in a red stream looks pink, so only the calm pool mirrors it as it is.
  let tint = mix(vec3f(.8, .35, .3), vec3f(1), calm);
  color += ((mirror(p, bounce) * tint + LAMP * glint) * (1. - .8 * disk(miss)) + image(miss)) * fresnel;

  // Up the shaft it counts as part of the ceiling. The view grazes it, so a pixel there is a centimetre deep.
  let seen = start + ray * min(t, roof - .03);
  let clip = scene.viewProj * vec4f(seen, 1);
  return Lit(vec4f(develop(air(color, seen, v.clip.xy), seen, v.clip.xy).rgb, cover), clip.z / clip.w);
}
