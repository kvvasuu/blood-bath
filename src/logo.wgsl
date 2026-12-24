// ---- logo ----
// The pmndrs logo, cast in concrete: BOXES with round edges that are broken off in places. Like the bare walls it is
// worked out once for every pixel: where the view meets it, which way it faces there, and how much light gets past it.

const EDGE = .012;                        // radius of an edge that is still whole

// Distance from the logo as if nothing had broken off.
fn boxes(p: vec3f) -> f32 {
  var d = 99.;
  for (var i = 0; i < BOX_COUNT; i++) {
    let q = fromBox(i, p) + EDGE;
    d = min(d, length(max(q, vec3f(0))) + min(max(q.x, max(q.y, q.z)), 0.) - EDGE);
  }
  return d;
}
// How far p is from the faces of a box, along each axis. Negative inside.
fn fromBox(i: i32, p: vec3f) -> vec3f {
  let b = BOXES[i];
  return abs(p - vec3f(b.xy + b.zw, 0) * .5) - vec3f((b.zw - b.xy) * .5, LOGO_DEPTH);
}
// The logo as it is: pieces have come off its edges, and bigger ones off its corners.
fn castAt(p: vec3f) -> f32 {
  let whole = boxes(p);
  if (whole > .03) { return whole; }
  let gone = .046 * smoothstep(.42, .85, noise(p * 6.) * .65 + noise(p * 17. + 3.) * .35) + .02 * smoothstep(.45, .9, noise(p * 27.)) + .005 * noise(p * 60.) - .003;
  var cut = 99.;
  for (var i = 0; i < BOX_COUNT; i++) {
    let q = fromBox(i, p);
    cut = min(cut, max(max(q.x + q.y, max(q.y + q.z, q.x + q.z)) * .7071 + gone, (q.x + q.y + q.z) * .5774 + gone * 2.));
  }
  return max(whole, cut);
}

// How far one gets from p until the logo or the floor is in the way. What has broken off counts as if it were there,
// so the first centimetres are free.
fn travel(p: vec3f, ray: vec3f, far: f32) -> f32 {
  var t = 0.;
  for (var i = 0; i < 24 && t < far; i++) {
    let q = p + ray * t;
    let d = min(boxes(q), q.y);
    if (d < .002 && t > .04) { return t; }
    t += max(d, .012);
  }
  return min(t, far);
}
// How open a place is, and how much of the light from the hatch gets there past the logo.
const AROUND = 64;
fn openAt(p: vec3f, n: vec3f) -> vec2f {
  let start = p + n * .004;
  var open = 0.;
  var sky = 0.;
  var all = 1e-4;
  for (var i = 0; i < AROUND; i++) {
    let u = fract(.5 + f32(i) * vec2f(.7549, .5698));
    open += travel(start, normalize(n + sphere(u) * .99), .9) / .9;
    let to = vec3f(scene.hatch.x, scene.tank.y, scene.hatch.y) + vec3f(u.x * 2. - 1., 0, u.y * 2. - 1.) * vec3f(HATCH.x, 0, HATCH.y) - start;
    let far = length(to);
    let part = max(dot(n, to) / far, 0.);
    all += part;
    if (part > 0.) { sky += part * step(far - .01, travel(start, to / far, far)); }
  }
  return vec2f(open / f32(AROUND), min((sky + 1e-4) / all, 1.));
}

// Where a ray from the eye meets the logo as it was before anything broke off: a flat face of one of its boxes.
fn wholeAt(ray: vec3f, broken: Place) -> Place {
  var first = 99.;
  var n = vec3f(0);
  for (var i = 0; i < BOX_COUNT; i++) {
    let b = BOXES[i];
    let middle = (vec3f(b.xy + b.zw, 0) * .5 - scene.eye) / ray;
    let half = abs(vec3f((b.zw - b.xy) * .5, LOGO_DEPTH) / ray);
    let enters = middle - half;
    let leaves = middle + half;
    let t = max(enters.x, max(enters.y, enters.z));
    if (t < first && t < min(leaves.x, min(leaves.y, leaves.z))) {
      first = t;
      n = -sign(ray) * step(vec3f(t), enters);
    }
  }
  if (first == 99.) { return broken; }
  return Place(scene.eye + ray * first, n, 0);
}

