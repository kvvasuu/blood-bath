// ---- ball ----
// A steel ball at the pointer. Blood bounces off it and sticks to it. A click makes it glow, and blood lets only its red
// light pass.

const EMBER = vec3f(1., .6, .27);
const BALL_POWER = 1.;
const THICK = vec3f(3.5, 32., 48.);       // how fast blood swallows red, green and blue, per metre

// How much of the ball is under, from 0 to 1. It pushes the blood away, so look all around it.
fn sunk() -> f32 {
  let r = scene.size * 1.1;
  let c = scene.ball.xyz;
  let at = vec4f(density(c + vec3f(r)), density(c + vec3f(-r, -r, r)), density(c + vec3f(-r, r, -r)), density(c + vec3f(r, -r, -r)));
  return dot(smoothstep(vec4f(LEVEL * .9), vec4f(LEVEL * 1.15), at), vec4f(.25));
}

// ---- its light ----
// Once a frame a map is made of how much of its light the blood lets through: for all directions around the ball,
// and for a row of distances that lie closer together near it. Then every pixel needs only one look at the map.

const WAYS = 128.;                        // directions along each side of the map
const SHELLS = 64.;                       // distances
const NEAR = .35;                         // up to this distance from the ball they are close together, in metres
@group(3) @binding(14) var lightIn: texture_3d<f32>;                      // a: how much blood sticks to the ball there
@group(1) @binding(0) var lightOut: texture_storage_3d<rgba16float, write>;
@group(1) @binding(1) var<storage, read_write> smears: array<f32>;

const RUN = .16;                          // how fast blood runs down the ball, in radians a second
const DRIP = .07;                         // how fast it comes off, a second

// The directions around a point as a square from -1 to 1: an octahedron, unfolded.
fn turned(v: vec2f) -> vec2f { return select(vec2f(-1), vec2f(1), v >= vec2f(0)); }
fn unfold(way: vec3f) -> vec2f {
  let at = way.xz / (abs(way.x) + abs(way.y) + abs(way.z));
  return select(at, (1. - abs(at.yx)) * turned(at), way.y < 0.);
}
fn fold(at: vec2f) -> vec3f {
  let y = 1. - abs(at.x) - abs(at.y);
  return normalize(vec3f(at - turned(at) * max(-y, 0.), y).xzy);
}
fn smearAt(way: vec3f) -> f32 {
  let at = (unfold(way) * .5 + .5) * WAYS + .5;
  let i = u32(at.y) * u32(WAYS + 2.) + u32(at.x);
  let f = fract(at);
  let below = i + u32(WAYS + 2.);
  return mix(mix(smears[i], smears[i + 1], f.x), mix(smears[below], smears[below + 1], f.x), f.y);
}
fn shells() -> f32 { return log(1. + length(vec3f(scene.tank.x, scene.top, scene.tank.z)) / NEAR); }

@compute @workgroup_size(8, 8) fn lightMap(@builtin(global_invocation_id) id: vec3u) {
  let size = textureDimensions(lightOut);
  if (any(id.xy >= size.xy)) { return; }
  // There is one row more on every side, for smooth reading. Beyond an edge the other half of the same edge follows.
  var at = (vec2f(id.xy) - .5) / WAYS * 2. - 1.;
  if (abs(at.x) > 1.) { at = vec2f(turned(at).x * 2. - at.x, -at.y); }
  if (abs(at.y) > 1.) { at = vec2f(-at.x, turned(at).y * 2. - at.y); }
  let ray = fold(at);
  // The blood that sticks to it. It runs down in streaks, some faster than others, so the top is clean first.
  let run = RUN * (.3 + 1.4 * noise(ray * vec3f(9., 1.5, 9.) + 40.));
  let touches = smoothstep(LEVEL * .9, LEVEL * 1.15, density(scene.ball.xyz + ray * (scene.size + scene.cell.x * .5)));
  let smear = max(smearAt(ray + scene.up * scene.dt * run) * (1. - scene.dt * (DRIP + 2. * run * max(dot(ray, scene.up), 0.))), touches);
  smears[id.y * size.x + id.x] = smear;
  // It keeps light in, except where there is blood all around anyway: that is counted below.
  let film = exp(-vec3f(3., 5., 6.) * smear * (1. - touches));
  let half = scene.tank.xz * .5;
  let grow = shells() / (SHELLS - 1.);
  var blood = 0.;
  var s = 0.;
  for (var z = 0u; z < size.z; z++) {
    textureStore(lightOut, vec3u(id.xy, z), vec4f(film * exp(-THICK * blood), smear));
    if (scene.ball.w < .01) { return; }
    for (var i = 0; i < 2; i++) {
      let next = NEAR * (exp((f32(z) + f32(i + 1) * .5) * grow) - 1.);
      let q = scene.ball.xyz + ray * (scene.size + (s + next) * .5);
      if (q.y > 0. && all(abs(q.xz) < half)) { blood += smoothstep(LEVEL * .9, LEVEL * 1.2, density(q)) * (next - s); }
      s = next;
    }
  }
}
fn inMap(way: vec3f, shell: f32) -> vec4f {
  return textureSampleLevel(lightIn, fieldSampler, vec3f((unfold(way) * .5 + .5) * WAYS + 1., shell + .5) / vec3f(WAYS + 2., WAYS + 2., SHELLS), 0);
}
fn throughBlood(p: vec3f) -> vec3f {
  let way = p - scene.ball.xyz;
  return inMap(way, log(1. + max(length(way) - scene.size, 0.) / NEAR) / shells() * (SHELLS - 1.)).rgb;
}

