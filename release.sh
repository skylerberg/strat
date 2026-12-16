#!/bin/sh
set -eu

repository=skylerberg/strat
root=$(cd "$(dirname "$0")" && pwd)
prefix=${STRAT_HOME:-${HOME:?set HOME or STRAT_HOME}/.strat}

fail() {
  echo "release.sh: $*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage: release.sh TAG [--run-id ID] [--prove] [--no-install] [--allow-dirty]

Builds and packages the macos-arm64 release archive locally on this machine,
retrieves the linux-x86_64 archive from GitHub Actions, publishes the GitHub
release TAG, and installs it locally.

When TAG does not exist on origin yet, dispatches release.yml with
skip_macos=true so GitHub builds and proves linux-x86_64 without waiting on a
macOS runner. When TAG already exists on origin (for example after a stalled
macOS runner), reuses that tag's release.yml run and cancels the stalled run
once the Linux archive is downloaded.

  --run-id ID     Use this specific release.yml workflow run for linux-x86_64.
  --prove         Run proofs during the local macOS build (default skips proofs
                  because the GitHub linux-x86_64 job proves the same commit).
  --no-install    Do not run install.sh after publishing the release.
  --allow-dirty   Allow uncommitted changes in the checkout.
EOF
}

tag=
run_id=
prove_local=0
install_after=1
allow_dirty=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --run-id)
      [ "$#" -ge 2 ] || fail "--run-id needs a workflow run ID"
      run_id=$2
      shift 2
      ;;
    --prove)
      prove_local=1
      shift
      ;;
    --no-install)
      install_after=0
      shift
      ;;
    --allow-dirty)
      allow_dirty=1
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      usage >&2
      fail "unknown option $1"
      ;;
    *)
      [ -z "$tag" ] || fail "unexpected extra argument $1"
      tag=$1
      shift
      ;;
  esac
done

[ -n "$tag" ] || {
  usage >&2
  fail "TAG is required (for example v0.0.49)"
}
case "$tag" in
  v*) ;;
  *) fail "release tag must start with 'v', got $tag" ;;
esac

operating_system=$(uname -s)
architecture=$(uname -m)
if [ "$operating_system:$architecture" = Darwin:x86_64 ] &&
  [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || true)" = 1 ]; then
  architecture=arm64
fi
[ "$operating_system:$architecture" = Darwin:arm64 ] ||
  fail "release.sh builds macos-arm64 locally and must run on Apple Silicon macOS (found $operating_system:$architecture)"

command -v gh >/dev/null 2>&1 || fail "gh is required"
command -v git >/dev/null 2>&1 || fail "git is required"
command -v xcrun >/dev/null 2>&1 || fail "xcrun is required"
command -v tar >/dev/null 2>&1 || fail "tar is required"

bootstrap_strat="${prefix}/bin/strat"
bootstrap_standard="${prefix}/share/strat/standard"
bootstrap_archive="${prefix}/share/strat/standard.sqlite"
[ -x "$bootstrap_strat" ] || fail "bootstrap compiler not found at $bootstrap_strat; run ./install.sh first"
[ -d "$bootstrap_standard" ] || fail "bootstrap standard library not found at $bootstrap_standard"

cd "$root"

if [ "$allow_dirty" -eq 0 ] && [ -n "$(git status --porcelain)" ]; then
  fail "working tree has uncommitted changes (commit/stash or pass --allow-dirty)"
fi

if gh release view "$tag" --repo "$repository" >/dev/null 2>&1; then
  fail "release $tag is already published on $repository"
fi

head_sha=$(git rev-parse HEAD)
remote_tag_sha=$(git ls-remote --tags origin "refs/tags/${tag}^{}" "refs/tags/${tag}" | tail -n 1 | awk '{ print $1 }')
target_sha=
should_cancel_run=0

find_release_run() {
  gh run list \
    --repo "$repository" \
    --workflow release.yml \
    --limit 20 \
    --json databaseId,headBranch,displayTitle,headSha,status \
    -q ".[] | select((.headBranch == \"${tag}\" or .displayTitle == \"Release: ${tag}\") and (.headSha == \"${head_sha}\")) | .databaseId" | head -n 1
}

if [ -n "$run_id" ]; then
  should_cancel_run=1
  if [ -z "$remote_tag_sha" ]; then
    target_sha=$head_sha
  fi
elif [ -n "$remote_tag_sha" ]; then
  [ "$remote_tag_sha" = "$head_sha" ] ||
    fail "origin tag $tag points to $remote_tag_sha, but HEAD is $head_sha"
  run_id=$(find_release_run)
  [ -n "$run_id" ] || fail "no release.yml workflow run found for tag $tag at $head_sha; pass --run-id"
  should_cancel_run=1
  echo "Reusing existing release.yml run ${run_id} for ${tag}"
