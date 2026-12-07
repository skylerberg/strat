#!/bin/bash
set -u
root="$(cd "$(dirname "$0")" && pwd)"
truss="${TRUSS:-truss}"
metadata="$(mktemp -d)"
trap 'rm -rf "$metadata"' EXIT

check_rust() {
  local source="$1" output
  output="$(rustc --edition 2024 --crate-type lib --emit=metadata -A dead_code \
    -o "$metadata/out.rmeta" "$source" 2>&1)"
  local status=$?
  printf '%s\n' "$output" > "${source%.rs}.result.txt"
  if [ "$status" -eq 0 ]; then echo "accepted"; else echo "rejected"; fi
}

check_truss() {
  local package="$1" output
  if [ ! -f "$package/truss.toml" ]; then
    printf '[package]\nname = "corpus"\ntruss = "0.1"\n' > "$package/truss.toml"
  fi
  output="$("$truss" check -C "$package" 2>&1)"
  local status=$?
  printf '%s\n' "$output" > "$package/result.txt"
  if [ "$status" -eq 0 ]; then echo "accepted"; else
    local codes
    codes="$(grep -oE 'error\[[a-z_.]+\]' "$package/result.txt" | sort -u | tr '\n' ' ')"
    echo "rejected ${codes}"
  fi
}

filter="${1:-}"
for pattern in "$root"/patterns/*/ "$root"/soundness/*/; do
  name="$(basename "$pattern")"
  case "$name" in *"$filter"*) ;; *) continue ;; esac
  line="$name"
  for source in "$pattern"*.rs; do
    [ -f "$source" ] || continue
    line="$line | $(basename "$source"): $(check_rust "$source")"
  done
  for package in "$pattern"*/; do
    ls "$package"*.truss > /dev/null 2>&1 || continue
    line="$line | $(basename "$package"): $(check_truss "${package%/}")"
  done
  echo "$line"
done