// The shadow of the logo. Only the part of the way that is as deep as the logo counts: seen from the front that is a
// line past a few rectangles.
fn pastLogo(p: vec3f, sharpest: f32) -> f32 {
  let way = p - scene.ball.xyz;
  let faces = (vec2f(LOGO_DEPTH, -LOGO_DEPTH) - scene.ball.z) / select(way.z, 1e-5, abs(way.z) < 1e-5);
  let ends = vec2f(max(min(faces.x, faces.y), 0.), min(max(faces.x, faces.y), 1.));
  if (ends.x >= ends.y) { return 1.; }
  let enter = scene.ball.xy + way.xy * ends.x;
  let leave = scene.ball.xy + way.xy * ends.y;
  // The ball is no point: the further the shadow falls, the softer it gets.
  let wide = scene.size * .8;
  let soft = sharpest + wide * (1. - ends);
  let long = max(dot(way.xy, way.xy), 1e-6);
  let across = vec2f(-way.y, way.x) / sqrt(long);
  var clear = 9.;
  for (var i = 0; i < BOX_COUNT; i++) {
    let box = BOXES[i];
    // How far the line stays to the left or below, to the right or above, or how far it passes the nearest corner.
    let low = min((box.xy - enter) / soft.x, (box.xy - leave) / soft.y);
    let high = min((enter - box.zw) / soft.x, (leave - box.zw) / soft.y);
    let half = (box.zw - box.xy) * .5;
    let middle = box.xy + half - scene.ball.xy;
    let off = dot(across, middle);
    let corner = middle - sign(off) * sign(across) * half;
    let share = clamp(dot(corner, way.xy) / long, ends.x, ends.y);
    let past = (abs(off) - dot(abs(across), half)) / (sharpest + wide * (1. - share));
    clear = min(clear, max(past, max(max(low.x, low.y), max(high.x, high.y))));
  }
  return smoothstep(-1., 1., clear);
}

// The light that reaches a surface at p, past the logo and through the blood in between.
fn ballAt(surface: vec3f, n: vec3f) -> vec3f {
  if (scene.ball.w < .01) { return vec3f(0); }
  let p = surface + n * .03;
  let way = p - scene.ball.xyz;
  let far = length(way);
  var clear = pastLogo(p, .004);
  let rise = p.y - scene.tank.y;
  if (rise > .01) {
    // Up into the shaft it shines through the opening and past the bars.
    let lean = way.xz / way.y;
    let edge = smoothstep(vec2f(.03), vec2f(-.03), abs(p.xz - lean * rise - scene.hatch) - HATCH);
    clear *= edge.x * edge.y * select(1., bars(p.xz - lean * (rise - BAR_RISE) - scene.hatch, .015), rise > BAR_RISE + BAR);
  }
  // The map is coarse. Without a distance that fits it, a surface would throw shadows on itself.
  return EMBER * BALL_POWER * scene.ball.w * clear * throughBlood(p + n * far * 4. / WAYS) / (far * far + .06);
}

// White hot in the middle, orange at the rim. miss is how far from its middle the view passes.
fn ember(miss: f32) -> vec3f {
  let facing = max(1. - miss * miss / (scene.size * scene.size), 0.);
  return mix(vec3f(1.2, .5, .13), vec3f(2., 1.6, 1.), facing * facing);
}

