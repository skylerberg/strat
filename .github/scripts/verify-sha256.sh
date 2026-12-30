#!/bin/sh
set -eu

expected=$1
file=$2

if command -v shasum >/dev/null 2>&1; then
  actual=$(shasum -a 256 < "$file" | awk '{print $1}')
else
  actual=$(sha256sum < "$file" | awk '{print $1}')
fi

if [ "$actual" != "$expected" ]; then
  echo "SHA-256 mismatch for $file: expected $expected, got $actual" >&2
  exit 1
fi
