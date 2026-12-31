#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Generate the human-review screenshot matrix (decision D15) for both macOS and iOS.
# No pixel assertions are performed; outputs PNGs plus per-screen index.html contact sheets.
#
# Usage:
#   bash ops/screenshot-matrix.sh [output-dir]
#   SINGEE_SCREENSHOT_DIR=/path/to/out bash ops/screenshot-matrix.sh

set -euo pipefail

CALLER_PWD="$(pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

RAW_OUT_DIR="${1:-${SINGEE_SCREENSHOT_DIR:-${REPO_ROOT}/.runtime/screenshots}}"
if [[ "${RAW_OUT_DIR}" != /* ]]; then
  RAW_OUT_DIR="${CALLER_PWD}/${RAW_OUT_DIR}"
fi
mkdir -p "${RAW_OUT_DIR}"
OUT_DIR="$(cd "${RAW_OUT_DIR}" && pwd)"

cd "${REPO_ROOT}"

DERIVED_DATA="${REPO_ROOT}/.runtime/DerivedData-matrix"
LOCK_DIR="/tmp/singee-xcodegen.lock"

# Serialize xcodegen across concurrent agents sharing the main checkout,
# with stale-PID recovery and a bounded wait timeout.
echo "[screenshot-matrix] Generating Xcode project..."
LOCK_PID_FILE="${LOCK_DIR}/pid"
LOCK_WAIT_SECS=0
LOCK_TIMEOUT_SECS=120
until mkdir "${LOCK_DIR}" 2>/dev/null; do
  if [[ -f "${LOCK_PID_FILE}" ]]; then
    HOLDER_PID="$(cat "${LOCK_PID_FILE}" 2>/dev/null || true)"
    if [[ -n "${HOLDER_PID}" ]] && ! kill -0 "${HOLDER_PID}" 2>/dev/null; then
      echo "[screenshot-matrix] Reclaiming stale xcodegen lock from dead PID ${HOLDER_PID}..."
      rm -rf "${LOCK_DIR}"
      continue
    fi
  fi
  if (( LOCK_WAIT_SECS >= LOCK_TIMEOUT_SECS )); then
    echo "[screenshot-matrix] Timed out after ${LOCK_TIMEOUT_SECS}s waiting for ${LOCK_DIR}; reclaiming lock..." >&2
    rm -rf "${LOCK_DIR}"
    continue
  fi
  sleep 2
  LOCK_WAIT_SECS=$((LOCK_WAIT_SECS + 2))
done
echo "$$" > "${LOCK_PID_FILE}"
cleanup_lock() {
  rm -rf "${LOCK_DIR}" 2>/dev/null || true
}
trap cleanup_lock EXIT
make xcodeproj
cleanup_lock
trap - EXIT

# Pick an available iPhone simulator (prefer booted).
SIM_UDID="$(python3 - <<'PY'
import json
import subprocess
import sys

raw = subprocess.check_output(
    ["xcrun", "simctl", "list", "devices", "available", "-j"],
    text=True,
)
data = json.loads(raw)
booted = []
shutdown = []
for runtime, devices in sorted(data.get("devices", {}).items(), reverse=True):
    if "iOS" not in runtime:
        continue
    for dev in devices:
        if not dev.get("isAvailable", False):
            continue
        name = dev.get("name", "")
        if "iPhone" not in name:
            continue
        if dev.get("state") == "Booted":
            booted.append((dev["udid"], name))
        else:
            shutdown.append((dev["udid"], name))

if booted:
    print(booted[0][0])
elif shutdown:
    print(shutdown[0][0])
else:
    sys.stderr.write("No available iPhone simulator found.\n")
    sys.exit(1)
PY
)"

SIM_STATE="$(xcrun simctl list devices available | grep "${SIM_UDID}" || true)"
if [[ "${SIM_STATE}" != *"(Booted)"* ]]; then
  echo "[screenshot-matrix] Booting simulator ${SIM_UDID}..."
  xcrun simctl boot "${SIM_UDID}" >/dev/null 2>&1 || true
fi

echo "[screenshot-matrix] Using iOS simulator UDID: ${SIM_UDID}"
echo "[screenshot-matrix] Output directory: ${OUT_DIR}"

echo "[screenshot-matrix] Running macOS screenshot matrix..."
SINGEE_SCREENSHOTS=1 \
TEST_RUNNER_SINGEE_SCREENSHOTS=1 \
SINGEE_SCREENSHOT_DIR="${OUT_DIR}" \
TEST_RUNNER_SINGEE_SCREENSHOT_DIR="${OUT_DIR}" \
xcodebuild \
  -project apps/Singee/Singee.xcodeproj \
  -scheme SingeeMac \
  -configuration Debug \
  -sdk macosx \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "${DERIVED_DATA}" \
  -jobs 3 \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:SingeeMacTests/SingeeMacScreenshotMatrixTests \
  test

echo "[screenshot-matrix] Running iOS screenshot matrix..."
SINGEE_SCREENSHOTS=1 \
TEST_RUNNER_SINGEE_SCREENSHOTS=1 \
SINGEE_SCREENSHOT_DIR="${OUT_DIR}" \
TEST_RUNNER_SINGEE_SCREENSHOT_DIR="${OUT_DIR}" \
xcodebuild \
  -project apps/Singee/Singee.xcodeproj \
  -scheme SingeeIOS \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination "platform=iOS Simulator,id=${SIM_UDID}" \
  -derivedDataPath "${DERIVED_DATA}" \
  -jobs 3 \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:SingeeIOSTests/SingeeIOSScreenshotMatrixTests \
  test

MAC_COUNT="$(find "${OUT_DIR}/macos" -maxdepth 1 -name '*.png' 2>/dev/null | wc -l | tr -d ' ')"
IOS_COUNT="$(find "${OUT_DIR}/ios" -maxdepth 1 -name '*.png' 2>/dev/null | wc -l | tr -d ' ')"

echo "[screenshot-matrix] Done."
echo "[screenshot-matrix] macOS PNGs: ${MAC_COUNT} (${OUT_DIR}/macos)"
echo "[screenshot-matrix] iOS PNGs:   ${IOS_COUNT} (${OUT_DIR}/ios)"
echo "[screenshot-matrix] Output dir: ${OUT_DIR}"
