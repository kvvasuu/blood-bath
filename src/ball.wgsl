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
  return EMBER * BALL_POWER * scene.ball.w * clear * exp(-THICK * blood) / (far * far + .06);
}

// White hot in the middle, orange at the rim. miss is how far from its middle the view passes.
fn ember(miss: f32) -> vec3f {
  let facing = max(1. - miss * miss / (scene.size * scene.size), 0.);
  return mix(vec3f(1.2, .5, .13), vec3f(2., 1.6, 1.), facing * facing);
}

// The ball seen through blood, and the blood around it that glows. The samples crowd where the view passes it closest.
fn glow(p: vec3f, ray: vec3f, pixel: vec2f) -> vec3f {
  if (scene.ball.w < .01) { return vec3f(0); }
  let middle = dot(scene.ball.xyz - p, ray);
  let miss = max(length(p + ray * middle - scene.ball.xyz), .04);
  let hit = smoothstep(scene.size, scene.size * .94, miss) * step(0., middle);
  let first = atan(-middle / miss);
  let turn = max(atan(.5 / miss) - first, 0.) / 12.;
  let under = sunk();
  var sum = vec3f(0);
  var blood = 0.;
  for (var i = 0; i < 12; i++) {
    let along = miss * tan(first + turn * (f32(i) + grain(pixel)));
    let q = p + ray * (middle + along);
    let full = smoothstep(LEVEL * .9, LEVEL * 1.15, density(q)) * step(0., toLetter(q));
    let away = sqrt(miss * miss + along * along);
    blood += full * turn * away * away / miss;
    // The gap around the ball glows like the blood does, or the ball would have a dark outline.
    sum += max(full, under * smoothstep(scene.size * 1.8, scene.size * 1.4, away)) * exp(-THICK * (blood + max(away - scene.size * 1.3, 0.)));
  }
  // Blood blurs what lies in it, so the ball has no sharp rim there.
  var front = 0.;
  let gap = max(middle - scene.size, 0.) / 6.;
  for (var i = 0; i < 6; i++) { front += gap * smoothstep(LEVEL * .9, LEVEL * 1.15, density(p + ray * gap * (f32(i) + .5))); }
  let through = hit * smoothstep(scene.size, scene.size * .2, miss) * exp(-vec3f(1.8, 9., 18.) * front) * ember(miss);
  return (sum * turn / miss * vec3f(.09, .07, .06) * EMBER * BALL_POWER + through * .8) * scene.ball.w;
}

// The glow in the smoke between the glass and a point `far` along the ray.
fn halo(start: vec3f, ray: vec3f, far: f32) -> vec3f {
  let middle = dot(scene.ball.xyz - start, ray);
  let miss = max(length(start + ray * middle - scene.ball.xyz), scene.size * .6);
  return EMBER * BALL_POWER * scene.ball.w * (atan((far - middle) / miss) + atan(middle / miss)) / miss * .011 * (1. - sunk());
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
}
@vertex fn ballVertex(@builtin(vertex_index) i: u32) -> Ball {
  let to = normalize(scene.eye - scene.ball.xyz);
  let side = normalize(cross(vec3f(0, 1, 0), to));
  let at = (vec2f(f32(i & 1), f32(i >> 1)) * 2. - 1.) * scene.size * 3.;
  let p = scene.ball.xyz + side * at.x + cross(to, side) * at.y;
  return Ball(scene.viewProj * vec4f(p, 1), p);
}
// The same seen from the light.
@vertex fn ballShadowVertex(@builtin(vertex_index) i: u32) -> Drop {
  let at = vec2f(f32(i & 1), f32(i >> 1)) * 2. - 1.;
  let clip = scene.sunProj * vec4f(scene.ball.xyz, 1);
  return Drop(vec4f(clip.xy + at * scene.size / 1.7, clip.zw), at);
}
@fragment fn ballFragment(v: Ball) -> Lit {
  let ray = normalize(v.p - scene.eye);
  let middle = dot(scene.ball.xyz - scene.eye, ray);
  let miss = length(scene.eye + ray * middle - scene.ball.xyz);
  let pixel = scene.tank.y / scene.pixels * middle / (scene.eye.z - scene.tank.z * .5);
  let cover = smoothstep(pixel, -pixel, miss - scene.size);
  let around = EMBER * .4 * exp(-max(miss - scene.size, 0.) * 13.) * smoothstep(scene.size * 2.95, scene.size * 1.5, miss) * scene.ball.w;
  let front = scene.eye + ray * (middle - sqrt(max(scene.size * scene.size - miss * miss, 0.)));
  // Cold it is dark, worn steel that mirrors the cell and the blood.
  let n = normalize(front - scene.ball.xyz);
  let worn = smoothstep(.35, .65, fbm(n * 5. + 3., 4));
  let rough = normalize(n + (vec3f(noise(n * 24.), noise(n * 24. + 9.), noise(n * 24. + 21.)) - .5) * .04 * worn);
  let edge = pow(1. - max(dot(n, -ray), 0.), 4.);
  var steel = shade(front, Surface(vec3f(.05, .047, .045) * (.5 + worn), rough, .25, 1., 0.), v.clip.xy);
  steel += mirror(front, reflect(ray, rough)) * mix(vec3f(.42, .4, .38) * (1. - .5 * worn), vec3f(.8), edge);
  let cold = develop(air(steel, front, v.clip.xy), front, v.clip.xy).rgb;
  let body = mix(cold, 1. - exp(-ember(miss) * 1.7), smoothstep(0., .7, scene.ball.w));
  let clip = scene.viewProj * vec4f(front, 1);
  return Lit(vec4f(mix(around, body, cover), cover), clip.z / clip.w);
}
