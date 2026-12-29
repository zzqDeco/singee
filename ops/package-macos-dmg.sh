#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

VERSION=""
OUT_DIR="${ROOT_DIR}/.runtime/release-dist/macos"
TEAM_ID="${APPLE_TEAM_ID:-}"
IDENTITY="Developer ID Application"
KEYCHAIN_PATH=""
NOTARIZE=0
SKIP_RUST_BUILD=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: ops/package-macos-dmg.sh --version <vX.Y.Z> [OPTIONS]

Build, Developer-ID sign, package into a compressed UDZO .dmg, and optionally
notarize + staple Singee for macOS direct distribution.

Options:
  --version <vX.Y.Z>     Semantic release tag (required, e.g. v0.5.0)
  --out-dir <DIR>        Output directory (default: .runtime/release-dist/macos)
  --team <TEAM_ID>       Apple Developer Team ID (or env APPLE_TEAM_ID)
  --identity <IDENTITY>  Codesign identity (default: "Developer ID Application")
  --keychain <PATH>      Optional keychain path containing the Developer ID cert
  --notarize             Submit .dmg to xcrun notarytool (--wait) and staple
  --skip-rust-build      Reuse existing .runtime/build/SingeeCoreFFI.xcframework
  --dry-run              Build unsigned Release app + unsigned .dmg (no signing)
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="$2"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="$2"
      shift 2
      ;;
    --team)
      TEAM_ID="$2"
      shift 2
      ;;
    --identity)
      IDENTITY="$2"
      shift 2
      ;;
    --keychain)
      KEYCHAIN_PATH="$2"
      shift 2
      ;;
    --notarize)
      NOTARIZE=1
      shift
      ;;
    --skip-rust-build)
      SKIP_RUST_BUILD=1
      shift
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
      printf 'package-macos-dmg: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ ! "${VERSION}" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  printf 'package-macos-dmg: --version must match vMAJOR.MINOR.PATCH (got: %s)\n' "${VERSION:-<empty>}" >&2
  exit 1
fi
PLAIN_VERSION="${VERSION#v}"

if [[ ${DRY_RUN} -eq 1 && ${NOTARIZE} -eq 1 ]]; then
  printf 'package-macos-dmg: --notarize cannot be combined with --dry-run\n' >&2
  exit 1
fi

if [[ ${DRY_RUN} -eq 0 && -z "${TEAM_ID}" ]]; then
  printf 'package-macos-dmg: --team <TEAM_ID> (or APPLE_TEAM_ID) is required unless --dry-run is set\n' >&2
  exit 1
fi

printf '=== [1/5] macOS Direct Release Preflight (%s) ===\n' "${VERSION}"
if ! grep -Eq "MARKETING_VERSION:[[:space:]]*\"${PLAIN_VERSION}\"" apps/Singee/project.yml; then
  printf 'package-macos-dmg: apps/Singee/project.yml MARKETING_VERSION does not match %s\n' "${PLAIN_VERSION}" >&2
  exit 1
fi

python3 tools/i18n/generate_i18n.py --check-only

PRIVACY_MANIFEST="apps/Singee/Resources/Shared/PrivacyInfo.xcprivacy"
DIRECT_ENTITLEMENTS="apps/Singee/Resources/macOS/SingeeDirect.entitlements"
for req_file in "${PRIVACY_MANIFEST}" "${DIRECT_ENTITLEMENTS}"; do
  if [[ ! -f "${req_file}" ]]; then
    printf 'package-macos-dmg: missing required file: %s\n' "${req_file}" >&2
    exit 1
  fi
done

if [[ ${SKIP_RUST_BUILD} -eq 0 || ! -d ".runtime/build/SingeeCoreFFI.xcframework" ]]; then
  printf '\n=== [2/5] Building Release SingeeCoreFFI.xcframework ===\n'
  bash ops/build-xcframework.sh
else
  printf '\n=== [2/5] Reusing existing .runtime/build/SingeeCoreFFI.xcframework ===\n'
