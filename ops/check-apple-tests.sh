#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

SKIP_RUST_BUILD=0
REQUIRE_IOS_SIM=0

usage() {
  cat <<'EOF'
Usage: ops/check-apple-tests.sh [OPTIONS]

Run Apple native SwiftPM tests, macOS SingeeMacTests, and iOS SingeeIOSTests
(compile/link via build-for-testing, plus test-without-building when an iOS 27+
Simulator runtime is installed locally).

Options:
  --skip-rust-build  Reuse existing .runtime/build/SingeeCoreFFI.xcframework
  --require-ios-sim  Fail if no available iOS 27+ Simulator runtime is installed
  -h, --help         Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-rust-build)
      SKIP_RUST_BUILD=1
      shift
      ;;
    --require-ios-sim)
      REQUIRE_IOS_SIM=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'check-apple-tests: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

for tool in swift xcodegen xcodebuild xcrun python3; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    printf 'UNVERIFIED: missing required Apple test tool: %s\n' "${tool}" >&2
    if [[ "${CI:-}" == "true" ]]; then
      exit 1
    fi
    exit 2
  fi
done

printf '=== [1/5] Running SwiftPM native/apple tests ===\n'
swift test --package-path native/apple

if [[ ${SKIP_RUST_BUILD} -eq 0 || ! -d ".runtime/build/SingeeCoreFFI.xcframework" ]]; then
  printf '\n=== [2/5] Building SingeeCoreFFI.xcframework ===\n'
  bash ops/build-xcframework.sh
else
  printf '\n=== [2/5] Reusing existing .runtime/build/SingeeCoreFFI.xcframework ===\n'
fi

printf '\n=== [3/5] Generating apps/Singee/Singee.xcodeproj ===\n'
xcodegen generate --spec apps/Singee/project.yml --project apps/Singee

printf '\n=== [4/5] Running macOS SingeeMacTests ===\n'
xcodebuild test \
  -project apps/Singee/Singee.xcodeproj \
  -scheme SingeeMac \
  -destination 'platform=macOS'

printf '\n=== [5/5] Building & testing iOS SingeeIOSTests ===\n'
xcodebuild build-for-testing \
  -project apps/Singee/Singee.xcodeproj \
  -scheme SingeeIOS \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO

sim_udid="$(
  xcrun simctl list devices available -j | python3 -c '
import json, re, sys
data = json.load(sys.stdin)
best = None
for runtime, devices in data.get("devices", {}).items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m:
        continue
    major, minor = int(m.group(1)), int(m.group(2))
    if major < 27:
        continue
    for d in devices:
        if d.get("isAvailable") and "iPhone" in d.get("name", ""):
            key = (major, minor, 1 if d.get("state") == "Booted" else 0, d.get("name", ""))
            if best is None or key > best[0]:
                best = (key, d["udid"])
if best:
    print(best[1])
'
)"

if [[ -n "${sim_udid}" ]]; then
  printf 'Found available iOS 27+ iPhone simulator (%s); running SingeeIOSTests...\n' "${sim_udid}"
  xcodebuild test-without-building \
    -project apps/Singee/Singee.xcodeproj \
    -scheme SingeeIOS \
    -destination "platform=iOS Simulator,id=${sim_udid}"
else
  printf 'UNVERIFIED: no iOS 27+ Simulator runtime installed locally (SingeeIOS + SingeeIOSTests compiled & linked via build-for-testing).\n' >&2
  if [[ ${REQUIRE_IOS_SIM} -eq 1 ]]; then
    exit 1
  fi
fi

printf 'check-apple-tests: OK.\n'
