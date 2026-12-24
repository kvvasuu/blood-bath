// With ?showcase in the address the ball wanders around the logo by itself and there is no text.
export const PARTICLES = 60000
export const LAMP = 23.5   // the time of the lamp when the blood starts: it falters while the ball is behind the logo
const PACE = 1.3           // places a second
// The places that draw the ball, in metres: to the right, up, and towards the glass. 0, 0, 0 is below the middle of the
// logo. It cuts the corners, so some lie outside the cell.
const WAY = [
  [.35, 1.2, -.66], [.7, 1.9, -.68], [.35, 2.6, -.75], [.05, 2.75, -.1],            // up from behind the logo and over it
  [-.35, 2.6, .75], [-1.1, 1.8, .8], [-1.7, .7, .75], [-2.4, .8, .8],               // down in front, along the floor to the wall
  [-2.3, 1.9, .75], [-1.6, 2.5, -.3], [-1, 1.6, -.72], [-.75, .5, -.68],            // up again and down behind it
  [.1, .4, -.66], [.95, .4, -.68], [2, .5, -.5], [2, .5, .7],                       // low behind its foot and out on the right
  [1, 1, .85], [.2, 1.6, .85], [-.7, 1.3, .85], [-1.8, .5, .8],                     // through the blood that runs down, and into the pool
  [-2.9, .18, 0], [0, .4, -1.2], [2.9, .18, 0], [0, .2, 1.2], [-2.9, .3, .3],       // fast around the foot
  [-2, 1.6, .8], [-1.4, 2.5, .6], [-.4, 2.75, .2], [.6, 2.75, .3],                  // out of it and over the logo
  [1.7, 2.2, .75], [2.1, 1.3, .8], [1.4, .75, .85], [.3, 1.1, .85],                 // down on the right and past the front
  [-.5, 1.9, .85], [-1.5, 2, .8], [-2.3, 1.2, .8], [-2.3, 1.7, .6],                 // round the left
  [-1.7, 2.5, -.3], [-1, 1.8, -.7], [-.4, 1.05, -.66],                              // and behind it, where it began
]

// Four of them draw it at a time, so it never stops and never jerks. In a narrow cell it stays close to the logo.
export function showcase(time, room) {
  const t = time * PACE, i = Math.floor(t), f = t - i
  const pull = [(1 - f) ** 3, 3 * f ** 3 - 6 * f ** 2 + 4, 1 + 3 * f + 3 * f ** 2 - 3 * f ** 3, f ** 3]
  const [x, y, z] = [0, 1, 2].map(axis => pull.reduce((sum, share, k) => sum + share / 6 * WAY.at((i + k - 1) % WAY.length)[axis], 0))
  return [x / (1 + (x / room) ** 4) ** .25, y, z]
}
