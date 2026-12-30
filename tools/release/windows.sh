#!/bin/sh
set -eu

target=windows-x86_64
previous=
for argument in "$@"; do
  if [ "$previous" = --target ]; then
    target=$argument
    break
  fi
  case "$argument" in
    --target=*) target=${argument#--target=}; break ;;
    --) break ;;
  esac
  previous=$argument
done
case "$target" in
  windows-x86_64)
    cpu=x86_64
    platform=x64
    sdk_digest=ce31d6d47c1333c79501814538ad5f9dbdfb78ac0123fb0ec7978fccbc6a7e82
    ;;
  windows-arm64)
    cpu=aarch64
    platform=arm64
    sdk_digest=f7ffa1e63531df4f0da3798cd135a886b4506d54601f6f7c4e85b876d44b4fb3
    ;;
  *)
    echo "windows.sh: unsupported target $target" >&2
    exit 1
    ;;
esac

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

download() {
  curl -fsSL --retry 3 "$1" -o "$2"
  printf '%s  %s\n' "$3" "$2" | shasum -a 256 -c - >&2
}

name=llvm-mingw-${version}-ucrt-${host}
directory=$(cd "$(dirname "$0")/../.." && pwd)/_build
toolchain=$directory/$name
if [ ! -x "$toolchain/bin/$cpu-w64-mingw32-clang" ]; then
  mkdir -p "$directory"
  (
    temporary=$(mktemp -d "$directory/llvm-mingw.XXXXXX")
    trap 'rm -rf "$temporary"' EXIT
    cd "$temporary"
    download "https://github.com/mstorsjo/llvm-mingw/releases/download/$version/$name.tar.xz" toolchain.tar.xz "$digest"
    tar -xf toolchain.tar.xz
    mv "$name" "$toolchain"
  )
fi
sqlite=3550000
sdk=10.0.26100.3916
headers=$directory/winsqlite3-$sqlite-$sdk-$platform
if [ ! -f "$headers/sqlite3.lib" ]; then
  (
    temporary=$(mktemp -d "$directory/winsqlite3.XXXXXX")
    trap 'rm -rf "$temporary"' EXIT
    cd "$temporary"
    download "https://www.sqlite.org/2026/sqlite-amalgamation-$sqlite.zip" sqlite.zip \
      c3408626159420e3096ff78825648787eb92e3e1250ecbae1ea096cfeb1fd782
    package=microsoft.windows.sdk.cpp.$platform
    download "https://api.nuget.org/v3-flatcontainer/$package/$sdk/$package.$sdk.nupkg" sdk.zip \
      "$sdk_digest"
    mkdir sqlite
    unzip -p sqlite.zip "sqlite-amalgamation-$sqlite/sqlite3.h" > sqlite/sqlite3.h
    unzip -p sdk.zip "c/um/$platform/winsqlite3.lib" > sqlite/sqlite3.lib
    mv sqlite "$headers"
  )
fi
export STRAT_CFLAGS="${STRAT_CFLAGS:+$STRAT_CFLAGS }-I\"$headers\" -L\"$headers\""
export STRAT_CC="$toolchain/bin/$cpu-w64-mingw32-clang"
exec "$@"
