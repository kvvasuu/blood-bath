// With ?showcase in the address the ball moves by itself and there is no text.
export const PARTICLES = 60000
export const LAMP = 13.5   // the time of the lamp when the blood starts: it falters just as the ball lights up
const GLOW = 17.7          // when that is, in seconds since the cell was empty
// Moments, and places in the picture, from 0 to 1 across and down.
const WAY = [
  [8.8, .5, .04],      // down with the blood
  [10, .585, .14],     // in the stream above the logo
  [11.3, .627, .165],
  [12, .74, .3],       // into the pool, and a few strokes from wall to wall
  [12.5, .84, .88],
  [13, .93, .72],
  [13.5, .66, .9],
  [14.1, .16, .9],
  [14.55, .07, .56],
  [15.1, .2, .88],
  [15.7, .62, .92],
  [16.2, .91, .84],
  [16.6, .94, .56],
  [17.2, .84, .9],
  [18.2, .74, .95],    // under the surface it lights up
  [20.2, .34, .95],
  [21.2, .19, .88],
  [22.4, .14, .6],     // and rises
  [24.2, .13, .3],
  [26.2, .25, .19],
  [27.9, .37, .32],
  [28.9, .385, .468],  // there it stays, on the shoulder of the logo
]

export function showcase(t) {
  const next = WAY.findIndex(([at]) => at > t)
  if (!next) return { place: null, on: false }
  if (next < 0) return { place: WAY.at(-1).slice(1), on: true }
  const [before, from, to, after] = [-2, -1, 0, 1].map(i => WAY[Math.min(Math.max(next + i, 0), WAY.length - 1)])
  const x = (t - from[0]) / (to[0] - from[0])
  // A curve through all the places that has no corners.
  const place = [1, 2].map(i => {
    const speed = (a, b) => (b[i] - a[i]) / (b[0] - a[0]) * (to[0] - from[0])
    const go = speed(before, to), come = speed(from, after), way = to[i] - from[i]
    return from[i] + x * (go + x * (3 * way - 2 * go - come + x * (go + come - 2 * way)))
  })
  return { place, on: t > GLOW }
}
