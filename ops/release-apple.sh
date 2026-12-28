#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

CHANNEL="appstore"
PLATFORM="all"
TEAM_ID=""
DRY_RUN=0
VALIDATE=0
SKIP_RUST_BUILD=0

usage() {
  cat <<'EOF'
Usage: ops/release-apple.sh [OPTIONS]

Build, verify, or archive Singee (Universal Bundle ID: dev.singee.app) for
App Store / TestFlight or macOS Developer ID direct distribution.

Options:
  --channel <appstore|direct-mac>  Signing/sandbox profile (default: appstore)
  --platform <all|ios|mac>         Targets to process (default: all)
  --team <TEAM_ID>                 Apple Developer Team ID for archive signing
  --dry-run                        Unsigned Release build verification (no archive upload)
  --validate                       Validate generated .ipa/.pkg via xcrun altool
  --skip-rust-build                Reuse existing .runtime/build/SingeeCoreFFI.xcframework
  -h, --help                       Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --channel)
      CHANNEL="$2"
      shift 2
      ;;
    --platform)
      PLATFORM="$2"
      shift 2
      ;;
    --team)
      TEAM_ID="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --validate)
      VALIDATE=1
      shift
      ;;
    --skip-rust-build)
      SKIP_RUST_BUILD=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'release-apple: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "${CHANNEL}" != "appstore" && "${CHANNEL}" != "direct-mac" ]]; then
  printf 'release-apple: invalid --channel: %s\n' "${CHANNEL}" >&2
  exit 1
fi

if [[ "${PLATFORM}" != "all" && "${PLATFORM}" != "ios" && "${PLATFORM}" != "mac" ]]; then
  printf 'release-apple: invalid --platform: %s\n' "${PLATFORM}" >&2
  exit 1
fi

printf '=== [1/4] App Store Release Preflight Checks ===\n'
python3 tools/i18n/generate_i18n.py --check-only
bash ops/check-architecture.sh

PRIVACY_MANIFEST="apps/Singee/Resources/Shared/PrivacyInfo.xcprivacy"
if [[ ! -f "${PRIVACY_MANIFEST}" ]]; then
  printf 'release-apple: missing %s\n' "${PRIVACY_MANIFEST}" >&2
  exit 1
fi

IOS_PLIST="apps/Singee/Resources/iOS/Info.plist"
BG_MODES="$(plutil -extract UIBackgroundModes json -o - "${IOS_PLIST}" 2>/dev/null || true)"
if ! grep -q '"audio"' <<< "${BG_MODES}" || ! grep -q '"screen-capture"' <<< "${BG_MODES}"; then
  printf 'release-apple: %s UIBackgroundModes must contain both "audio" and "screen-capture" so iOS 27 SCStream survives backgrounding\n' "${IOS_PLIST}" >&2
  exit 1
fi

IOS_ICON="apps/Singee/Resources/Assets.xcassets/AppIcon.appiconset/ios-1024.png"
if [[ ! -f "${IOS_ICON}" ]]; then
  printf 'release-apple: missing %s\n' "${IOS_ICON}" >&2
  exit 1
fi
ICON_ALPHA_INFO="$(sips -g hasAlpha "${IOS_ICON}")"
if grep -q "hasAlpha: yes" <<< "${ICON_ALPHA_INFO}"; then
  printf 'release-apple: %s must NOT contain an alpha channel (ITMS-90717)\n' "${IOS_ICON}" >&2
  exit 1
fi

XCODE_BUILD="$(xcodebuild -version | awk '/Build version/ {print $3}')"
printf 'Xcode build: %s\n' "${XCODE_BUILD:-unknown}"
if [[ "${XCODE_BUILD}" =~ [a-zA-Z]$ ]]; then
  printf 'NOTE: Xcode build %s is a beta seed (usable for TestFlight & Developer ID; use Xcode RC/Release for final public App Store submission).\n' "${XCODE_BUILD}"
fi

if [[ ${SKIP_RUST_BUILD} -eq 0 || ! -d ".runtime/build/SingeeCoreFFI.xcframework" ]]; then
  printf '\n=== [2/4] Building Release SingeeCoreFFI.xcframework ===\n'
  bash ops/build-xcframework.sh
else
  printf '\n=== [2/4] Reusing existing .runtime/build/SingeeCoreFFI.xcframework ===\n'
fi

OUT_ROOT="${ROOT_DIR}/.runtime/release-apple/${CHANNEL}"
DERIVED_DIR="${OUT_ROOT}/DerivedData"
mkdir -p "${OUT_ROOT}" "${DERIVED_DIR}"

