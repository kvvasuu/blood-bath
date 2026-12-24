#!/bin/sh
# Compiles the simulation and the sound to ../src/bath.wasm and ../src/sound.wasm.
# Needs Linux or WSL with Blood 0.0.19, clang-19 and lld-19.
# From Windows: wsl -d Ubuntu-24.04 -u root -- sh sim/build.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
export PATH="$HOME/.blood/bin:$PATH" BLOOD_CC=clang-19 BLOOD_WASM_LD=wasm-ld-19

for name in bath sound; do
  # Build in the Linux file system: it is much faster than a mounted Windows drive.
  # Each module is a package of its own, or it would also contain everything the other one exports.
  work="$HOME/.cache/blood-bath/$name"
  mkdir -p "$work"
  cd "$work"
  cp "$here/$name.blood" .
  sed "s/bath/$name/g" "$here/package.blood" > package.blood
  blood build "$name.root" --target wasm32-unknown-unknown --emit cdylib -o "$name.wasm"
  cp "$name.wasm" "$here/../src/$name.wasm"
  ls -l "$name.wasm" | awk '{print $5 " bytes"}'
done
