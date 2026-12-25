#!/bin/sh
set -eu

fail() {
  echo "package.sh: $*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage: package.sh --tag TAG --target TARGET --compiler PATH --output ARCHIVE

Stages a Strat release archive from the current checkout, exports its prebuilt
standard library archive, runs the smoketest suite against the staged compiler,
and writes the compressed tarball to ARCHIVE.
EOF
}

tag=
target=
compiler=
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
[ -d standard ] || fail "run package.sh from the repository root (standard/ not found)"
[ -d smoketest ] || fail "run package.sh from the repository root (smoketest/ not found)"

case "$target" in
  linux-*) "$(dirname "$0")/check_glibc.sh" "$compiler" ;;
esac

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/strat-package.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT
trap 'exit 1' INT TERM

package_name="strat-${tag}-${target}"
stage_dir="${work_dir}/package/${package_name}"
mkdir -p "${stage_dir}/bin" "${stage_dir}/share/strat"
cp "$compiler" "${stage_dir}/bin/strat"
chmod +x "${stage_dir}/bin/strat"

find standard -type f \( -name '*.strat' -o -name '*.c' -o -name '*.h' -o -name strat.toml \) ! -name '*.tests.strat' ! -path '*/.*' ! -path '*/_build/*' | LC_ALL=C sort | while IFS= read -r file; do
  destination="${stage_dir}/share/strat/${file}"
  mkdir -p "$(dirname "$destination")"
  cp "$file" "$destination"
done

STRAT_DATABASE="${work_dir}/code-database" \
  STRAT_STANDARD="${stage_dir}/share/strat/standard" \
  "${stage_dir}/bin/strat" check --standard --skip-proofs \
  --export-package "${stage_dir}/share/strat/standard.db"

smoketest_dir="${work_dir}/smoketest"
cp -R smoketest "$smoketest_dir"
env -u STRAT_STANDARD -u STRAT_STANDARD_ARCHIVE "${stage_dir}/bin/strat" test -C "$smoketest_dir"
env -u STRAT_STANDARD -u STRAT_STANDARD_ARCHIVE "${stage_dir}/bin/strat" run -C "$smoketest_dir"

mkdir -p "$(dirname "$output")"
tar -czf "$output" -C "${work_dir}/package" "$package_name"