// How thick the blood on it is in the direction n, 0 to 1, in streaks down its sides. It lets dark red light through, at
// its thin edges bright red.
fn smeared(n: vec3f) -> f32 {
  return smoothstep(.05, 1., inMap(n, 0.).a * 1.3 - .25 - (noise(n * vec3f(12., 4., 12.)) - .5) * .6 * length(n.xz));
}
fn reddened(film: f32) -> vec3f { return exp(-vec3f(2.6, 9., 12.) * film); }

// The ball seen through blood, and the blood around it that glows. There is no blood inside the ball, so half of the
// samples lie in front of it and half behind it. They crowd where the view passes it closest.
fn glow(p: vec3f, ray: vec3f) -> vec3f {
  if (scene.ball.w < .01) { return vec3f(0); }
  let middle = dot(scene.ball.xyz - p, ray);
  let miss = max(length(p + ray * middle - scene.ball.xyz), .04);
  let hit = smoothstep(scene.size, scene.size * .94, miss) * step(0., middle);
  let first = atan(-middle / miss);
  let last = max(atan(.5 / miss), first);
  let hole = atan(sqrt(max(scene.size * scene.size * 1.2 - miss * miss, 0.)) / miss);
  let enter = clamp(-hole, first, last);
  let leave = clamp(hole, first, last);
  // Is there blood on this side of the ball? It keeps a gap free around it, so look a little further out.
  let outside = density(p + ray * (middle - sqrt(max(scene.size * scene.size * 2.6 - miss * miss, 0.))));
  let under = smoothstep(LEVEL * .9, LEVEL * 1.15, outside);
  var hot = vec3f(0);
  if (hit > 0.) {
    let front = p + ray * (middle - sqrt(max(scene.size * scene.size - miss * miss, 0.)));
    hot = hit * ember(miss) * reddened(smeared(normalize(front - scene.ball.xyz)) * (1. - sunk()));
  }
  var sum = vec3f(0);
  var through = vec3f(0);
  var blood = 0.;
  var edge = -middle;
  for (var i = 0; i < 12; i++) {
    if (i == 6) {
      sum += under * exp(-THICK * blood) * (leave - enter);
      // Blood blurs what lies in it, so the ball has no sharp rim there.
      through = hot * smoothstep(scene.size, scene.size * .2, miss) * exp(-vec3f(1.8, 9., 18.) * blood);
      edge = miss * tan(leave);
    }
    let turn = select(enter - first, last - leave, i >= 6) / 6.;
    let start = select(first, leave, i >= 6) + turn * f32(i % 6);
    let along = miss * tan(start + turn * .5);
    let q = p + ray * (middle + along);
    let full = smoothstep(LEVEL * .9, LEVEL * 1.15, density(q)) * step(0., toLogo(q));
    let away = sqrt(miss * miss + along * along);
    // The gap around the ball glows like the blood does, or the ball would have a dark outline.
    let lit = max(full, under * smoothstep(scene.size * 1.8, scene.size * 1.4, away));
    sum += lit * exp(-THICK * (blood + full * (along - edge) + max(away - scene.size * 1.3, 0.))) * turn;
    let next = miss * tan(start + turn);
    blood += full * (next - edge);
    edge = next;
  }
  let around = sum / miss * vec3f(.06, .04, .035) * EMBER * BALL_POWER;
  return (around / (1. + 1.5 * around.r) + through * .8) * scene.ball.w;
}

fn disk(miss: f32) -> f32 { return smoothstep(scene.size * 1.1, scene.size * .85, miss + .001); }

// The light of the ball in a mirror, when the reflected view passes its middle at the distance miss.
fn image(miss: f32) -> vec3f {
  return (ember(miss) * disk(miss) * 2. + EMBER * exp(-miss * miss * 30.) * .5) * scene.ball.w * (1. - sunk());
}

// ---- the ball itself, on a square that faces the viewer ----

