// ---- bubbles ----
// sim/bath.blood moves them, but its grid is coarse. The last bit of the height comes from the field the blood is drawn from.
// The skin is blood too, no soap: thick, dark and wet at the foot, thinner at the top where it has run down.
const BUBBLE_SINK = .12;      // how far its middle lies under the surface, in radii
const BUBBLE_SKIN = vec2f(.9, 2.6);      // how much the skin hides, at the top and at the foot

struct Bubble {
  @builtin(position) clip: vec4f,
  @location(0) at: vec2f,
  @location(1) @interpolate(flat) middle: vec3f,
  @location(2) @interpolate(flat) size: vec4f,      // radius, how much is seen, the height of the surface, the radius it really has
}
// The height of the surface nearest to q. Searched from above, a drop flying by would be found first. It is never further
// away than a cell, so a bubble cannot jump to other blood.
fn surfaceAt(q: vec3f) -> f32 {
  let step = scene.cell.y / 6.;
  let under = density(q) >= LEVEL;
  var y = q.y;
  for (var k = 0; k < 6; k++) {
    let ahead = y + select(-step, step, under);
    if ((density(vec3f(q.x, ahead, q.z)) >= LEVEL) != under) { break; }
    y = ahead;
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
  return low + clamp((LEVEL - rounded(on)) / min(fall, -.5), -step, step);
}
// place: where it is and its radius. state: its speed along x and z, how far it is out of the blood, its skin while it pops.
@vertex fn bubbleVertex(@builtin(vertex_index) i: u32, @location(0) place: vec4f, @location(1) state: vec4f) -> Bubble {
  if (state.z <= 0.) { return Bubble(vec4f(0, 0, 0, 1), vec2f(0), vec3f(0), vec4f(0)); }
  let q = world(place.xyz, vec3f(state.x, 0, state.y));
  let top = surfaceAt(q);
  // It comes up out of the blood until only a bit of it is left under the surface.
  let r = place.w;
  let middle = vec3f(q.x, top - r * mix(1., BUBBLE_SINK, smoothstep(0., 1., state.z)), q.z);
  // Smaller than a few pixels it would twinkle, so it is drawn that large and fainter.
  let drawn = max(r, pixelAt(middle) * 1.8);
  let view = normalize(scene.eye - middle);
  let right = normalize(cross(vec3f(0, 1, 0), view));
  let at = corner(i);
  let p = middle + (right * at.x + cross(view, right) * at.y) * drawn;
  return Bubble(scene.viewProj * vec4f(p, 1), at, middle, vec4f(drawn, state.w * r / drawn, top, r));
}
struct Dome { @location(0) color: vec4f, @builtin(frag_depth) depth: f32 }
@fragment fn bubbleFragment(v: Bubble) -> Dome {
  let d = length(v.at);
  if (d >= 1.) { discard; }
  let view = normalize(scene.eye - v.middle);
  let right = normalize(cross(vec3f(0, 1, 0), view));
  var n = right * v.at.x + cross(view, right) * v.at.y + view * sqrt(1. - d * d);
  let p = v.middle + n * v.size.x;
  let high = (p.y - v.size.z) / v.size.x;      // above the pool, in radii
  let foot = smoothstep(.5, 0., high);
  n = normalize(mix(n, vec3f(0, 1, 0), foot * .6));      // it runs out into the pool
  let facing = clamp(dot(n, view), 0., 1.);
  let own = mix(.75, 1.5, fract(v.size.w * 9173.));      // no two skins are alike
  let skin = mix(BUBBLE_SKIN.x, BUBBLE_SKIN.y, foot) * own / max(facing, .25);
  let lit = beam(p);

  var color = shade(p, Surface(vec3f(.085, .0012, .0008), n, .05, mix(1., .35, foot), 1., .03), v.clip.xy);
  color += LAMP * scene.lamp * (.5 + 2.5 * lit) * vec3f(.075, .0011, .0008) * exp(-skin);      // what shines through
  // Wet like the blood around it. A bubble of a few pixels would twinkle, so it shines less.
  let big = smoothstep(1.5, 6., v.size.x / pixelAt(v.middle));
  let bounce = reflect(-view, n);
  let lamp = max(dot(bounce, scene.sun), 0.);
  let glint = pow(lamp, 90.) * 40. * lit * scene.lamp * big * (1. - foot);
  color += (mirror(p, bounce) * vec3f(.8, .35, .3) + LAMP * glint) * (.03 + .35 * pow(1. - max(facing, .3), 5.)) * (1. - .7 * foot);

  // A little closer to the eye, or the trembling surface would hide it on and off.
  let clip = scene.viewProj * vec4f(p + view * .05, 1);
  let alpha = (1. - exp(-skin)) * smoothstep(1., .85, d) * smoothstep(0., .25, high) * v.size.y;
  return Dome(vec4f(develop(air(color, p, 1.), p, v.clip.xy).rgb, alpha), clip.z / clip.w);
}
