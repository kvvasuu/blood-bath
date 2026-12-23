#!/bin/sh
# Compiles the simulation to ../src/bath.wasm. Needs Linux or WSL with Blood 0.0.19, clang-19 and lld-19.
# From Windows: wsl -d Ubuntu-24.04 -u root -- sh sim/build.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
export PATH="$HOME/.blood/bin:$PATH" BLOOD_CC=clang-19 BLOOD_WASM_LD=wasm-ld-19

# Build in the Linux file system: it is much faster than a mounted Windows drive.
work="$HOME/.cache/blood-bath"
mkdir -p "$work"
cp "$here"/*.blood "$work"
cd "$work"
[ "${1:-}" = test ] && exec blood test
blood build bath.root --target wasm32-unknown-unknown --emit cdylib -o bath.wasm
cp bath.wasm "$here/../src/bath.wasm"
ls -l "$here/../src/bath.wasm" | awk '{print $5 " bytes"}'
