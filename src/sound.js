// The audio thread. The simulation tells it about every step, and Blood (sim/sound.blood) makes the sound of it.
const BLOCK = 128, DROPS = 16, ECHO = 1.7   // samples at a time, drops that can land within them, and seconds until the echo is gone

registerProcessor('cell', class extends AudioWorkletProcessor {
  constructor({ processorOptions }) {
    super()
    const wasm = new WebAssembly.Instance(new WebAssembly.Module(processorOptions.bytes), {}).exports
    const sizes = [256 * 7, 9 * 4096, 64, 8, DROPS * 4, BLOCK, BLOCK], places = sizes.map(size => wasm.blood_alloc(size * 4, 16) >>> 0)
    const [, , , news, drops, left, right] = places.map((at, i) => new Float32Array(wasm.memory.buffer, at, sizes[i]).fill(0))
    wasm.sound_echo(places[2], sizes[2], ECHO, sampleRate)

    let waiting = [], turn = 0
    this.port.onmessage = ({ data: steps }) => {
      steps.onmessage = ({ data }) => {
        news.set(data.news)
        // The drops of one step land one after the other, not all at once.
        waiting.push(...data.drops.map(drop => ({ drop, wait: Math.random() * sampleRate / 60 / BLOCK })))
      }
    }
    this.play = (l, r) => {
      const now = waiting.filter(({ wait }) => wait < 1).slice(0, DROPS)
      waiting = waiting.filter(one => !now.includes(one)).slice(-64)
      waiting.forEach(one => one.wait--)
      now.forEach(({ drop }, i) => drops.set(drop, i * 4))
      wasm.sound_play(...places.flatMap((at, i) => [at, i === 4 ? now.length * 4 : sizes[i]]), ++turn, sampleRate)
      l.set(left)
      r.set(right)
    }
  }
  process(_, [[left, right]]) {
    this.play(left, right)
    return true
  }
})
