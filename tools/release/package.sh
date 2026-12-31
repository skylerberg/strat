#!/bin/sh
set -eu

fail() {
  echo "package.sh: $*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage: package.sh --tag TAG --target TARGET --compiler PATH [--host-compiler PATH] --output ARCHIVE

Stages a Strat release archive from the current checkout, exports its prebuilt
standard library archive, runs the smoketest suite against the staged compiler,
and writes the compressed tarball to ARCHIVE.

  --host-compiler PATH  Export the library and run the smoketest with this
                        compiler, which was built from the same checkout, when
                        the target's compiler does not run on this system.
EOF
}

tag=
target=
compiler=
host_compiler=
output=

while [ "$#" -gt 0 ]; do
  case "$1" in
    --tag)
      [ "$#" -ge 2 ] || fail "--tag needs a release tag"
      tag=$2
      shift 2
      ;;
    --target)
      [ "$#" -ge 2 ] || fail "--target needs a target triple"
      target=$2
      shift 2
      ;;
    --compiler)
      [ "$#" -ge 2 ] || fail "--compiler needs a path to the built compiler"
      compiler=$2
      shift 2
      ;;
    --host-compiler)
      [ "$#" -ge 2 ] || fail "--host-compiler needs a path to a compiler that runs on this system"
      host_compiler=$2
      shift 2
      ;;
    --output)
      [ "$#" -ge 2 ] || fail "--output needs an archive path"
      output=$2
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

[ -n "$tag" ] || fail "--tag is required"
[ -n "$target" ] || fail "--target is required"
[ -n "$compiler" ] || fail "--compiler is required"
[ -n "$output" ] || fail "--output is required"
[ -x "$compiler" ] || fail "compiler is not executable: $compiler"
host_compiler=${host_compiler:-$compiler}
[ -x "$host_compiler" ] || fail "compiler is not executable: $host_compiler"
[ -d standard ] || fail "run package.sh from the repository root (standard/ not found)"
[ -d smoketest ] || fail "run package.sh from the repository root (smoketest/ not found)"

case "$target" in
  linux-x86_64 | linux-arm64) "$(dirname "$0")/check_glibc.sh" "$compiler" ;;
esac

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/strat-package.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT
trap 'exit 1' INT TERM

package_name="strat-${tag}-${target}"
stage_dir="${work_dir}/package/${package_name}"
mkdir -p "${stage_dir}/bin" "${stage_dir}/share/strat"
cp "$host_compiler" "${stage_dir}/bin/strat"
chmod +x "${stage_dir}/bin/strat"

find standard -type f \( -name '*.strat' -o -name '*.c' -o -name '*.h' -o -path 'standard/system/browser/*.js' -o -path 'standard/system/browser/*.ts' -o -path 'standard/system/browser/services.txt' -o -name strat.toml \) ! -name '*.tests.strat' ! -path '*/.*' ! -path '*/_build/*' | LC_ALL=C sort | while IFS= read -r file; do
  destination="${stage_dir}/share/strat/${file}"
  mkdir -p "$(dirname "$destination")"
  cp "$file" "$destination"
done

if [ "$target" = macos-arm64 ] && [ "$(uname -s)" = Linux ]; then
  cp /usr/include/sqlite3.h "$work_dir/"
  export STRAT_CFLAGS="-isysroot $PWD/tools/macos-sysroot -I$work_dir"
fi

STRAT_DATABASE="${work_dir}/code-database" \
  "${stage_dir}/bin/strat" check -C "${stage_dir}/share/strat/standard" --skip-proofs --target "$target" \
  --export-package "${stage_dir}/share/strat/standard.db"

smoketest_dir="${work_dir}/smoketest"
cp -R smoketest "$smoketest_dir"
export STRAT_CC=/nonexistent
unset STRAT_CFLAGS
if [ "$host_compiler" = "$compiler" ]; then
  "${stage_dir}/bin/strat" test -C "$smoketest_dir"
  "${stage_dir}/bin/strat" run -C "$smoketest_dir"
else
  "${stage_dir}/bin/strat" test -C "$smoketest_dir" --target "$target" -o "$work_dir/tests"
  "${stage_dir}/bin/strat" build -C "$smoketest_dir" --target "$target" -o "$work_dir/smoketest-program"
fi
if [ "${target%%-*}" = windows ]; then
  rm "${stage_dir}/bin/strat"
  cp "$compiler" "${stage_dir}/bin/strat.exe"
else
  cp "$compiler" "${stage_dir}/bin/strat"
fi

mkdir -p "$(dirname "$output")"
tar -czf "$output" -C "${work_dir}/package" "$package_name"
