#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
  echo "usage: $0 BASE_PREFIX NEW_PREFIX" >&2
  exit 2
fi

corpus=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

build() {
  STRAT_DATABASE="$scratch/$3-database" "$1/bin/strat" build "$corpus/$2.strat" -o "$scratch/$3" \
    >"$scratch/log" 2>&1 || { cat "$scratch/log" >&2; exit 1; }
  rm -rf "$scratch/$3-database"
}

count_instructions() {
  if [ "$(uname -s)" = Darwin ]; then
    /usr/bin/time -l -o "$scratch/time" "$@" >"$scratch/output"
    awk '/instructions retired/ { print $1 }' "$scratch/time"
  else
    perf stat -x, -e instructions:u -o "$scratch/time" -- "$@" >"$scratch/output"
    awk -F, '/instructions:u/ { print $1 }' "$scratch/time"
  fi
}

printf '%-28s %14s %14s %8s\n' Program Base New Ratio
for source in "$corpus"/*.strat; do
  program=$(basename "$source" .strat)
  build "$1" "$program" base
  build "$2" "$program" new
  base=$(count_instructions "$scratch/base" 20000)
  mv "$scratch/output" "$scratch/expected"
  new=$(count_instructions "$scratch/new" 20000)
  if ! cmp -s "$scratch/expected" "$scratch/output"; then
    echo "$program prints another result" >&2
    exit 1
  fi
  awk -v program="$program" -v base="$base" -v new="$new" \
    'BEGIN { printf "%-28s %14d %14d %8.3f\n", program, base, new, new / base }'
done
