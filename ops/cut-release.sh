#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

VERSION=""
REPO="zzqDeco/singee"
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: ops/cut-release.sh --version <vX.Y.Z> [--repo <owner/repo>] [--dry-run]

Safely cuts an immutable release/vX.Y.Z branch on GitHub from verified main to
trigger .github/workflows/release.yml (macOS signed+notarized .dmg + Android
signed .apk + SHA256SUMS.txt + release-manifest.json).

Aborts before creating any branch if any required secret is missing, any version
file mismatches, or release/vX.Y.Z / tag vX.Y.Z already exists.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="$2"
      shift 2
      ;;
    --repo)
      REPO="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'cut-release: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ ! "${VERSION}" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  printf 'cut-release: --version must match vMAJOR.MINOR.PATCH (got: %s)\n' "${VERSION:-<empty>}" >&2
  exit 1
fi
PLAIN_VERSION="${VERSION#v}"

printf '=== [1/4] Verifying all 10 GitHub Actions release secrets ===\n'
bash ops/setup-release-secrets.sh --repo "${REPO}" --check

printf '\n=== [2/4] Verifying workspace versions match %s ===\n' "${PLAIN_VERSION}"
grep -Eq "^version[[:space:]]*=[[:space:]]*\"${PLAIN_VERSION}\"" Cargo.toml || {
  printf 'cut-release: Cargo.toml workspace version does not match %s\n' "${PLAIN_VERSION}" >&2
  exit 1
}
grep -Eq "MARKETING_VERSION:[[:space:]]*\"${PLAIN_VERSION}\"" apps/Singee/project.yml || {
  printf 'cut-release: apps/Singee/project.yml MARKETING_VERSION does not match %s\n' "${PLAIN_VERSION}" >&2
  exit 1
}
grep -Eq "version = \"${PLAIN_VERSION}\"" native/apple/Sources/SingeeApple/SingeeApple.swift || {
  printf 'cut-release: SingeeApple.swift version does not match %s\n' "${PLAIN_VERSION}" >&2
  exit 1
}
grep -Eq "versionName[[:space:]]*=[[:space:]]*\"${PLAIN_VERSION}\"" apps/SingeeAndroid/app/build.gradle.kts || {
  printf 'cut-release: apps/SingeeAndroid/app/build.gradle.kts versionName does not match %s\n' "${PLAIN_VERSION}" >&2
  exit 1
}
printf 'All 4 platform version files match %s.\n' "${PLAIN_VERSION}"

printf '\n=== [3/4] Checking remote main and archive immutability ===\n'
MAIN_SHA="$(gh api "repos/${REPO}/git/ref/heads/main" --jq .object.sha)"
printf 'Remote main SHA: %s\n' "${MAIN_SHA}"

if gh api "repos/${REPO}/git/ref/tags/${VERSION}" >/dev/null 2>&1; then
  printf 'cut-release: tag %s already exists (immutable archive).\n' "${VERSION}" >&2
  exit 1
fi
if gh api "repos/${REPO}/git/ref/heads/release/${VERSION}" >/dev/null 2>&1; then
  printf 'cut-release: branch release/%s already exists (immutable archive).\n' "${VERSION}" >&2
  exit 1
fi

printf '\n=== [4/4] Creating release/%s on GitHub ===\n' "${VERSION}"
if [[ ${DRY_RUN} -eq 1 ]]; then
  printf 'DRY RUN: would create refs/heads/release/%s at %s on %s.\n' "${VERSION}" "${MAIN_SHA}" "${REPO}"
  exit 0
fi

gh api --method POST "repos/${REPO}/git/refs" \
  -f "ref=refs/heads/release/${VERSION}" \
  -f "sha=${MAIN_SHA}" >/dev/null

printf 'Triggered automated Release workflow for %s!\n' "${VERSION}"
printf 'Track progress: https://github.com/%s/actions/workflows/release.yml\n' "${REPO}"