fi

xcodegen generate --spec apps/Singee/project.yml

WORK_ROOT="${ROOT_DIR}/.runtime/package-macos-dmg/${VERSION}"
DERIVED_DIR="${WORK_ROOT}/DerivedData"
STAGE_DIR="${WORK_ROOT}/dmg-stage"
rm -rf "${WORK_ROOT}"
mkdir -p "${DERIVED_DIR}" "${STAGE_DIR}" "${OUT_DIR}"

printf '\n=== [3/5] Building Release SingeeMac (dry_run=%d) ===\n' "${DRY_RUN}"
CODESIGN_KEYCHAIN_ARGS=()
if [[ ${DRY_RUN} -eq 0 && -n "${KEYCHAIN_PATH}" ]]; then
  CODESIGN_KEYCHAIN_ARGS+=(--keychain "${KEYCHAIN_PATH}")
fi

# Build unsigned first so Xcode does not leak app-level CODE_SIGN_ENTITLEMENTS into
# SwiftPM resource bundle sub-targets (e.g. SingeeApple_SingeeAssets), then sign
# inner bundles and Singee.app bottom-up with Hardened Runtime + secure timestamp.
xcodebuild \
  -project apps/Singee/Singee.xcodeproj \
  -scheme SingeeMac \
  -configuration Release \
  -sdk macosx \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "${DERIVED_DIR}" \
  ENABLE_HARDENED_RUNTIME=YES \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build

MAC_APP="${DERIVED_DIR}/Build/Products/Release/Singee.app"
if [[ ! -d "${MAC_APP}" ]]; then
  printf 'package-macos-dmg: built app bundle not found at %s\n' "${MAC_APP}" >&2
  exit 1
fi
if [[ ! -f "${MAC_APP}/Contents/Resources/PrivacyInfo.xcprivacy" ]]; then
  printf 'package-macos-dmg: PrivacyInfo.xcprivacy missing inside %s\n' "${MAC_APP}" >&2
  exit 1
fi

if [[ ${DRY_RUN} -eq 0 ]]; then
  SIGN_IDENTITY="${IDENTITY}"
  if [[ "${SIGN_IDENTITY}" == "Developer ID Application" ]]; then
    FIND_ID_ARGS=()
    if [[ -n "${KEYCHAIN_PATH}" ]]; then
      FIND_ID_ARGS+=("${KEYCHAIN_PATH}")
    fi
    RESOLVED_ID="$(security find-identity -v -p codesigning ${FIND_ID_ARGS[@]+"${FIND_ID_ARGS[@]}"} 2>/dev/null \
      | awk -F'"' -v team="(${TEAM_ID})" '/Developer ID Application/ && index($2, team) > 0 {print $2; exit}')"
    if [[ -n "${RESOLVED_ID}" ]]; then
      SIGN_IDENTITY="${RESOLVED_ID}"
    fi
  fi
  printf 'Signing Singee.app with identity: %s\n' "${SIGN_IDENTITY}"

  # Sign any nested dylibs/frameworks/bundles inside Contents first.
  while IFS= read -r -d '' nested_item; do
    codesign --force --options runtime --timestamp ${CODESIGN_KEYCHAIN_ARGS[@]+"${CODESIGN_KEYCHAIN_ARGS[@]}"} \
      --sign "${SIGN_IDENTITY}" "${nested_item}"
  done < <(find "${MAC_APP}/Contents" -depth \( -name '*.dylib' -o -name '*.framework' -o -name '*.xpc' -o -name '*.appex' \) -print0)

  codesign --force --options runtime --timestamp ${CODESIGN_KEYCHAIN_ARGS[@]+"${CODESIGN_KEYCHAIN_ARGS[@]}"} \
    --entitlements "${ROOT_DIR}/${DIRECT_ENTITLEMENTS}" \
    --sign "${SIGN_IDENTITY}" \
    "${MAC_APP}"

  codesign --verify --deep --strict --verbose=2 "${MAC_APP}"
