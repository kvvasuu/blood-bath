// ---- ball ----
// A steel ball at the pointer. Blood bounces off it. A click makes it glow, and blood lets only its red light pass.

const EMBER = vec3f(1., .6, .27);
const BALL_POWER = 1.;
const THICK = vec3f(2.4, 28., 42.);       // how fast blood swallows red, green and blue, per metre

// How much of the ball is under, from 0 to 1. It pushes the blood away, so look all around it.
fn sunk() -> f32 {
  let r = scene.size * 1.1;
  let c = scene.ball.xyz;
  let at = vec4f(density(c + vec3f(r)), density(c + vec3f(-r, -r, r)), density(c + vec3f(-r, r, -r)), density(c + vec3f(r, -r, -r)));
  return dot(smoothstep(vec4f(LEVEL * .9), vec4f(LEVEL * 1.15), at), vec4f(.25));
}

// The light of the ball that reaches p, past the letter and through the blood in between.
fn ballAt(p: vec3f, pixel: vec2f) -> vec3f {
  if (scene.ball.w < .01) { return vec3f(0); }
  // From the ball outwards, in small steps at first: blood right at the ball dims the whole room.
  let way = p - scene.ball.xyz;
  let far = length(way);
  let ray = way / far;
  let least = far / 20.;
  var s = scene.size + .03 * grain(pixel);
  var blood = 0.;
  var clear = 1.;
  for (var i = 0; i < 32 && s < far; i++) {
    let q = scene.ball.xyz + ray * s;
    let away = toLetter(q);
    // The ball is no point: the further the shadow falls, the softer it gets.
    clear = min(clear, smoothstep(-1., 1., away / (.004 + scene.size * .8 * (1. - s / far))));
    let step = min(min(max(min(away, .2), least), .03 + (s - scene.size) * .3), far - s + .001);
    blood += smoothstep(LEVEL * .9, LEVEL * 1.2, density(q)) * step;
    s += step;
  }
  let rise = p.y - scene.tank.y;
  if (rise > .01) {
    // Up into the shaft it shines through the opening and past the bars.
    let lean = way.xz / way.y;
    let edge = smoothstep(vec2f(.03), vec2f(-.03), abs(p.xz - lean * rise - scene.hatch) - HATCH);
    clear *= edge.x * edge.y * select(1., bars(p.xz - lean * (rise - BAR_RISE) - scene.hatch, .015), rise > BAR_RISE + BAR);
  }
  return EMBER * BALL_POWER * scene.ball.w * clear * exp(-THICK * blood) / (far * far + .06);
}

// White hot in the middle, orange at the rim. miss is how far from its middle the view passes.
fn ember(miss: f32) -> vec3f {
  let facing = max(1. - miss * miss / (scene.size * scene.size), 0.);
  return mix(vec3f(1.2, .5, .13), vec3f(2., 1.6, 1.), facing * facing);
}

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
  var sum = vec3f(0);
  var through = vec3f(0);
  var blood = 0.;
  var edge = -middle;
  for (var i = 0; i < 12; i++) {
    if (i == 6) {
      sum += under * exp(-THICK * blood) * (leave - enter);
      // Blood blurs what lies in it, so the ball has no sharp rim there.
      through = hit * smoothstep(scene.size, scene.size * .2, miss) * exp(-vec3f(1.8, 9., 18.) * blood) * ember(miss);
      edge = miss * tan(leave);
    }
    let turn = select(enter - first, last - leave, i >= 6) / 6.;
    let start = select(first, leave, i >= 6) + turn * f32(i % 6);
    let along = miss * tan(start + turn * .5);
    let q = p + ray * (middle + along);
    let full = smoothstep(LEVEL * .9, LEVEL * 1.15, density(q)) * step(0., toLetter(q));
    let away = sqrt(miss * miss + along * along);
    // The gap around the ball glows like the blood does, or the ball would have a dark outline.
    let lit = max(full, under * smoothstep(scene.size * 1.8, scene.size * 1.4, away));
    sum += lit * exp(-THICK * (blood + full * (along - edge) + max(away - scene.size * 1.3, 0.))) * turn;
    let next = miss * tan(start + turn);
    blood += full * (next - edge);
    edge = next;
  }
  return (sum / miss * vec3f(.09, .07, .06) * EMBER * BALL_POWER + through * .8) * scene.ball.w;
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
  @location(1) @interpolate(flat) seen: f32,      // how much of the ball no blood hides, 0 to 1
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
  return Ball(scene.viewProj * vec4f(p, 1), p, seen);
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
  let around = EMBER * .4 * exp(-max(miss - scene.size, 0.) * 13.) * smoothstep(scene.size * 2.95, scene.size * 1.5, miss) * scene.ball.w * v.seen * (1. - hidden);
  let front = scene.eye + ray * (middle - sqrt(max(scene.size * scene.size - miss * miss, 0.)));
  // Cold it is dark, worn steel that mirrors the cell and the blood.
  let n = normalize(front - scene.ball.xyz);
  let worn = smoothstep(.35, .65, fbm(n * 5. + 3., 4));
  let rough = normalize(n + (vec3f(noise(n * 24.), noise(n * 24. + 9.), noise(n * 24. + 21.)) - .5) * .04 * worn);
  let edge = pow(1. - max(dot(n, -ray), 0.), 4.);
  var steel = shade(front, Surface(vec3f(.05, .047, .045) * (.5 + worn), rough, .25, 1., 0.), v.clip.xy);
  steel += mirror(front, reflect(ray, rough)) * mix(vec3f(.42, .4, .38) * (1. - .5 * worn), vec3f(.8), edge);
  let cold = develop(air(steel, front, 0.), front, v.clip.xy).rgb;
  let body = mix(cold, 1. - exp(-ember(miss) * 1.7), smoothstep(0., .7, scene.ball.w));
  // At its real distance the walls would cut the halo off.
  let clip = scene.viewProj * vec4f(front, 1);
  return Lit(vec4f(mix(around, body, cover), cover), select(0., clip.z / clip.w, cover > 0.));
}
