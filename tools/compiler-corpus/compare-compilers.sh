#!/bin/sh
set -eu

if [ "$#" -ne 4 ]; then
  echo "usage: $0 BASE_COMPILER BASE_STANDARD NEW_COMPILER NEW_STANDARD" >&2
  exit 2
fi

corpus=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

build() {
  STRAT_STANDARD="$2" STRAT_DATABASE="$scratch/$4-database" "$1" build "$corpus/$3.strat" -o "$scratch/$4" \
    >"$scratch/log" 2>&1 || { cat "$scratch/log" >&2; exit 1; }
  rm -rf "$scratch/$4-database"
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
  build "$1" "$2" "$program" base
  build "$3" "$4" "$program" new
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