else
  remote_main_sha=$(git ls-remote --heads origin main | awk '{ print $1 }')
  [ "$remote_main_sha" = "$head_sha" ] ||
    fail "HEAD ($head_sha) does not match origin/main ($remote_main_sha); push main before cutting $tag"
  target_sha=$head_sha
  echo "Dispatching linux-x86_64 build in release.yml for ${tag} (skip_macos=true)"
  gh workflow run release.yml \
    --repo "$repository" \
    --ref main \
    -f "tag=${tag}" \
    -f skip_macos=true
  attempts=0
  while [ "$attempts" -lt 30 ]; do
    run_id=$(find_release_run)
    if [ -n "$run_id" ]; then
      break
    fi
    attempts=$((attempts + 1))
    sleep 2
  done
  [ -n "$run_id" ] || fail "timed out waiting for dispatched release.yml run for $tag"
  echo "Tracking release.yml run ${run_id} for linux-x86_64"
fi

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/strat-release-${tag}.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT
trap 'exit 1' INT TERM
mkdir -p "${work_dir}/release"

STRAT_CC=$(xcrun --find clang)
STRAT_CFLAGS="-isysroot $(xcrun --show-sdk-path)"
export STRAT_CC STRAT_CFLAGS

echo "Building macos-arm64 compiler locally with ${bootstrap_strat}"
if [ "$prove_local" -eq 1 ]; then
  STRAT_STANDARD="$bootstrap_standard" \
    STRAT_STANDARD_ARCHIVE="$bootstrap_archive" \
    "$bootstrap_strat" build -C strat/driver -o "${work_dir}/strat"
else
  STRAT_STANDARD="$bootstrap_standard" \
    STRAT_STANDARD_ARCHIVE="$bootstrap_archive" \
    "$bootstrap_strat" build --skip-proofs -C strat/driver -o "${work_dir}/strat"
fi

echo "Packaging and smoketesting strat-${tag}-macos-arm64.tar.gz"
"${root}/tools/release/package.sh" \
  --tag "$tag" \
  --target macos-arm64 \
  --compiler "${work_dir}/strat" \
  --output "${work_dir}/release/strat-${tag}-macos-arm64.tar.gz"

echo "Waiting for build (linux-x86_64, ubuntu-latest) in run ${run_id}"
while true; do
  linux_state=$(gh run view "$run_id" \
    --repo "$repository" \
    --json jobs \
    -q '.jobs[] | select(.name == "build (linux-x86_64, ubuntu-latest)") | "\(.status) \(.conclusion)"' | head -n 1)
  linux_status=$(printf '%s' "$linux_state" | awk '{ print $1 }')
  linux_conclusion=$(printf '%s' "$linux_state" | awk '{ print $2 }')
  if [ "$linux_status" = completed ]; then
    if [ "$linux_conclusion" != success ]; then
      fail "linux-x86_64 job in run ${run_id} finished with conclusion: ${linux_conclusion}"
    fi
    break
  fi
  sleep 5
done

echo "Downloading strat-linux-x86_64 artifact from run ${run_id}"
gh run download "$run_id" \
  --repo "$repository" \
  -n strat-linux-x86_64 \
  -D "${work_dir}/release"

[ -f "${work_dir}/release/strat-${tag}-linux-x86_64.tar.gz" ] ||
  fail "downloaded artifact did not contain strat-${tag}-linux-x86_64.tar.gz"

if [ "$should_cancel_run" -eq 1 ]; then
  run_status=$(gh run view "$run_id" --repo "$repository" --json status -q .status)
  if [ "$run_status" != completed ]; then
    echo "Cancelling stalled release.yml run ${run_id}"
    gh run cancel "$run_id" --repo "$repository" || true
  fi
fi

echo "Publishing GitHub release ${tag}"
if [ -n "$target_sha" ]; then
  "${root}/tools/release/publish.sh" \
    --tag "$tag" \
    --directory "${work_dir}/release" \
    --repo "$repository" \
    --target-sha "$target_sha"
else
  "${root}/tools/release/publish.sh" \
    --tag "$tag" \
    --directory "${work_dir}/release" \
    --repo "$repository"
fi

git fetch --tags origin >/dev/null 2>&1 || true

if [ "$install_after" -eq 1 ]; then
  echo "Installing Strat ${tag} locally"
  "${root}/install.sh" --version "$tag"
fi