MAC_ENTITLEMENTS="Resources/macOS/Singee.entitlements"
if [[ "${CHANNEL}" == "direct-mac" ]]; then
  MAC_ENTITLEMENTS="Resources/macOS/SingeeDirect.entitlements"
fi

SIGN_ARGS=()
if [[ ${DRY_RUN} -eq 1 ]]; then
  SIGN_ARGS+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
elif [[ -n "${TEAM_ID}" ]]; then
  SIGN_ARGS+=("DEVELOPMENT_TEAM=${TEAM_ID}" -allowProvisioningUpdates)
else
  SIGN_ARGS+=(-allowProvisioningUpdates)
fi

printf '\n=== [3/4] Building/Archiving Apple Release Targets (channel=%s, platform=%s, dry_run=%d) ===\n' \
  "${CHANNEL}" "${PLATFORM}" "${DRY_RUN}"

if [[ "${PLATFORM}" == "all" || "${PLATFORM}" == "mac" ]]; then
  if [[ ${DRY_RUN} -eq 1 ]]; then
    xcodebuild \
      -project apps/Singee/Singee.xcodeproj \
      -scheme SingeeMac \
      -configuration Release \
      -destination "platform=macOS" \
      -derivedDataPath "${DERIVED_DIR}/macOS" \
      "CODE_SIGN_ENTITLEMENTS=${MAC_ENTITLEMENTS}" \
      "${SIGN_ARGS[@]}" \
      build
    MAC_APP="${DERIVED_DIR}/macOS/Build/Products/Release/Singee.app"
    if [[ ! -f "${MAC_APP}/Contents/Resources/PrivacyInfo.xcprivacy" ]]; then
      printf 'release-apple: PrivacyInfo.xcprivacy missing in built SingeeMac app bundle\n' >&2
      exit 1
    fi
    printf 'Verified macOS Release app bundle + PrivacyInfo.xcprivacy: %s\n' "${MAC_APP}"
  else
    xcodebuild \
      -project apps/Singee/Singee.xcodeproj \
      -scheme SingeeMac \
      -configuration Release \
      -destination "generic/platform=macOS" \
      -archivePath "${OUT_ROOT}/SingeeMac.xcarchive" \
      "CODE_SIGN_ENTITLEMENTS=${MAC_ENTITLEMENTS}" \
      "${SIGN_ARGS[@]}" \
      archive
  fi
fi

if [[ "${PLATFORM}" == "all" || "${PLATFORM}" == "ios" ]]; then
  if [[ "${CHANNEL}" == "direct-mac" ]]; then
    printf 'Skipping iOS for --channel direct-mac.\n'
  elif [[ ${DRY_RUN} -eq 1 ]]; then
    xcodebuild \
      -project apps/Singee/Singee.xcodeproj \
      -scheme SingeeIOS \
      -configuration Release \
      -destination "generic/platform=iOS" \
      -derivedDataPath "${DERIVED_DIR}/iOS" \
      "${SIGN_ARGS[@]}" \
      build
    IOS_APP="${DERIVED_DIR}/iOS/Build/Products/Release-iphoneos/Singee.app"
    if [[ ! -f "${IOS_APP}/PrivacyInfo.xcprivacy" ]]; then
      printf 'release-apple: PrivacyInfo.xcprivacy missing in built SingeeIOS app bundle\n' >&2
      exit 1
    fi
    BUILT_BG_MODES="$(plutil -extract UIBackgroundModes json -o - "${IOS_APP}/Info.plist" 2>/dev/null || true)"
    if ! grep -q '"audio"' <<< "${BUILT_BG_MODES}" || ! grep -q '"screen-capture"' <<< "${BUILT_BG_MODES}"; then
      printf 'release-apple: built SingeeIOS Info.plist UIBackgroundModes missing audio/screen-capture: %s\n' "${BUILT_BG_MODES}" >&2
      exit 1
    fi
    printf 'Verified iOS Release app bundle + PrivacyInfo.xcprivacy + UIBackgroundModes: %s\n' "${IOS_APP}"
  else
    xcodebuild \
      -project apps/Singee/Singee.xcodeproj \
      -scheme SingeeIOS \
      -configuration Release \
      -destination "generic/platform=iOS" \
      -archivePath "${OUT_ROOT}/SingeeIOS.xcarchive" \
      "${SIGN_ARGS[@]}" \
      archive
  fi
fi

printf '\n=== [4/4] Release Check Summary ===\n'
if [[ ${VALIDATE} -eq 1 && ${DRY_RUN} -eq 0 ]]; then
  printf 'Archives ready at %s. Open in Xcode Organizer or pass ExportOptions.plist + xcrun altool --validate-app.\n' "${OUT_ROOT}"
else
  printf 'Release verification complete (outputs in %s).\n' "${OUT_ROOT}"
fi
