// The pmndrs logo: blocks of concrete with narrow gaps between them. The last two are one piece.
// Left, bottom, right and top of each block in metres. It is centred on x and z and stands on y = 0. The block it
// stands on goes on below the floor, so no blood gets under it.
const HALF = .36   // of a block
export const BOXES = [
  [-1, -1, 1, 2], [-3.12, 2.13, -1.12, 4.13], [-1, 2.13, 1, 4.13], [1.13, 2.13, 3.136, 6.266], [-1, 4.26, 3.136, 6.266],
].map(box => box.map(v => v * HALF))
export const DEPTH = 2 * HALF
