// ---- spray ----
// The drops that are too small for the field, as sim/bath.blood has them. In the air each is a short streak, and where one
// has landed there is a spot.

const SHUTTER = .006;                     // seconds, for how long a picture is exposed
const SPLAT = 1.7;                        // a spot is this much wider than its drop
const DRAWN = .94;                        // at most, 1 - 1 / 16 makes it four times as long as it is wide

// The size of a pixel at p, in metres.
fn pixelAt(p: vec3f) -> f32 {
  return scene.tank.y / scene.pixels * (scene.eye.z - p.z) / (scene.eye.z - scene.tank.z * .5);
}
fn corner(i: u32) -> vec2f { return vec2f(f32(i & 1), f32(i >> 1)) * 2. - 1.; }

struct Streak {
  @builtin(position) clip: vec4f,
  @location(0) p: vec3f,
  @location(1) at: vec2f,                 // from its middle, in radii
  @location(2) @interpolate(flat) along: vec3f,
  @location(3) @interpolate(flat) size: vec2f,      // how far it is drawn out, in radii, and how much of it is seen
}
@vertex fn streakVertex(@builtin(vertex_index) i: u32, @location(0) drop: vec4f, @location(1) speed: vec4f) -> Streak {
  let v = speed.xyz * scene.cell;
  let middle = world(drop.xyz, speed.xyz) - v * SHUTTER * .5;
  let view = normalize(scene.eye - middle);
  let way = v - view * dot(v, view);
  let along = normalize(way + vec3f(0, 1e-3, 0));
  // Thinner than a pixel it would break up into dots, so it gets fainter instead.
  let radius = max(drop.w, pixelAt(middle) * .7);
  let long = length(way) * SHUTTER * .5 / radius;
  let at = corner(i) * vec2f(1, 1. + long);
  let p = middle + (cross(view, along) * at.x + along * at.y) * radius;
  return Streak(scene.viewProj * vec4f(p, 1), p, at, along, vec2f(long, drop.w / radius));
}
@fragment fn streakFragment(v: Streak) -> @location(0) vec4f {
  // Its head is round and its tail thin.
  let tail = clamp((v.size.x - v.at.y) / (2. * v.size.x + 1e-3), 0., 1.);
  let q = vec2f(v.at.x, sign(v.at.y) * max(abs(v.at.y) - v.size.x, 0.)) / (1. - .7 * tail);
  let d = length(q);
  if (d >= 1.) { discard; }
  let view = normalize(scene.eye - v.p);
  let n = cross(view, v.along) * q.x + v.along * q.y + view * sqrt(1. - d * d);
  let color = shade(v.p, Surface(vec3f(.09, .0012, .0008), n, .06, 1., 1., .03), v.clip.xy);
  return vec4f(develop(air(color, v.p, 1.), v.p, v.clip.xy).rgb, smoothstep(1., .5, d) * v.size.y * (1. - .5 * tail));
}

struct Spot {
  @builtin(position) clip: vec4f,
  @location(0) @interpolate(flat) place: vec4f,     // its middle and its radius
  @location(1) @interpolate(flat) way: vec4f,       // the way its drop came, and its age
}
@vertex fn spotVertex(@builtin(vertex_index) i: u32, @location(0) drop: vec4f, @location(1) speed: vec4f) -> Spot {
  let place = (drop.xyz - scene.origin) * scene.cell;
  let way = normalize(speed.xyz * scene.cell);
  let radius = max(drop.w * SPLAT, pixelAt(place) * .7);
  let age = 1. - (1. - (scene.time - speed.w) / LIFE) * smoothstep(0., 4., speed.w - scene.wiped);
  let film = stainAt(place - way * .03, vec3f(0), vec4f(.5));
  if (age >= 1. || (film.x > .9 && film.y < age)) { return Spot(vec4f(0, 0, -1, 1), vec4f(0), vec4f(0)); }      // gone or washed away
  let view = normalize(scene.eye - place);
  let right = normalize(cross(vec3f(0, 1, 0), view));
  let up = cross(view, right);
  let long = vec2f(dot(right, way), dot(up, way));
  let at = corner(i) * sqrt(1. + 15. * long * long) * radius * 1.4;
  let clip = scene.viewProj * vec4f(place + right * at.x + up * at.y, 1);
  return Spot(clip, vec4f(place, radius), vec4f(way, age));
}
@fragment fn spotFragment(v: Spot) -> @location(0) vec4f {
  let bare = bareAt(v.clip.xy);
  // Its shape is where the way of the drop cuts the concrete, with a ragged rim.
  let q = bare.p - v.place.xyz;
  let along = dot(q, v.way.xyz);
  let radius = v.place.w;
  let d = sqrt(dot(q, q) - DRAWN * along * along) / radius + (noise(bare.p * .5 / radius + 7.) - .5) * .7;
  let edge = pixelAt(bare.p) / radius * .5;
  // Blood that came after it has washed it away.
  let washed = filmed(bare.stain, bare.way) * smoothstep(.03, 0., bare.stain.y - v.way.w);
  let cover = smoothstep(1. + edge, 1. - edge, d) * (1. - washed);
  if (cover < .01) { discard; }
  let under = stained(bare.surface, bare.stain, bare.n, bare.way);
  var s = stained(bare.surface, vec2f(1, v.way.w), bare.n, bare.way);
  s.albedo *= mix(1., 1.8, bloody(s) * (1. - bloody(under)));     // so thin it is lighter, but not on blood
  return vec4f(develop(air(shade(bare.p, s, v.clip.xy), bare.p, 1.), bare.p, v.clip.xy).rgb, cover);
}
