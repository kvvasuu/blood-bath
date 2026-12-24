// With ?showcase in the address the ball moves by itself and there is no text. While blood pours in, it wanders around
// the logo. Then it dives, throws blood at the walls and the ceiling a few times, and gives them time to dry.
export const PARTICLES = 60000
export const LAMP = 23.5   // the time of the lamp when the blood starts: it falters while the ball is behind the logo
// The places that draw the ball: when, in seconds, and where, in metres: to the right, up, and towards the glass.
// 0, 0, 0 is below the middle of the logo. It cuts the corners, so some lie outside the cell.
const WAY = [
  [0, .35, 1.2, -.66], [.8, .7, 1.9, -.68], [1.5, .35, 2.6, -.75], [2.3, .05, 2.75, -.1],            // up from behind the logo and over it
  [3.1, -.35, 2.6, .75], [3.8, -1.1, 1.8, .8], [4.6, -1.7, .7, .75], [5.4, -2.4, .8, .8],            // down in front, along the floor to the wall
  [6.2, -2.3, 1.9, .75], [6.9, -1.6, 2.5, -.3], [7.7, -1, 1.6, -.72], [8.5, -.75, .5, -.68],         // up again and down behind it
  [9.2, .1, .4, -.66], [10, .95, .4, -.68], [10.8, 2, .5, -.5], [11.5, 2, .5, .7],                   // low behind its foot and out on the right
  [12.3, 1, 1, .85], [13.1, .2, 1.6, .85], [13.8, -.7, 1.3, .85], [14.6, -1.8, .5, .8],              // through the last blood that runs down
  [15.2, -2.2, .2, .7], [15.8, -2.2, .15, .7],                                                       // into the pool
  [16.2, -1.7, .12, .8], [16.45, .6, .12, .8], [16.65, 3.2, .5, .75], [16.85, 3.4, 3.2, .7],         // fast through it and up the wall on the right
  [17.4, 2.3, 2.5, .7], [18, 2.1, 1, .7], [18.5, 2.3, .15, .7],
  [18.9, 1.8, .12, .8], [19.15, -.6, .12, .8], [19.35, -3.2, .4, .75], [19.55, -3.4, 2.2, .7],       // the same to the left
  [20.1, -2.2, 1.7, .7], [20.6, -1.5, .7, .8], [21, -.6, .1, .8],
  [21.4, .3, .05, .8], [21.6, .5, .9, .8], [21.8, .6, 3.1, .75], [22.3, .4, 2.4, .7],                // straight up to the ceiling
  [22.8, -.3, 1.4, .8], [23.3, -1.4, .3, .8], [23.7, -1.9, .1, .8],
  [23.95, -.2, .2, .8], [24.15, 2, 1.3, .8], [24.35, 3.3, 3.3, .7], [24.9, 2.3, 2.4, .7],            // and once more across the front
  [25.8, 1.8, .9, .7], [26.8, 1.8, .2, .7], [28.2, 1.1, .16, .75],                                   // slowly down, and a light under the surface
  [29.7, -.1, .18, .8], [31.3, -1.3, .25, .75], [33, -2, .9, .75], [35, -1.9, 1.9, .7],
  [36.6, -1.6, 2.6, -.1], [38, -1.1, 1.9, -.72], [39.6, -.8, .8, -.7], [41, .2, .4, -.67],           // slowly around the logo
  [42.6, 1.1, .4, -.68], [44.2, 2, .45, -.3], [45.6, 2, .5, .7], [47.4, 1.5, 1.5, .8],
  [49.2, .4, 1.9, .85], [51, -.8, 1.4, .85], [52.6, -1.8, .6, .8],
]
const AGAIN = 20, LOOP = 38   // from this place on it all repeats, after so many seconds

const place = i => {
  if (i < 0) return [i, ...WAY[0].slice(1)]
  const more = WAY.length - AGAIN, turns = Math.max(0, Math.floor((i - AGAIN) / more)), [when, ...where] = WAY[i - turns * more]
  return [when + turns * LOOP, ...where]
}

// Four places draw it at a time, so it never stops and never jerks (a cubic B-spline). In a narrow cell it stays close to the logo.
export function showcase(time, room) {
  let i = 0
  while (place(i + 1)[0] <= time) i++
  const near = [-1, 0, 1, 2].map(k => place(i + k).slice(1)), when = k => place(i + k)[0]
  for (let r = 1; r < 4; r++) for (let k = 3; k >= r; k--) {
    const from = when(k - 3), part = (time - from) / (when(k + 1 - r) - from)
    near[k] = near[k].map((v, axis) => near[k - 1][axis] + (v - near[k - 1][axis]) * part)
  }
  const [x, y, z] = near[3]
  return [x / (1 + (x / room) ** 4) ** .25, y, z]
}
