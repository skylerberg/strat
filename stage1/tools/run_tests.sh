#!/bin/sh
set -eu

root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
truss=${1:-"$root/_build/default/stage0/driver/truss/truss.exe"}
cd "$root"
status=0
for package in $(git ls-files 'stage1/toolchain/*.tests.truss' | cut -d/ -f3 | sort -u); do
  echo "== $package"
  if ! "$truss" test -C "stage1/toolchain/$package"; then
    status=1
  fi
done
exit "$status"
