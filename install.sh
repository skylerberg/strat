#!/bin/sh
set -eu

repository=skylerberg/strat
z3_version=5.3.3
prefix=${STRAT_HOME:-${HOME:?set HOME or STRAT_HOME}/.strat}
version=latest
local_archive=
checksum=

fail() {
  echo "install.sh: $*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage: install.sh [--version TAG | --archive FILE --sha256 HASH] [--prefix DIRECTORY]

Downloads a release of the Strat compiler from https://github.com/${repository}/releases,
checks the archive against the release's SHA256SUMS, and installs the compiler as
PREFIX/bin/strat and the standard library under PREFIX/share/strat/standard.

  --version TAG        Install this release, such as v0.1.0, instead of the latest.
  --archive FILE       Install a local release archive with its original file name.
  --sha256 HASH        Expected SHA-256 of the local archive.
  --prefix DIRECTORY   Install under this directory.
                       Default: \$STRAT_HOME, else \$HOME/.strat.
EOF
}

cleanup() {
  trap '' HUP INT TERM
  if [ -e "$previous_library" ] && [ -e "${unpacked}/bin/strat" ]; then
    rm -rf "${prefix}/share/strat"
    mv "$previous_library" "${prefix}/share/strat" ||
      fail "could not restore the previous standard library; it is in ${previous_library}"
  fi
  rm -rf "$staging"
}

uses_musl() {
  if [ -r "/proc/$$/maps" ]; then
    if grep -Eq '/(ld-musl-|libc[.]musl-)' "/proc/$$/maps"; then return 0; fi
    if grep -Eq '/(ld-linux-|libc[.]so[.]6)' "/proc/$$/maps"; then return 1; fi
  fi
  case "$(ldd --version 2>&1 || true)" in
    *musl*) return 0 ;;
    *GLIBC* | *"GNU libc"*) return 1 ;;
  esac
  case "$architecture" in
    x86_64 | amd64) [ -f /lib/ld-musl-x86_64.so.1 ] ;;
    aarch64 | arm64) [ -f /lib/ld-musl-aarch64.so.1 ] ;;
    *) return 1 ;;
  esac
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --version)
        [ "$#" -ge 2 ] || fail "--version needs a release tag"
        version=$2
        shift 2
        ;;
      --archive)
        [ "$#" -ge 2 ] || fail "--archive needs a file"
        local_archive=$2
        shift 2
        ;;
      --sha256)
        [ "$#" -ge 2 ] || fail "--sha256 needs a checksum"
        checksum=$2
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

  if [ -n "$local_archive" ]; then
    [ -n "$checksum" ] || fail "--archive requires --sha256"
    [ "$version" = latest ] || fail "--archive and --version cannot be combined"
  else
    [ -z "$checksum" ] || fail "--sha256 requires --archive"
    command -v curl >/dev/null 2>&1 || fail "curl is required to download the release"
  fi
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

  if [ "$operating_system" = Linux ] && uses_musl; then
    target=$target-musl
  fi

  if [ -n "$local_archive" ]; then
    archive=${local_archive##*/}
    case "$archive" in
      strat-?*-"$target".tar.gz) version=${archive#strat-}; version=${version%-"$target".tar.gz} ;;
      *) fail "expected a Strat archive for $target" ;;
    esac
  elif [ "$version" = latest ]; then
    latest_url=$(curl --fail --silent --show-error --location --head --output /dev/null \
      --write-out '%{url_effective}' "https://github.com/${repository}/releases/latest") ||
      fail "could not look up the latest release of ${repository}"
    case "$latest_url" in
      */releases/tag/*) version=${latest_url##*/} ;;
      *) fail "${repository} has no published release" ;;
    esac
  fi

  archive="strat-${version}-${target}.tar.gz"
  release_url="https://github.com/${repository}/releases/download/${version}"

  mkdir -p "$prefix"
  prefix=$(cd "$prefix" && pwd)
  staging=$(mktemp -d "${prefix}/.install.XXXXXX")
  unpacked="${staging}/strat-${version}-${target}"
  previous_library="${staging}/previous-library"
  trap cleanup EXIT
  trap 'exit 1' HUP INT TERM

  if [ -n "$local_archive" ]; then
    expected=$checksum
    file=$local_archive
  else
    echo "Downloading Strat ${version} for ${target}"
    curl --fail --silent --show-error --location --output "${staging}/SHA256SUMS" "${release_url}/SHA256SUMS" ||
      fail "release ${version} has no SHA256SUMS; check that ${version} is a published release of ${repository}"
    expected=$(awk -v file="$archive" '$2 == file { print $1 }' "${staging}/SHA256SUMS")
    [ -n "$expected" ] || fail "release ${version} has no archive for ${target}"
    curl --fail --silent --show-error --location --output "${staging}/${archive}" "${release_url}/${archive}" ||
      fail "could not download ${release_url}/${archive}"
    file="${staging}/${archive}"
  fi

  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$file" | awk '{ print $1 }')
  elif command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 "$file" | awk '{ print $1 }')
  else
    fail "sha256sum or shasum is required to check the archive"
  fi
  [ "$actual" = "$expected" ] || fail "${archive} has SHA-256 ${actual}, but SHA256SUMS gives ${expected}"

  tar -xzf "$file" -C "$staging"
  [ -x "${unpacked}/bin/strat" ] || fail "${archive} holds no bin/strat"
  [ -f "${unpacked}/share/strat/standard/core.strat" ] || fail "${archive} holds no standard library"

  mkdir -p "${prefix}/bin" "${prefix}/share"
  if [ -e "${prefix}/share/strat" ]; then
    mv "${prefix}/share/strat" "$previous_library"
  fi
  mv "${unpacked}/share/strat" "${prefix}/share/strat"
  mv -f "${unpacked}/bin/strat" "${prefix}/bin/strat"

  echo "Installed Strat ${version} as ${prefix}/bin/strat"

  case ":${PATH}:" in
    *":${prefix}/bin:"*) ;;
    *)
      echo
      echo "${prefix}/bin is not on PATH. Add it in your shell's startup file:"
      echo
      echo "  export PATH=\"${prefix}/bin:\$PATH\""
      ;;
  esac

  if [ -z "${STRAT_Z3:-}" ] && ! command -v z3 >/dev/null 2>&1; then
    echo
    echo "strat check proves code with Z3 ${z3_version}, and no z3 is on PATH. Install it from"
    echo "https://github.com/Z3Prover/z3/releases/tag/z3-${z3_version}, or set STRAT_Z3 to its path."
  fi
}

main "$@"
