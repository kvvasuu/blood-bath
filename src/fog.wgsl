// ---- fog ----
// The view is cut into small cells, finer than the shadows of the bars. Every frame each cell gets the light that
// arrives there, then the cells are added up from the glass inwards. A pixel only has to read the sum.

const FOG = 1.25;                          // how thick it is
const FOG_LOW = 9.;                       // how much thicker it is above the floor or the blood
const FOG_RAYS = 2;                       // points of a cell that a frame looks at
const FOG_STEPS = 10;                     // on the way from the ball to a cell

@group(3) @binding(0) var fog: texture_3d<f32>;         // the sum: light on the way, and what is left of the view
@group(3) @binding(1) var fogIn: texture_3d<f32>;
@group(3) @binding(2) var fogOut: texture_storage_3d<rgba16float, write>;

// The point at a place on the glass, 0 to 1, and a share of the way to the back wall.
fn fogPoint(at: vec3f) -> vec3f {
  let glass = vec3f((at.x - .5) * scene.tank.x, at.y * scene.tank.y, scene.tank.z * .5);
  return scene.eye + (glass - scene.eye) * (1. + at.z * scene.tank.z / (scene.eye.z - glass.z));
}

// Roughly how high the blood stands.
fn flood() -> f32 {
  return scene.count / 5.7 * scene.cell.x * scene.cell.y * scene.cell.z / (scene.tank.x * scene.tank.z);
}

fn fogDensity(p: vec3f) -> f32 {
  let air = textureSampleLevel(wind, fieldSampler, windCell(p), 0);
  let n = noise((p - air.xyz * .22) * vec3f(2.3, 1.7, 2.3) + vec3f(.06, -.13, .04) * scene.time);
  // Close to the glass it is thin, or it would turn the red of the blood into pink.
  let clear = smoothstep(-.1, 1.1, scene.tank.z * .5 - p.z);
  return FOG * ((.25 + 1.5 * n * n) * (.3 + .9 * clear) + FOG_LOW * clear * air.w * (.55 + .9 * n));
}

// ---- wind ----
// The air on a coarse grid, 8 cm a cell. Blood and the ball drag it along, pressure makes it flow around and away,
// and it carries the fog that lies on the floor. xyz: how fast it moves, w: how much of the low fog there is.

@group(3) @binding(3) var wind: texture_3d<f32>;
@group(3) @binding(4) var<storage, read_write> pushes: array<atomic<i32>>;   // momentum and number of the particles in every cell
@group(3) @binding(5) var<storage, read_write> pressures: array<f32>;

fn windCell(p: vec3f) -> vec3f { return p / vec3f(scene.tank.x, scene.top, scene.tank.z) + vec3f(.5, 0, .5); }

@compute @workgroup_size(64) fn windPush(@builtin(global_invocation_id) id: vec3u) {
  if (f32(id.x) >= scene.count) { return; }
  let i = id.x * 3;
  let v = vec3f(velocities[i], velocities[i + 1], velocities[i + 2]);
  let p = world(vec3f(positions[i], positions[i + 1], positions[i + 2]), v);
  let size = vec3i(textureDimensions(fogOut));
  let cell = index(vec3i(windCell(p) * vec3f(size)), size) * 4;
  let push = vec3i(v * scene.cell * 256.);
  atomicAdd(&pushes[cell], push.x);
  atomicAdd(&pushes[cell + 1], push.y);
  atomicAdd(&pushes[cell + 2], push.z);
  atomicAdd(&pushes[cell + 3], 1);
}

// Blood in a cell: how fast it moves, and how much of the cell it fills.
fn pushAt(at: vec3i, size: vec3i) -> vec4f {
  let cell = index(at, size) * 4;
  let count = f32(atomicLoad(&pushes[cell + 3]));
  if (count == 0.) { return vec4f(0); }
  let speed = vec3f(f32(atomicLoad(&pushes[cell])), f32(atomicLoad(&pushes[cell + 1])), f32(atomicLoad(&pushes[cell + 2])));
  let room = vec3f(scene.tank.x, scene.top, scene.tank.z) / vec3f(size);
  let full = scene.cell.x * scene.cell.y * scene.cell.z / (8. * room.x * room.y * room.z);
  return vec4f(speed / 256. / count, min(count * full, 1.));
}

