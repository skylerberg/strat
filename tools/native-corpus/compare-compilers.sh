#!/bin/sh
set -eu

if [ "$#" -ne 2 ] || [ "$(uname -s)" != Darwin ]; then
  echo "Run on macOS from the checkout root with $0 C_DRIVER NATIVE_DRIVER" >&2
  exit 1
fi

export STRAT_STANDARD="$PWD/standard"
cache="$PWD/_build/compiler-comparison"
mkdir -p "$cache"
scratch=$(mktemp -d "$cache/run.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT

measure() {
  backend=$1
  driver=$2
  export STRAT_DATABASE="$cache/$backend.sqlite"
  for dependency in token mir; do
    "$driver" check --skip-proofs --json -C "strat/$dependency" >"$scratch/seed" || { cat "$scratch/seed" >&2; exit 1; }
  done

  (cd "$scratch" && sqlite3 "$STRAT_DATABASE" ".backup $backend.sqlite")
  export STRAT_DATABASE="$scratch/$backend.sqlite"
  size -m "$driver" | awk -v bytes="$(stat -f%z "$driver")" '
    /Section __text:/ { code = $3 }
    /Section (__const|__cstring):/ { constants += $3 }
    END {
      if (!code || !constants) exit 1
      print "driver", bytes, code, constants
    }
  '
  for package in lexer ownership; do
    report="$scratch/$backend-$package.json"
    /usr/bin/time -l -o "$scratch/time" "$driver" check --skip-proofs --json -C "strat/$package" >"$report" || {
      cat "$report" >&2
      exit 1
    }
    awk -v name="$package" '
      /instructions retired/ { instructions = $1 }
      /peak memory footprint/ { memory = $1 }
      END {
        if (!instructions || !memory) exit 1
        print name, instructions, memory
      }
    ' "$scratch/time"
  done
}

measure c "$1" >"$scratch/c"
measure native "$2" >"$scratch/native"
for package in lexer ownership; do
  diff -u "$scratch/c-$package.json" "$scratch/native-$package.json"
done

printf '%-22s %14s %14s %9s\n' Metric C Native Change
paste "$scratch/c" "$scratch/native" | awk '
  function compare(label, c, native) {
    printf "%-22s %14s %14s %+8.2f%%\n", label, c, native, 100 * (native / c - 1)
  }
  $1 == "driver" {
    compare("executable bytes", $2, $6)
    compare("text section bytes", $3, $7)
    compare("constants and strings", $4, $8)
    next
  }
  {
    compare($1 " instructions", $2, $5)
    compare($1 " peak bytes", $3, $6)
  }
'