fi

printf '\n=== [4/5] Creating UDZO DMG installer ===\n'
ditto "${MAC_APP}" "${STAGE_DIR}/Singee.app"
ln -s /Applications "${STAGE_DIR}/Applications"

DMG_PATH="${OUT_DIR}/Singee-${VERSION}-macos-arm64.dmg"
rm -f "${DMG_PATH}"

hdiutil_ok=0
for attempt in 1 2 3; do
  if hdiutil create \
    -volname "Singee ${VERSION}" \
    -srcfolder "${STAGE_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}"; then
    hdiutil_ok=1
    break
  fi
  printf 'package-macos-dmg: hdiutil attempt %d failed; retrying after 3s...\n' "${attempt}" >&2
  sleep 3
done
if [[ ${hdiutil_ok} -ne 1 ]]; then
  printf 'package-macos-dmg: hdiutil failed to create %s\n' "${DMG_PATH}" >&2
  exit 1
fi

if [[ ${DRY_RUN} -eq 0 ]]; then
  codesign --force --timestamp ${CODESIGN_KEYCHAIN_ARGS[@]+"${CODESIGN_KEYCHAIN_ARGS[@]}"} --sign "${SIGN_IDENTITY}" "${DMG_PATH}"
  codesign --verify --verbose=2 "${DMG_PATH}"
fi

printf '\n=== [5/5] Notarization & Stapling (notarize=%d) ===\n' "${NOTARIZE}"
if [[ ${NOTARIZE} -eq 1 ]]; then
  NOTARY_ARGS=()
  if [[ -n "${ASC_API_KEY_PATH:-}" && -n "${ASC_API_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]]; then
    if [[ ! -f "${ASC_API_KEY_PATH}" ]]; then
      printf 'package-macos-dmg: ASC_API_KEY_PATH does not exist: %s\n' "${ASC_API_KEY_PATH}" >&2
      exit 1
    fi
    NOTARY_ARGS+=(--key "${ASC_API_KEY_PATH}" --key-id "${ASC_API_KEY_ID}" --issuer "${ASC_ISSUER_ID}")
  elif [[ -n "${NOTARYTOOL_PROFILE:-}" ]]; then
    NOTARY_ARGS+=(--keychain-profile "${NOTARYTOOL_PROFILE}")
  else
    printf 'package-macos-dmg: --notarize requires ASC_API_KEY_PATH+ASC_API_KEY_ID+ASC_ISSUER_ID or NOTARYTOOL_PROFILE\n' >&2
    exit 1
  fi

  NOTARY_JSON="${WORK_ROOT}/notary-result.json"
  xcrun notarytool submit "${DMG_PATH}" "${NOTARY_ARGS[@]}" --wait --output-format json > "${NOTARY_JSON}"
  NOTARY_STATUS="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1], encoding="utf-8")); print(d.get("status", ""))' "${NOTARY_JSON}")"
  NOTARY_ID="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1], encoding="utf-8")); print(d.get("id", ""))' "${NOTARY_JSON}")"
  printf 'notarytool submission id=%s status=%s\n' "${NOTARY_ID}" "${NOTARY_STATUS}"
  if [[ "${NOTARY_STATUS}" != "Accepted" ]]; then
    if [[ -n "${NOTARY_ID}" ]]; then
      xcrun notarytool log "${NOTARY_ID}" "${NOTARY_ARGS[@]}" >&2 || true
    fi
    printf 'package-macos-dmg: notarization failed (status=%s)\n' "${NOTARY_STATUS}" >&2
    exit 1
  fi

  xcrun stapler staple "${DMG_PATH}"
  xcrun stapler validate "${DMG_PATH}"
fi

DMG_SHA="$(shasum -a 256 "${DMG_PATH}" | awk '{print $1}')"
printf 'package-macos-dmg: OK %s (sha256=%s)\n' "${DMG_PATH}" "${DMG_SHA}"