@compute @workgroup_size(4, 4, 4) fn windBlow(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fogOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  let dt = min(scene.dt, .02);
  let room = vec3f(scene.tank.x, scene.top, scene.tank.z);
  let here = (vec3f(at) + .5) / vec3f(size);
  let p = (here - vec3f(.5, 0, .5)) * room;

  // What was upstream a moment ago arrives here, and neighbours drag each other along.
  let speed = textureLoad(fogIn, at, 0).xyz;
  var air = textureSampleLevel(fogIn, fieldSampler, here - speed * dt / room, 0);
  var around = vec3f(0);
  for (var i = 0; i < 6; i++) {
    var d = vec3i(0);
    d[i / 2] = (i & 1) * 2 - 1;
    around += textureLoad(fogIn, clamp(at + d, vec3i(0), size - 1), 0).xyz / 6.;
  }
  var v = mix(air.xyz, around, 1. - exp(-dt * 4.)) * exp(-dt * .5);

  // Moving blood takes the air along, and so does the ball.
  let blood = pushAt(at, size);
  v = mix(v, blood.xyz, 1. - exp(-dt * 14. * blood.w));
  let near = smoothstep(scene.size * 3., scene.size, distance(p, scene.ball.xyz)) * step(.02, scene.size);
  v = mix(v, scene.push, near * (1. - exp(-dt * 25.)));
  v = clamp(v, vec3f(-4), vec3f(4)) * smoothstep(-.05, .03, toLetter(p));

  // Left alone, the fog settles again as a layer that creeps over the floor and rises with the blood.
  let creep = noise(p * vec3f(1.3, 2.2, 1.3) + vec3f(scene.time * .11, scene.time * -.04, 0)) * .65
    + noise(p * vec3f(3.4, 5., 3.4) + vec3f(scene.time * -.16, 0, scene.time * .1)) * .35;
  let rest = smoothstep(.34, .7, creep) * exp(-max(p.y - flood(), 0.) * 2.2);
  textureStore(fogOut, at, vec4f(v, mix(air.w, rest, 1. - exp(-dt * .5))));
}

// The air cannot be squeezed. The pressure is solved in a few rounds, always one half of a checkerboard at a time.
fn windOut(at: vec3i, size: vec3i) -> vec3f {
  return textureLoad(fogIn, clamp(at, vec3i(0), size - 1), 0).xyz * select(vec3f(0), vec3f(1), (at >= vec3i(0)) & (at < size));
}
fn solve(id: vec3u, half: i32) {
  let size = vec3i(textureDimensions(fogOut));
  let at = vec3i(id);
  if (any(at >= size) || ((at.x + at.y + at.z) & 1) != half) { return; }
  var sum = 0.;
  for (var i = 0; i < 3; i++) {
    var d = vec3i(0);
    d[i] = 1;
    sum += pressures[index(at + d, size)] + pressures[index(at - d, size)];
    sum -= (windOut(at + d, size)[i] - windOut(at - d, size)[i]) * .5;
  }
  let here = index(at, size);
  pressures[here] = mix(pressures[here], sum / 6., 1.6);
}
@compute @workgroup_size(4, 4, 4) fn windEven(@builtin(global_invocation_id) id: vec3u) { solve(id, 0); }
@compute @workgroup_size(4, 4, 4) fn windOdd(@builtin(global_invocation_id) id: vec3u) { solve(id, 1); }

@compute @workgroup_size(4, 4, 4) fn windFlow(@builtin(global_invocation_id) id: vec3u) {
  let size = vec3i(textureDimensions(fogOut));
  let at = vec3i(id);
  if (any(at >= size)) { return; }
  var air = textureLoad(fogIn, at, 0);
  for (var i = 0; i < 3; i++) {
    var d = vec3i(0);
    d[i] = 1;
    air[i] -= (pressures[index(at + d, size)] - pressures[index(at - d, size)]) * .5;
    // Nothing leaves through the walls.
    if (at[i] == 0) { air[i] = max(air[i], 0.); }
    if (at[i] == size[i] - 1) { air[i] = min(air[i], 0.); }
  }
  textureStore(fogOut, at, air);
}

// ---- light in the fog ----

// The light of the ball at p. The letter and the blood throw shadows into the fog.
fn fogBall(p: vec3f, jitter: f32) -> vec3f {
  if (scene.ball.w < .01) { return vec3f(0); }
  let way = p - scene.ball.xyz;
  let far = length(way);
  let room = max(far - scene.size, 0.);
  var blood = 0.;
  var clear = 1.;
  for (var i = 0; i < FOG_STEPS; i++) {
    // Closer together near the ball, where blood weighs most.
    let a = (f32(i) + jitter) / f32(FOG_STEPS);
    let q = scene.ball.xyz + way / max(far, 1e-4) * (scene.size + room * a * a);
    clear = min(clear, smoothstep(-.02, .03, toLetter(q)));
    blood += smoothstep(LEVEL * .9, LEVEL * 1.2, density(q)) * room * 2. * a / f32(FOG_STEPS);
  }
  return EMBER * BALL_POWER * scene.ball.w * clear * exp(-THICK * blood) * 1.8 / (far * far + .06);
}

