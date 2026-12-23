// ---- hatch ----
// A shaft in the ceiling with a grate in it, lit from above. Nothing in there moves, and neither does the camera. So
// its light is worked out properly, with a few more samples in every frame, until there is no noise left to see. From
// then on it is only a picture.
// q is in metres from the middle of the opening, and y counts up from the ceiling.

const SHAFT_TOP = .95;                    // where the shaft ends, only tall windows see that far
const DAY = 10.;                          // light of the opening up there

struct Traced {
  @location(0) glow: vec4f,       // light, and how much of the pixel is not the plain ceiling
  @location(1) body: vec4f,       // albedo, and how much of the pixel is a bar
  @location(2) turn: vec4f,       // normal, and the distance from the ceiling
}

// From where a view passes the ceiling to the wall of the shaft.
fn shaftAt(p: vec3f) -> f32 {
  let ray = normalize(p - scene.eye);
  let h = p.xz - scene.hatch;
  let side = (sign(ray.xz) * HATCH - h) / ray.xz;
  return select(0., max(min(side.x, side.y), 0.), all(abs(h) < HATCH));
}

// The nearer of two shapes, with a round seam between them.
fn weld(a: f32, b: f32, width: f32) -> f32 {
  let h = max(width - abs(a - b), 0.) / width;
  return min(a, b) - h * h * width * .25;
}
fn grate(q: vec3f) -> f32 {
  let axis = (clamp(floor(q.x / BAR_GAP), -4., 3.) + .5) * BAR_GAP;
  let long = length(vec2f(q.x - axis, q.y - BAR_RISE)) - BAR;
  let cross = length(vec2f(q.y - BAR_RISE - BAR * 1.5, q.z)) - BAR * .8;
  return weld(long, cross, .012);
}
// The concrete around the opening. Its edge is round, and broken off in places.
fn shell(q: vec3f) -> f32 {
  let side = abs(q.xz) - HATCH + .015;
  let room = .015 - length(max(side, vec2f(0))) - min(max(side.x, side.y), 0.);
  var edge = .02;
  if (room < .08 && q.y < .08) { edge = .016 + .02 * noise(q * 6.) + .05 * smoothstep(.5, .68, noise(q * 11.) * .7 + noise(q * 37.) * .3); }
  let e = vec2f(room, -q.y) + edge;
  return length(max(e, vec2f(0))) + min(max(e.x, e.y), 0.) - edge;
}
fn hatchAt(q: vec3f) -> f32 { return weld(grate(q), shell(q), .014); }

// The beam at q, past the upper end of the shaft and the bars. Shadows blur with the distance.
fn beamAt(q: vec3f) -> f32 {
  let slope = scene.sun.xz / scene.sun.y;
  let below = vec2f(SHAFT_TOP, BAR_RISE) - q.y;
  let edge = smoothstep(vec2f(.05 * below.x), vec2f(-.05 * below.x), abs(q.xz + slope * below.x) - HATCH);
  return edge.x * edge.y * select(1., bars(q.xz + slope * below.y, .004 + .06 * below.y), below.y > BAR);
}
// What a view from q meets: the light above, or a wall that is lit from there.
fn lookFrom(q: vec3f, ray: vec3f) -> vec3f {
  let side = (sign(ray.xz) * HATCH - q.xz) / ray.xz;
  let t = min(side.x, side.y);
  if (t < 0.) { return vec3f(0); }
  let p = q + ray * t;
  let rise = (BAR_RISE - q.y) / ray.y;
  let clear = select(1., bars(q.xz + ray.xz * rise, .01), rise > BAR && rise < t);
  if (p.y > SHAFT_TOP) { return LAMP * DAY * clear; }
  let deep = SHAFT_TOP - p.y;
  let n = select(vec2f(-sign(ray.x), 0), vec2f(0, -sign(ray.z)), side.y < side.x);
  let sky = .5 - .5 * deep / length(vec2f(deep, dot(abs(n), HATCH) * 2.));
  return LAMP * .3 * (SHAFT * beamAt(p) * max(dot(n, scene.sun.xz), 0.) + DAY * sky) * clear * step(0., p.y);
}

