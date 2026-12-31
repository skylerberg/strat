#!/bin/sh
set -eu

tag=$1
host=$2
target=$3
sysroot=$4
output=$5
work=$(mktemp -d "${TMPDIR:-/tmp}/strat-musl.XXXXXX")
trap 'rm -rf "$work"' EXIT
export STRAT_CC="${STRAT_CC:-clang}"
export STRAT_CFLAGS="--sysroot=\"$sysroot\"${STRAT_CFLAGS:+ $STRAT_CFLAGS}"
STRAT_CC=/nonexistent "$host" build --release --skip-proofs --target "$target" -C strat/driver -o "$work/strat"
tools/release/package.sh --tag "$tag" --target "$target" --compiler "$work/strat" --host-compiler "$host" --output "$output"
