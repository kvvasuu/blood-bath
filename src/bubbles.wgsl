// ---- bubbles ----
// sim/bath.blood knows where each one floats, but its grid is coarse. The height comes from the field the blood is drawn from.
const BUBBLE_SIZE = 0.8;
const BUBBLE_LIGHT = 1.;
const BUBBLE_EDGE = .6;      // how much the rim covers the blood, less is clearer
const BUBBLE_SINK = 0.12;     // how far its middle lies under the surface, in radii

struct Bubble {
  @builtin(position) clip: vec4f,
  @location(0) at: vec2f,
  @location(1) @interpolate(flat) middle: vec3f,
  @location(2) @interpolate(flat) size: vec2f,      // radius, how much is seen
}
@vertex fn bubbleVertex(@builtin(vertex_index) i: u32, @location(0) place: vec4f, @location(1) time: vec4f) -> Bubble {
  let q = world(place.xyz, vec3f(0));
  // The surface nearest to where the simulation has the pool: up out of the blood or down into it.
  // Searched from above, a drop flying by would be found first.
  let step = scene.cell.y / 6.;
  let under = density(q) >= LEVEL;
  var y = q.y;
  var found = false;
  for (var k = 0; k < 14 && !found; k++) {
    let ahead = y + select(-step, step, under);
    found = (density(vec3f(q.x, ahead, q.z)) >= LEVEL) != under;
    if (!found) { y = ahead; }
  }
  var low = select(y - step, y, under);
  var high = low + step;
  for (var j = 0; j < 4; j++) {
    let m = (low + high) * .5;
    if (density(vec3f(q.x, m, q.z)) < LEVEL) { high = m; } else { low = m; }
  }
  // The blood is drawn with rounder curves than these, so one more step on those.
  let on = vec3f(q.x, low, q.z);
  let e = vec3f(0, step, 0);
  let fall = (density(on + e) - density(on - e)) / (2. * step);
  low += clamp((LEVEL - rounded(on)) / min(fall, -.5), -step, step);
  let r = select(0., place.w * BUBBLE_SIZE * smoothstep(0., .15, time.x), found);
  let middle = vec3f(q.x, low - r * BUBBLE_SINK, q.z);
  // Smaller than a few pixels it would twinkle, so it is drawn that large and fainter.
  let drawn = select(0., max(r, pixelAt(middle) * 1.8), found);
  let view = normalize(scene.eye - middle);
  let right = normalize(cross(vec3f(0, 1, 0), view));
  let at = corner(i);
  let p = middle + (right * at.x + cross(view, right) * at.y) * drawn;
  return Bubble(scene.viewProj * vec4f(p, 1), at, middle, vec2f(drawn, smoothstep(time.y, time.y - .12, time.x) * r / max(drawn, 1e-5)));
}
struct Dome { @location(0) color: vec4f, @builtin(frag_depth) depth: f32 }
@fragment fn bubbleFragment(v: Bubble) -> Dome {
  let d = length(v.at);
  if (d >= 1.) { discard; }
  let view = normalize(scene.eye - v.middle);
  let right = normalize(cross(vec3f(0, 1, 0), view));
  let n = right * v.at.x + cross(view, right) * v.at.y + view * sqrt(1. - d * d);
  let p = v.middle + n * v.size.x;
  let lit = beam(p) * scene.lamp;
  let bounce = reflect(-view, n);
  let rim = pow(d, 6.);
  let big = smoothstep(2., 9., v.size.x / pixelAt(v.middle));
  let glint = pow(max(dot(bounce, scene.sun), 0.), mix(14., 90., big)) * (.8 + 8. * lit) * mix(.25, 1., big);
  let reflection = mirror(p, bounce) + LAMP * (.07 * (.3 + lit) * BUBBLE_LIGHT + glint);
  let bottom = 1. - smoothstep(0., 1., v.at.y);
  let color = mix(reflection, vec3f(.09, .0012, .0008), 0.7 * bottom);
  // Cut at the waterline here. A little closer to the eye, or the trembling surface would hide it on and off.
  let dry = smoothstep(-.003, .003, p.y - v.middle.y - v.size.x * BUBBLE_SINK);
  let clip = scene.viewProj * vec4f(p + view * .05, 1);
  let alpha = clamp(.02 + BUBBLE_EDGE * rim + glint, 0., 1.) * smoothstep(1., .9, d) * v.size.y * dry;
  return Dome(vec4f(develop(air(color, p, 1.), p, v.clip.xy).rgb, alpha), clip.z / clip.w);
}