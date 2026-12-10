#!/bin/sh
set -eu

repository=skylerberg/truss
z3_version=5.3.3
prefix=${TRUSS_HOME:-${HOME:?set HOME or TRUSS_HOME}/.truss}
version=${TRUSS_VERSION:-latest}

fail() {
  echo "install.sh: $*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage: install.sh [--version TAG] [--prefix DIRECTORY]

Downloads a release of the Strat compiler from https://github.com/${repository}/releases,
checks the archive against the release's SHA256SUMS, and installs the compiler as
PREFIX/bin/strat and the standard library under PREFIX/share/strat/standard. A release
from before the rename to Strat installs as PREFIX/bin/truss and PREFIX/share/truss.

  --version TAG        Install this release, such as v0.1.0, instead of the latest.
                       Default: \$TRUSS_VERSION, else latest.
  --prefix DIRECTORY   Install under this directory.
                       Default: \$TRUSS_HOME, else \$HOME/.truss.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --version)
      [ "$#" -ge 2 ] || fail "--version needs a release tag"
      version=$2
      shift 2
      ;;
    --prefix)
      [ "$#" -ge 2 ] || fail "--prefix needs a directory"
      prefix=$2
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      fail "unknown argument $1"
      ;;
  esac
done

command -v curl >/dev/null 2>&1 || fail "curl is required to download the release"
command -v tar >/dev/null 2>&1 || fail "tar is required to extract the release"

operating_system=$(uname -s)
architecture=$(uname -m)
if [ "$operating_system:$architecture" = Darwin:x86_64 ] &&
  [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || true)" = 1 ]; then
  architecture=arm64
fi
case "$operating_system:$architecture" in
  Linux:x86_64 | Linux:amd64) target=linux-x86_64 ;;
  Linux:aarch64 | Linux:arm64) target=linux-arm64 ;;
  Darwin:arm64 | Darwin:aarch64) target=macos-arm64 ;;
  Darwin:x86_64) target=macos-x86_64 ;;
  *) fail "Strat has no release for $operating_system on $architecture" ;;
esac

if [ "$version" = latest ]; then
  latest_url=$(curl --fail --silent --show-error --location --head --output /dev/null \
    --write-out '%{url_effective}' "https://github.com/${repository}/releases/latest") ||
    fail "could not look up the latest release of ${repository}"
  case "$latest_url" in
    */releases/tag/*) version=${latest_url##*/} ;;
    *) fail "${repository} has no published release" ;;
  esac
fi

release_url="https://github.com/${repository}/releases/download/${version}"

mkdir -p "$prefix"
prefix=$(cd "$prefix" && pwd)
staging=$(mktemp -d "${prefix}/.install.XXXXXX")
trap 'rm -rf "$staging"' EXIT
trap 'exit 1' INT TERM

echo "Downloading release ${version} for ${target}"
curl --fail --silent --show-error --location --output "${staging}/SHA256SUMS" "${release_url}/SHA256SUMS" ||
  fail "release ${version} has no SHA256SUMS; check that ${version} is a published release of ${repository}"
for name in strat truss; do
  archive="${name}-${version}-${target}.tar.gz"
  expected=$(awk -v file="$archive" '$2 == file { print $1 }' "${staging}/SHA256SUMS")
  [ -z "$expected" ] || break
done
[ -n "$expected" ] || fail "release ${version} has no archive for ${target}"
variable_prefix=$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')
curl --fail --silent --show-error --location --output "${staging}/${archive}" "${release_url}/${archive}" ||
  fail "could not download ${release_url}/${archive}"

if command -v sha256sum >/dev/null 2>&1; then
  actual=$(sha256sum "${staging}/${archive}" | awk '{ print $1 }')
elif command -v shasum >/dev/null 2>&1; then
  actual=$(shasum -a 256 "${staging}/${archive}" | awk '{ print $1 }')
else
  fail "sha256sum or shasum is required to check the archive"
fi
[ "$actual" = "$expected" ] || fail "${archive} has SHA-256 ${actual}, but SHA256SUMS gives ${expected}"

tar -xzf "${staging}/${archive}" -C "$staging"
unpacked="${staging}/${name}-${version}-${target}"
[ -x "${unpacked}/bin/${name}" ] || fail "${archive} holds no bin/${name}"
[ -f "${unpacked}/share/${name}/standard/core/core.${name}" ] || fail "${archive} holds no standard library"

mkdir -p "${prefix}/bin" "${prefix}/share"
rm -rf "${prefix}/share/${name}"
mv "${unpacked}/share/${name}" "${prefix}/share/${name}"
mv -f "${unpacked}/bin/${name}" "${prefix}/bin/${name}"

echo "Installed release ${version} as ${prefix}/bin/${name}"

case ":${PATH}:" in
  *":${prefix}/bin:"*) ;;
  *)
    echo
    echo "${prefix}/bin is not on PATH. Add it in your shell's startup file:"
    echo
    echo "  export PATH=\"${prefix}/bin:\$PATH\""
    ;;
esac

if [ -z "${STRAT_Z3:-}${TRUSS_Z3:-}" ] && ! command -v z3 >/dev/null 2>&1; then
  echo
  echo "${name} check proves code with Z3 ${z3_version}, and no z3 is on PATH. Install it from"
  echo "https://github.com/Z3Prover/z3/releases/tag/z3-${z3_version}, or set ${variable_prefix}_Z3 to its path."
fi

if [ -z "${STRAT_CC:-}${TRUSS_CC:-}" ] && ! command -v clang >/dev/null 2>&1 && ! command -v cc >/dev/null 2>&1; then
  echo
  echo "${name} builds programs with a C compiler, and neither clang nor cc is on PATH. Install one,"
  echo "or set ${variable_prefix}_CC to its path."
fi
