#!/bin/sh
set -eu

fail() {
  echo "publish.sh: $*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage: publish.sh --tag TAG --directory DIR --run-id ID [--repo OWNER/REPO] [--target-sha SHA]

Computes SHA256SUMS for every strat-*.tar.gz archive in DIR and publishes the
GitHub release TAG with generated release notes since the previous release.
EOF
}

tag=
directory=
run_id=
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
    --run-id)
      [ "$#" -ge 2 ] || fail "--run-id needs a release workflow run ID"
      run_id=$2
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
[ -n "$run_id" ] || fail "--run-id is required"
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

linux_archive="strat-${tag}-linux-x86_64.tar.gz"
linux_sha256=$(awk -v archive="$linux_archive" '$2 == archive { print $1 }' SHA256SUMS)
[ -n "$linux_sha256" ] || fail "missing $linux_archive"
gate_run=$(gh api -X POST "repos/$repository/actions/workflows/ci.yml/dispatches" \
  -H "X-GitHub-Api-Version: 2026-03-10" \
  -f ref=main \
  -f "inputs[release_run]=$run_id" \
  -f "inputs[tag]=$tag" \
  -f "inputs[linux_sha256]=$linux_sha256" \
  --jq .workflow_run_id)
[ -n "$gate_run" ] || fail "CI returned no workflow run ID"
echo "Running the release gate at https://github.com/$repository/actions/runs/$gate_run"
while true; do
  conclusion=$(gh api "repos/$repository/actions/runs/$gate_run" --jq '.conclusion // "pending"')
  case "$conclusion" in
    success) break ;;
    pending) sleep 10 ;;
    *) fail "the release gate ended with $conclusion" ;;
  esac
done

previous_tag=$(gh release list \
  --repo "$repository" \
  --exclude-drafts \
  --exclude-pre-releases \
  --limit 10 \
  --json tagName \
  -q "[.[].tagName | select(. != \"${tag}\")] | .[0] // \"\"")

if [ -n "$target_sha" ]; then
  set -- --target "$target_sha" "$@"
fi
if [ -n "$previous_tag" ]; then
  set -- --generate-notes --notes-start-tag "$previous_tag" "$@"
else
  set -- --notes "Strat compiler release ${tag}." "$@"
fi
gh release create "$tag" --repo "$repository" --title "$tag" "$@" SHA256SUMS
