#!/bin/sh
set -eu

fail() {
  echo "publish.sh: $*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage: publish.sh --tag TAG --directory DIR [--repo OWNER/REPO] [--target-sha SHA]

Computes SHA256SUMS for every strat-*.tar.gz archive in DIR and publishes the
GitHub release TAG with generated release notes since the previous release.
EOF
}

tag=
directory=
repository=skylerberg/strat
target_sha=

while [ "$#" -gt 0 ]; do
  case "$1" in
    --tag)
      [ "$#" -ge 2 ] || fail "--tag needs a release tag"
      tag=$2
      shift 2
      ;;
    --directory)
      [ "$#" -ge 2 ] || fail "--directory needs a directory path"
      directory=$2
      shift 2
      ;;
    --repo)
      [ "$#" -ge 2 ] || fail "--repo needs an OWNER/REPO value"
      repository=$2
      shift 2
      ;;
    --target-sha)
      [ "$#" -ge 2 ] || fail "--target-sha needs a commit SHA"
      target_sha=$2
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
[ -n "$directory" ] || fail "--directory is required"
[ -d "$directory" ] || fail "archive directory does not exist: $directory"
command -v gh >/dev/null 2>&1 || fail "gh is required to publish a release"

cd "$directory"
set -- strat-*.tar.gz
[ -f "$1" ] || fail "no strat-*.tar.gz archives found in $directory"

if command -v sha256sum >/dev/null 2>&1; then
  LC_ALL=C sha256sum "$@" > SHA256SUMS
elif command -v shasum >/dev/null 2>&1; then
  LC_ALL=C shasum -a 256 "$@" > SHA256SUMS
else
  fail "sha256sum or shasum is required to compute SHA256SUMS"
fi
cat SHA256SUMS

previous_tag=$(gh release list \
  --repo "$repository" \
  --exclude-drafts \
  --exclude-pre-releases \
  --limit 10 \
  --json tagName \
  -q "[.[].tagName | select(. != \"${tag}\")] | .[0] // \"\"")

if [ -n "$previous_tag" ] && [ -n "$target_sha" ]; then
  gh release create "$tag" \
    --repo "$repository" \
    --title "$tag" \
    --target "$target_sha" \
    --generate-notes \
    --notes-start-tag "$previous_tag" \
    "$@" SHA256SUMS
elif [ -n "$previous_tag" ]; then
  gh release create "$tag" \
    --repo "$repository" \
    --title "$tag" \
    --generate-notes \
    --notes-start-tag "$previous_tag" \
    "$@" SHA256SUMS
elif [ -n "$target_sha" ]; then
  gh release create "$tag" \
    --repo "$repository" \
    --title "$tag" \
    --target "$target_sha" \
    --notes "Strat compiler release ${tag}." \
    "$@" SHA256SUMS
else
  gh release create "$tag" \
    --repo "$repository" \
    --title "$tag" \
    --notes "Strat compiler release ${tag}." \
    "$@" SHA256SUMS
fi