struct Sample {
  @builtin(position) clip: vec4f,
  @location(0) @interpolate(flat) id: u32,
}
@vertex fn hatchVertex(@builtin(vertex_index) i: u32, @builtin(instance_index) id: u32) -> Sample {
  return Sample(vec4f(vec2f(f32(i & 1), f32(i >> 1)) * 4. - 1., 0, 1), id);
}
@fragment fn hatchFragment(v: Sample) -> Traced {
  // Numbers that fill the gaps between the ones before them.
  let at = vec3i(v.clip.xyz);
  let first = vec4f(hash(at), hash(at + vec3i(0, 0, 1)), hash(at + vec3i(0, 0, 2)), hash(at + vec3i(0, 0, 3)));
  let pixel = v.clip.xy + fract(first.xy + f32(v.id) * vec2f(.7549, .5698)) * 1.2 - .6;

  // The view passes the ceiling and goes on until it meets something.
  let on = vec3f(vec2f(pixel.x, -pixel.y) * scene.tank.y / scene.pixels + vec2f(-scene.tank.x * .5, scene.tank.y), scene.tank.z * .5);
  let ray = normalize(on - scene.eye);
  let p = scene.eye + ray * (scene.tank.y - scene.eye.y) / ray.y;
  if (beside(p) > .2) { discard; }
  // Something as bright as the shaft glows a little over what is dark in front of it and beside it.
  let glare = LAMP * .05 * exp(-25. * beside(p));
  let start = vec3f(p.x - scene.hatch.x, 0, p.z - scene.hatch.y);
  var t = 0.;
  for (var i = 0; i < 64; i++) {
    let d = hatchAt(start + ray * t);
    if (d < .0004) { break; }
    t += d * .85;
  }
  if (t < .0005) { return Traced(vec4f(glare, 0), vec4f(0), vec4f(0)); }
  let q = start + ray * t;
  if (q.y > SHAFT_TOP) { return Traced(vec4f(LAMP * DAY, 1), vec4f(.3), vec4f(0, -1, 0, t)); }

  var n = vec3f(0);
  for (var i = 0; i < 4; i++) {
    let way = vec3f(vec3(((i + 3) >> 1) & 1, (i >> 1) & 1, i & 1)) * 2. - 1.;
    n += way * hatchAt(q + way * .0006);
  }
  n = normalize(n);
  var albedo: vec3f;
  var mirror = 0.;
  let iron = grate(q) < shell(q);
  if (iron) {
    // Almost black, with rust where water stays: at the walls and at the welds.
    let wet = exp(-30. * max(min(shell(q), abs(q.z) - BAR), 0.));
    let rust = fbm(q * vec3f(70., 70., 30.), 4) + wet * .14;
    albedo = mix(vec3f(.011, .009, .008), vec3f(.036, .0175, .0105), smoothstep(.36, .7, rust));
    n = normalize(n + (vec3f(noise(q * 90.), noise(q * 90. + 7.), noise(q * 90. + 19.)) - .5) * .22);
    mirror = (.003 + .11 * pow(1. - max(dot(n, -ray), 0.), 5.)) * smoothstep(.65, .4, rust);
  } else {
    let tone = textureLoad(bakedTone, vec2i(pixel), 0).rgb;
    let slope = textureLoad(bakedSlope, vec2i(pixel), 0).xyz * 2. - 1.;
    albedo = tone * tone;
    n = bend(n, slope * abs(slope) * 2.);
  }

  // The beam itself, and what comes from everywhere else.
  var light = LAMP * SHAFT * max(dot(n, scene.sun), 0.) * beamAt(q);
  var shine = vec3f(0);
  for (var i = 0; i < 4; i++) {
    let u = fract(first.zw + f32(v.id * 4 + u32(i)) * vec2f(.7549, .5698));
    let y = u.x * 2. - 1.;
    let any = vec3f(sqrt(1. - y * y) * vec2f(cos(u.y * 6.2832), sin(u.y * 6.2832)), y);
    light += lookFrom(q, normalize(n + any * .99)) * .25;
    shine += lookFrom(q, normalize(reflect(ray, n) + any * .25)) * .25;
  }
  return Traced(vec4f(albedo * light + mirror * shine + glare * (1. - .8 * f32(iron)), 1), vec4f(albedo, f32(iron)), vec4f(n, t));
}
