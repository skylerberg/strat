#!/bin/sh
set -eu

truss=$1
status=0
for package in $(git ls-files 'stage1/toolchain/*.tests.truss' | cut -d/ -f3 | sort -u); do
  echo "::group::$package"
  if ! "$truss" test --no-server --skip-proofs -C "stage1/toolchain/$package"; then
    status=1
  fi
  echo "::endgroup::"
done
exit "$status"
