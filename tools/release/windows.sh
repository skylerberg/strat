#!/bin/sh
set -eu

version=20261215
case $(uname -s)-$(uname -m) in
  Darwin-arm64|Darwin-x86_64)
    host=macos-universal
    digest=b4351e7d29b9b0a706802a29e9006b0c617e06608d8d781d521d463c783bf46c
    ;;
  Linux-x86_64)
    host=ubuntu-22.04-x86_64
    digest=7f4e94c4c3a22644d55d161c15c3c0cb4aae2373a83af87e460bb8c0af7058be
    ;;
  Linux-aarch64)
    host=ubuntu-22.04-aarch64
    digest=8285046ceb5fb848bcdb8db2bdaef075725453b128ab339f8d4498140dd62eb5
    ;;
  *)
    echo "windows.sh: no LLVM-MinGW toolchain for $(uname -sm)" >&2
    exit 1
    ;;
esac

name=llvm-mingw-${version}-ucrt-${host}
directory=$(cd "$(dirname "$0")/../.." && pwd)/_build
toolchain=$directory/$name
if [ ! -x "$toolchain/bin/x86_64-w64-mingw32-clang" ]; then
  mkdir -p "$directory"
  (
    temporary=$(mktemp -d "$directory/llvm-mingw.XXXXXX")
    trap 'rm -rf "$temporary"' EXIT
    cd "$temporary"
    curl -fsSL --retry 3 "https://github.com/mstorsjo/llvm-mingw/releases/download/$version/$name.tar.xz" -o toolchain.tar.xz
    printf '%s  toolchain.tar.xz\n' "$digest" | shasum -a 256 -c - >&2
    tar -xf toolchain.tar.xz
    mv "$name" "$toolchain"
  )
fi
export STRAT_CC="$toolchain/bin/x86_64-w64-mingw32-clang"
exec "$@"
