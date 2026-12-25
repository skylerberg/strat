#!/bin/sh
set -eu

newest_supported=2.34

fail() {
  echo "check_glibc.sh: $*" >&2
  exit 1
}

[ "$#" -eq 1 ] || fail "usage: check_glibc.sh PROGRAM"
program=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
[ -x "$program" ] || fail "program is not executable: $program"

required=$(ldd -v "$program" | awk -v header="${program}:" '
  { line = $0; sub(/^[ \t]+/, "", line) }
  line == header { in_program = 1; next }
  line ~ /:$/ { in_program = 0 }
  in_program && match(line, /GLIBC_[0-9.]+/) { print substr(line, RSTART + 6, RLENGTH - 6) }
' | sort -V | tail -n 1)
[ -n "$required" ] || fail "ldd reports no glibc version that ${program} requires"

newest=$(printf '%s\n%s\n' "$required" "$newest_supported" | sort -V | tail -n 1)
[ "$newest" = "$newest_supported" ] ||
  fail "${program} requires glibc ${required}, but a release may require at most ${newest_supported}"

echo "${program} requires glibc ${required}"