@fragment fn logoBake(@builtin(position) pixel: vec4f) -> Baked {
  // The four places in a pixel that multisampling looks at.
  let samples = array(vec2f(-.125, -.375), vec2f(.375, -.125), vec2f(-.375, .125), vec2f(.125, .375));
  var seen = 0u;
  var p = vec3f(0, 0, -9);
  for (var i = 0; i < 4; i++) {
    let start = glass(pixel.xy + samples[i]);
    let ray = normalize(start - scene.eye);
    var t = (LOGO_DEPTH - start.z) / ray.z;
    for (var k = 0; k < 180; k++) {
      let q = start + ray * t;
      if (q.z < -LOGO_DEPTH || q.y < 0.) { break; }
      let d = castAt(q);
      if (d < .0005) {
        seen |= 1u << u32(i);
        if (q.z > p.z) { p = q; }
        break;
      }
      t += d * .6;
    }
  }
  if (seen == 0u) { discard; }

  var n = vec3f(0);
  for (var i = 0; i < 4; i++) {
    let way = vec3f(vec3(((i + 3) >> 1) & 1, (i >> 1) & 1, i & 1)) * 2. - 1.;
    let q = p + way * .001;
    n += way * (castAt(q) - relief(q));
  }
  n = normalize(n);
  // Water ran down the faces. Where an edge broke off, the concrete is fresh and paler.
  let runs = smoothstep(.5, .8, fbm(vec3f(p.x * 8., p.y * .6, p.z * 8.), 3));
  let broken = smoothstep(.003, .009, -boxes(p));
  let albedo = vec3f(.21) * tone(p * 1.4 + 20.) * (1. - .45 * runs * (1. - broken)) * (1. + .35 * broken);
  return bake(p, albedo, vec4f(n * .5 + .5, kind(vec3f(0))), 0., vec4f(p.z, openAt(p, n), f32(seen)));
}

// Where a pixel sees the concrete, which way it faces there, and whether that is the logo, 0, or a wall, see `kind`.
struct Place { p: vec3f, n: vec3f, code: i32 }
fn placeAt(at: vec2i) -> Place {
  let turn = textureLoad(bakedTurn, at, 0);
  let code = i32(round(turn.a * 8. - 4.));
  let start = glass(vec2f(at) + .5);
  let ray = start - scene.eye;
  if (code == 0) { return Place(start + ray * (textureLoad(bakedPlace, at, 0).x - start.z) / ray.z, normalize(turn.xyz * 2. - 1.), 0); }
  let n = select(vec3f(0), vec3f(sign(f32(code))), vec3(abs(code)) == vec3(1, 2, 3));
  let wall = vec3f(0, scene.tank.y * .5, 0) - n * scene.tank * .5;
  return Place(scene.eye + ray * dot(n, wall - scene.eye) / dot(n, ray), n, code);
}
// What a pixel shows of the bare concrete, and how much blood has been there.
struct Bare { p: vec3f, n: vec3f, surface: Surface, runs: f32, stain: vec2f }
fn bareLogo(at: vec2i) -> Bare {
  let b = baked(at);
  let place = placeAt(at);
  // Its lower parts still get some light from the hatch by way of the walls.
  let surface = Surface(b.tone.rgb, place.n, .03, b.place.y, mix(.35, 1., b.place.z), 0.);
  return Bare(place.p, place.n, surface, b.runs, markAt(at));
}
// The logo or a wall, whatever is there.
fn bareAt(at: vec2i) -> Bare {
  let place = placeAt(at);
  if (place.code == 0) { return bareLogo(at); }
  let b = baked(at);
  return Bare(place.p, place.n, wallSurface(place.p, place.n, b), b.runs, markAt(at));
}

struct Cut {
  @location(0) color: vec4f,
  @builtin(frag_depth) depth: f32,
  @builtin(sample_mask) seen: u32,
}
@fragment fn logoFragment(@builtin(position) pixel: vec4f) -> Cut {
  let place = textureLoad(bakedPlace, vec2i(pixel.xy), 0);
  if (place.w == 0.) { discard; }
  let bare = bareLogo(vec2i(pixel.xy));
  let s = stained(bare.surface, bare.stain, bare.n, bare.runs);
  let clip = scene.viewProj * vec4f(bare.p, 1);
  return Cut(develop(air(shade(bare.p, s, pixel.xy), bare.p, bloody(s)), bare.p, pixel.xy), clip.z / clip.w, u32(place.w));
}

// The boxes themselves say which pixels to work out, one strip of triangles each. The picture needs a pixel more at the
// edges. The shadow map needs a little less, or they would shade the places where an edge broke off.
fn cornerOf(box: u32, i: u32, more: f32) -> vec4f {
  let side = vec3f((vec3u(0x287a, 0x02af, 0x31e3) >> vec3u(i)) & vec3u(1));
  let b = BOXES[box];
  return vec4f(mix(vec3f(b.xy, -LOGO_DEPTH) - more, vec3f(b.zw, LOGO_DEPTH) + more, side), 1);
}
@vertex fn logoVertex(@builtin(vertex_index) i: u32, @builtin(instance_index) box: u32) -> @builtin(position) vec4f {
  return scene.viewProj * cornerOf(box, i, scene.tank.y / scene.pixels);
}
@vertex fn logoShadowVertex(@builtin(vertex_index) i: u32, @builtin(instance_index) box: u32) -> @builtin(position) vec4f {
  return scene.sunProj * cornerOf(box, i, -.01);
}
