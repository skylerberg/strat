#!/bin/sh
set -eu

if [ "$#" -ne 0 ]; then
  echo "Usage: import.sh" >&2
  echo "Replaces usr/include with the headers of Apple's open-source releases that Strat's C includes." >&2
  exit 2
fi

sysroot=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$sysroot/../.." && pwd)
clang=${STRAT_CC:-clang}
availability_version=155

work=$(mktemp -d "${TMPDIR:-/tmp}/strat-macos-sysroot.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

fetch() {
  mkdir "$work/$1"
  curl --fail --silent --show-error --location \
    "https://github.com/apple-oss-distributions/$1/archive/refs/tags/$2.tar.gz" |
    tar -xz --strip-components=1 -C "$work/$1"
}

fetch xnu xnu-12377.41.6 &
fetch Libc Libc-1725.40.4 &
fetch Libinfo Libinfo-600 &
fetch libmalloc libmalloc-792.41.1 &
fetch libpthread libpthread-539 &
fetch libplatform libplatform-359.40.3 &
fetch AvailabilityVersions "AvailabilityVersions-$availability_version" &
wait

include=$work/include
mkdir -p "$include/os" "$work/sdk/usr/local/libexec"
for directory in \
  xnu/libkern \
  xnu/osfmk \
  xnu/bsd \
  xnu/libsyscall/wrappers \
  xnu/libsyscall/wrappers/libproc \
  xnu/libsyscall/wrappers/spawn \
  Libinfo/lookup.subproj \
  libmalloc/include \
  libpthread/include \
  libplatform/include \
  Libc/include
do
  cp -R "$work/$directory/." "$include"
done
cp "$include/pthread/pthread.h" "$include/pthread/sched.h" "$include"
cp "$work/xnu/bsd/sys/cdefs.h" "$include/sys/cdefs.h"
cp "$work/Libinfo/gen.subproj/ifaddrs.h" "$include"
cp "$work/xnu/libsyscall/mach/mach/vm_page_size.h" "$include/mach"

availability=$work/sdk/usr/local/libexec/availability.pl
source=$work/AvailabilityVersions
"$source/availability" --av_version "$availability_version" --preprocess "$source/availability" "$availability"
chmod +x "$availability"
for header in Availability.h AvailabilityInternal.h AvailabilityInternalLegacy.h AvailabilityVersions.h; do
  "$availability" --preprocess "$source/templates/$header" "$include/$header"
done
"$availability" --preprocess "$source/templates/os_availability.h" "$include/os/availability.h"
DRIVERKITROOT= bash "$include/sys/make_symbol_aliasing.sh" "$work/sdk" "$include/sys/_symbol_aliasing.h"
bash "$include/sys/make_posix_availability.sh" "$include/sys/_posix_availability.h"

find "$include" -name '*.h' -exec grep -l -E 'XNU_PLATFORM_|KERNEL|PRIVATE|DRIVERKIT|UNIFDEF_|MODULES_SUPPORTED|OPEN_SOURCE_' {} + |
  while IFS= read -r header; do
    status=0
    unifdef -DXNU_PLATFORM_MacOSX -DMODULES_SUPPORTED -D_OPEN_SOURCE_ -D__OPEN_SOURCE__ \
      -UKERNEL -UKERNEL_PRIVATE -UXNU_KERNEL_PRIVATE -UBSD_KERNEL_PRIVATE -UMACH_KERNEL_PRIVATE -UPRIVATE \
      -UDRIVERKIT -UUNIFDEF_DRIVERKIT -UUNIFDEF_POSIX_ILP32_ALLOW \
      "$header" > "$work/resolved.h" || status=$?
    [ "$status" -le 1 ] || exit "$status"
    cp "$work/resolved.h" "$header"
  done

find "$root/standard/system" "$root/strat/kv_stores" "$root/tools/strat-declarations/headers.h" -name '*.c' -o -name headers.h |
  while IFS= read -r unit; do
    "$clang" --target=arm64-apple-macos12 -nostdlibinc -isystem "$include" -x c -M -MG "$unit"
  done | tr -d '\\' | tr ' ' '\n' | sort -u > "$work/dependencies"

missing=$(grep '\.h$' "$work/dependencies" | grep -v -e '^/' -e '\.strat\.h$' || true)
if [ -n "$missing" ]; then
  echo "import.sh: Apple's releases have no" $missing >&2
  exit 1
fi
grep "^$include/" "$work/dependencies" > "$work/included"

cp "$work/xnu/APPLE_LICENSE" "$sysroot/APPLE_LICENSE"
rm -rf "$sysroot/usr/include"
while IFS= read -r header; do
  relative=${header#"$include"/}
  mkdir -p "$sysroot/usr/include/$(dirname "$relative")"
  cp "$header" "$sysroot/usr/include/$relative"
done < "$work/included"
chmod -R u=rwX,go=rX "$sysroot/usr/include"
