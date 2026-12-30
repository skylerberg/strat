#!/bin/sh
set -eu

tag=$1
host=$2
target=$3
output=$4
work=$(mktemp -d "${TMPDIR:-/tmp}/strat-windows.XXXXXX")
trap 'rm -rf "$work"' EXIT
tools/release/windows.sh "$host" build --release --skip-proofs --target "$target" \
  -C strat/driver -o "$work/strat.exe"
tools/release/windows.sh tools/release/package.sh --tag "$tag" --target "$target" \
  --compiler "$work/strat.exe" --host-compiler "$host" --output "$output"
