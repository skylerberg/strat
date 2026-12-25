#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
  echo "usage: $0 PREFIX" >&2
  exit 2
fi

checkout=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1/bin" "$1/share/strat"
ln -sfn "$checkout/standard" "$1/share/strat/standard"
