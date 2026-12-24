# Blood Bath

[![The pmndrs logo, covered in blood, in a flooded concrete cell](public/preview.jpg)](https://kvvasuu.github.io/blood-bath/)

A concrete cell, the [pmndrs](https://github.com/pmndrs) logo, and blood that pours in through the grate until the floor is under.

**[Watch it run](https://kvvasuu.github.io/blood-bath/)** in a browser with WebGPU. Move to stir the blood, click to light the ball and turn on the sound, and use the slider to choose between 10,000 and 100,000 particles, or up to 50,000 on a phone. On a phone, `tilt` in the settings lets gravity follow the way it is held, and `?tilt` at the end of the address turns that on from the start. On a computer, grab the browser window and shake it. With `?showcase` at the end of the address the ball moves by itself and there is no text, a click only turns on the sound. `?particles=150000` goes beyond the slider, up to 200,000, and `?showcase&particles=150000` does both.

## What Blood does

The whole simulation is written in [Blood](https://blood-lang.org) and compiled to an 80 KB WebAssembly module: [`sim/bath.blood`](sim/bath.blood). It is a 3D FLIP fluid solver that runs 60 steps a second on one thread in a web worker. It moves the particles, solves the pressure, makes blood cling to the concrete, throws up spray where it hits something, and handles every collision with the walls, the grate, the logo and the ball. With 100,000 particles a step takes 8 ms on a desktop processor from 2019.

The sound is written in Blood as well: [`sim/sound.blood`](sim/sound.blood), another 29 KB. There are no sound files. The simulation tells the audio thread what happens in every step: how hard blood is stopped and where, which drops land, and how the ball moves through the pool. Blood turns that into up to 256 ringing bubbles, some noise and the echo of the cell.

WebGPU only draws the result. It turns the particles into a density field and ray-marches the surface. There is no 3D engine and there are no textures or model files.

Phones draw the picture at half the size, and [@pmndrs/upscaler](https://github.com/pmndrs/upscaler) (FSR 1) scales it up. Other devices start at full size and only switch when they are too slow. The switch in the corner shows the difference, on a phone it is under `settings`.

| | |
|---|---|
| [`sim/bath.blood`](sim/bath.blood) | the fluid, in Blood |
| [`sim/sound.blood`](sim/sound.blood) | the sound, in Blood |
| [`src/bath.js`](src/bath.js) | the worker that steps it, with the settings for gravity, thickness and pouring |
| [`src/main.js`](src/main.js) | WebGPU setup, pointer and frame loop |
| [`src/sound.js`](src/sound.js) | the audio thread that plays it |
| [`src/showcase.js`](src/showcase.js) | the way of the ball for `?showcase` |
| [`src/*.wgsl`](src) | concrete, hatch, blood, spray, ball and fog shaders |

## Run it

```sh
npm install
npm run dev
```

To try it on a phone in the same network, use `npm run phone`. Browsers only allow WebGPU over https, so the page gets a certificate made on the spot, and the phone warns about it once.

The compiled modules are in the repository, so you only need Blood to change the simulation or the sound. That takes Linux or WSL with Blood 0.0.22, `clang-19` and `lld-19`:

```sh
sh sim/build.sh
```
