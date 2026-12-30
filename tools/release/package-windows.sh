#!/bin/sh
set -eu

tag=$1
host=$2
output=$3
work=$(mktemp -d "${TMPDIR:-/tmp}/strat-windows.XXXXXX")
trap 'rm -rf "$work"' EXIT
tools/release/windows.sh "$host" build --release --skip-proofs --target windows-x86_64 \
  -C strat/driver -o "$work/strat.exe"
tools/release/windows.sh tools/release/package.sh --tag "$tag" --target windows-x86_64 \
  --compiler "$work/strat.exe" --host-compiler "$host" --output "$output"