@compute @workgroup_size(8, 8, 4) fn fogLight(@builtin(global_invocation_id) id: vec3u) {
  let size = textureDimensions(fogOut);
  if (any(id >= size)) { return; }
  let p = fogPoint((vec3f(id) + .5) / vec3f(size));
  let half = scene.tank * .5;
  let above = p.y - scene.tank.y;
  var now = vec4f(0);
  if (abs(p.x) < half.x + .05 && (above < .05 || all(abs(p.xz - scene.hatch) < HATCH + .05))) {
    // Edges sharper than the grid would show as steps. So the light is averaged over two cells in every direction,
    // most of it in the middle. A frame takes a few points of them, and the frames flow into each other.
    var lit = 0.;
    for (var i = 0; i < FOG_RAYS; i++) {
      let turn = fract((scene.frame * f32(FOG_RAYS) + f32(i)) * vec3f(.8192, .6711, .5497) + .5);
      let tent = sign(turn - .5) * (1. - sqrt(1. - abs(turn * 2. - 1.)));
      let q = fogPoint((vec3f(id) + .5 + tent) / vec3f(size));
      let s = sunSpace(q);
      lit += beam(q) * textureSampleCompareLevel(shadowMap, shadowSampler, s.xy, s.z) / f32(FOG_RAYS);
    }
    let window = vec3f(scene.hatch.x, scene.tank.y + .1, scene.hatch.y) - p;
    let sky = .4 * SKY / (.6 + dot(window, window) * .45);
    // The lit patch of the floor shines into it from below.
    let floor = vec3f(0, .1, -.35) - p;
    let bounce = .75 / (.7 + dot(floor, floor));
    let light = LAMP * scene.lamp * (SHAFT * lit + sky + bounce) + fogBall(p, hash(vec3i(id) + vec3i(0, 0, i32(scene.frame) * 64)));
    let thick = fogDensity(p);
    now = vec4f(light * thick, thick);
  }
  let old = textureLoad(fogIn, id, 0);
  textureStore(fogOut, id, mix(old, now, 1. - exp(-scene.dt * 11.)));
}

@compute @workgroup_size(8, 8) fn fogSum(@builtin(global_invocation_id) id: vec3u) {
  let size = textureDimensions(fogOut);
  if (any(id.xy >= size.xy)) { return; }
  let at = (vec2f(id.xy) + .5) / vec2f(size.xy);
  let long = distance(fogPoint(vec3f(at, 0)), fogPoint(vec3f(at, 1))) / f32(size.z);
  var light = vec3f(0);
  var left = 1.;
  for (var z = 0u; z < size.z; z++) {
    let here = textureLoad(fogIn, vec3u(id.xy, z), 0);
    let part = exp(-here.a * .13 * long);
    let more = here.rgb * .019 * long * left;
    // The value belongs to the middle of the cell.
    textureStore(fogOut, vec3u(id.xy, z), vec4f(light + more * .5, left * sqrt(part)));
    light += more;
    left *= part;
  }
}

// What the fog between the glass and p does to a colour. blood: how much of the surface is blood, 0 to 1. Fog lies on
// the pool, but it must not hide the red of the streams, splashes and stains above it.
fn air(color: vec3f, p: vec3f, blood: f32) -> vec3f {
  let depth = scene.tank.z * .5 - p.z;
  let on = scene.eye.xy + (p.xy - scene.eye.xy) * (scene.eye.z - scene.tank.z * .5) / (scene.eye.z - p.z);
  // Four samples half a cell apart: between only two cells, slanted edges would show the grid.
  let at = vec3f(on / scene.tank.xy + vec2f(.5, 0), depth / scene.tank.z);
  let next = .5 / vec2f(textureDimensions(fog).xy);
  let sum = (textureSampleLevel(fog, fieldSampler, at + vec3f(next, 0), 0) + textureSampleLevel(fog, fieldSampler, at - vec3f(next, 0), 0)
    + textureSampleLevel(fog, fieldSampler, at + vec3f(next.x, -next.y, 0), 0) + textureSampleLevel(fog, fieldSampler, at + vec3f(-next.x, next.y, 0), 0)) * .25;
  return mix(color, color * sum.a + sum.rgb, 1. - .7 * blood * smoothstep(.05, .45, p.y - flood()));
}