struct Ball {
  @builtin(position) clip: vec4f,
  @location(0) p: vec3f,
  @location(1) @interpolate(flat) seen: f32,      // how much of the ball neither blood nor the logo hides, 0 to 1
}
@vertex fn ballVertex(@builtin(vertex_index) i: u32) -> Ball {
  let to = normalize(scene.eye - scene.ball.xyz);
  let side = normalize(cross(vec3f(0, 1, 0), to));
  let at = (vec2f(f32(i & 1), f32(i >> 1)) * 2. - 1.) * scene.size * 3.;
  let p = scene.ball.xyz + side * at.x + cross(to, side) * at.y;
  // Five views of it, from the glass on.
  var seen = 0.;
  let glass = (scene.tank.z * .5 - scene.ball.z) / to.z;
  for (var k = 0; k < 5; k++) {
    let turn = spiral(k, 5, 0.) * scene.size * .8;
    let start = scene.ball.xyz + side * turn.x + cross(to, side) * turn.y;
    var clear = 1.;
    for (var s = 0; s < 12; s++) {
      clear = min(clear, 1. - smoothstep(LEVEL * .9, LEVEL * 1.1, density(start + to * mix(scene.size * 1.3, glass, f32(s) / 11.))));
    }
    seen += clear / 5.;
  }
  return Ball(scene.viewProj * vec4f(p, 1), p, seen * smoothstep(.75, 1., pastLogo(scene.eye, .004)));
}
// The same seen from the light.
struct Shade {
  @builtin(position) clip: vec4f,
  @location(0) at: vec2f,
}
@vertex fn ballShadowVertex(@builtin(vertex_index) i: u32) -> Shade {
  let at = vec2f(f32(i & 1), f32(i >> 1)) * 2. - 1.;
  let clip = scene.sunProj * vec4f(scene.ball.xyz, 1);
  return Shade(vec4f(clip.xy + at * scene.size / 1.7, clip.zw), at);
}
@fragment fn ballShadowFragment(v: Shade) {
  if (dot(v.at, v.at) > 1.) { discard; }
}
@fragment fn ballFragment(v: Ball) -> Lit {
  let ray = normalize(v.p - scene.eye);
  let middle = dot(scene.ball.xyz - scene.eye, ray);
  let miss = length(scene.eye + ray * middle - scene.ball.xyz);
  let pixel = scene.tank.y / scene.pixels * middle / (scene.eye.z - scene.tank.z * .5);
  let cover = smoothstep(pixel, -pixel, miss - scene.size);
  // The halo comes from the lens, so it lies on top of the cell, but blood in front of the ball hides it.
  var hidden = 0.;
  let room = middle - (scene.eye.z - scene.tank.z * .5) / -ray.z;
  for (var i = 0; i < 10; i++) {
    let before = room * (f32(i) + .5) / 10.;
    hidden = max(hidden, smoothstep(LEVEL * .7, LEVEL * 1.1, density(scene.eye + ray * (middle - before))) * smoothstep(0., .2, before));
  }
  let front = scene.eye + ray * (middle - sqrt(max(scene.size * scene.size - miss * miss, 0.)));
  let n = normalize(front - scene.ball.xyz);
  let film = smeared(n);
  let wet = smoothstep(0., .15, film);
  let red = reddened(film);
  let around = EMBER * red * .4 * exp(-max(miss - scene.size, 0.) * 13.) * smoothstep(scene.size * 2.95, scene.size * 1.5, miss) * scene.ball.w * v.seen * (1. - hidden);
  // Cold it is dark, worn steel that mirrors the cell and the blood.
  let worn = smoothstep(.35, .65, fbm(n * 5. + 3., 4));
  let rough = normalize(n + (vec3f(noise(n * 24.), noise(n * 24. + 9.), noise(n * 24. + 21.)) - .5) * .04 * worn);
  let edge = pow(1. - max(dot(n, -ray), 0.), 4.);
  let skin = normalize(mix(rough, n, wet));
  let color = mix(vec3f(.05, .047, .045) * (.5 + worn), mix(vec3f(.1, .0016, .001), vec3f(.042, .0007, .0004), film), wet);
  var steel = shade(front, Surface(color, skin, mix(.25, .07, wet), 1., 1., 0.), v.clip.xy);
  steel += mirror(front, reflect(ray, skin)) * mix(mix(vec3f(.42, .4, .38) * (1. - .5 * worn), vec3f(.06), wet), vec3f(.8), edge);
  let cold = develop(air(steel, front, wet), front, v.clip.xy).rgb;
  let body = mix(cold, 1. - exp(-ember(miss) * red * 1.7), smoothstep(0., .7, scene.ball.w));
  // At its real distance the walls would cut the halo off.
  let clip = scene.viewProj * vec4f(front, 1);
  return Lit(vec4f(mix(around, body, cover), cover), select(0., clip.z / clip.w, cover > 0.));
}
