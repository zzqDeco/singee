#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

REPO="zzqDeco/singee"
CHECK_ONLY=0
TEAM_ID=""
P12_PATH=""
P12_PASSWORD_ENV=""
EXPORT_DEVELOPER_ID=0
DEVELOPER_ID_IDENTITY="Developer ID Application: Ziqian Zhao (92ULR275Z5)"
P8_PATH=""
ASC_KEY_ID=""
ASC_ISSUER_ID=""
ANDROID_ENV_PATH=""

REQUIRED_SECRETS=(
  APPLE_TEAM_ID
  MACOS_DEVELOPER_ID_CERT_P12_BASE64
  MACOS_DEVELOPER_ID_CERT_PASSWORD
  ASC_API_KEY_ID
  ASC_ISSUER_ID
  ASC_API_KEY_P8_BASE64
  ANDROID_KEYSTORE_BASE64
  ANDROID_KEYSTORE_PASSWORD
  ANDROID_KEY_ALIAS
  ANDROID_KEY_PASSWORD
)

usage() {
  cat <<'EOF'
Usage: ops/setup-release-secrets.sh [OPTIONS]

Configure or verify GitHub Actions signing & notarization secrets for automated
macOS .dmg and Android .apk releases. Never prints secret values.

Options:
  --repo <owner/repo>           GitHub repository (default: zzqDeco/singee)
  --check                       Verify all 10 required secrets exist on GitHub
  --team <TEAM_ID>              Set APPLE_TEAM_ID
  --export-developer-id         Export Developer ID cert from macOS login keychain
                                to a temporary .p12, upload secrets, and shred it
  --identity <NAME>             Certificate name for --export-developer-id
  --p12 <PATH>                  Upload existing Developer ID .p12 file
  --p12-password-env <ENV_VAR>  Env var holding password for --p12
  --p8 <PATH>                   App Store Connect API Key AuthKey_*.p8 file
  --key-id <ID>                 App Store Connect API Key ID
  --issuer-id <UUID>            App Store Connect Issuer ID
  --android-env <PATH>          Upload ANDROID_* secrets from env file
  -h, --help                    Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)
      REPO="$2"
      shift 2
      ;;
    --check)
      CHECK_ONLY=1
      shift
      ;;
    --team)
      TEAM_ID="$2"
      shift 2
      ;;
    --export-developer-id)
      EXPORT_DEVELOPER_ID=1
      shift
      ;;
    --identity)
      DEVELOPER_ID_IDENTITY="$2"
      shift 2
      ;;
    --p12)
      P12_PATH="$2"
      shift 2
      ;;
    --p12-password-env)
      P12_PASSWORD_ENV="$2"
      shift 2
      ;;
    --p8)
      P8_PATH="$2"
      shift 2
      ;;
    --key-id)
      ASC_KEY_ID="$2"
      shift 2
      ;;
    --issuer-id)
      ASC_ISSUER_ID="$2"
      shift 2
      ;;
    --android-env)
      ANDROID_ENV_PATH="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'setup-release-secrets: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if ! command -v gh >/dev/null 2>&1; then
  printf 'setup-release-secrets: gh CLI is required\n' >&2
  exit 1
fi

TMP_FILES=()
cleanup() {
  local f
  for f in ${TMP_FILES[@]+"${TMP_FILES[@]}"}; do
    if [[ -n "${f}" && -f "${f}" ]]; then
      rm -f "${f}"
    fi
  done
}
trap cleanup EXIT

check_secrets() {
  local existing missing_count=0 s
  existing="$(gh secret list -R "${REPO}" --json name --jq '.[].name')"
  printf 'Release secret status for %s:\n' "${REPO}"
  for s in "${REQUIRED_SECRETS[@]}"; do
    if grep -Fxq "${s}" <<< "${existing}"; then
      printf '  [OK]      %s\n' "${s}"
    else
      printf '  [MISSING] %s\n' "${s}"
      missing_count=$((missing_count + 1))
    fi
  done
  if [[ ${missing_count} -gt 0 ]]; then
    printf 'Missing %d/%d required release secret(s).\n' "${missing_count}" "${#REQUIRED_SECRETS[@]}" >&2
    return 1
  fi
  printf 'All %d required release secrets are configured.\n' "${#REQUIRED_SECRETS[@]}"
  return 0
}

if [[ ${CHECK_ONLY} -eq 1 ]]; then
  check_secrets
  exit $?
fi

if [[ -n "${TEAM_ID}" ]]; then
  printf '%s' "${TEAM_ID}" | gh secret set APPLE_TEAM_ID -R "${REPO}"
fi

if [[ ${EXPORT_DEVELOPER_ID} -eq 1 ]]; then
  TMP_P12="$(mktemp "${TMPDIR:-/tmp}/singee-devid-XXXXXX.p12")"
  TMP_FILES+=("${TMP_P12}")
  P12_PW="$(python3 -c 'import secrets; print(secrets.token_hex(24))')"
  printf 'Exporting "%s" from macOS login keychain (macOS may prompt for your login password)...\n' "${DEVELOPER_ID_IDENTITY}"
  security export \
    -k "${HOME}/Library/Keychains/login.keychain-db" \
    -t identities \
    -f pkcs12 \
    -P "${P12_PW}" \
    -o "${TMP_P12}"
  base64 < "${TMP_P12}" | tr -d '\n' | gh secret set MACOS_DEVELOPER_ID_CERT_P12_BASE64 -R "${REPO}"
  printf '%s' "${P12_PW}" | gh secret set MACOS_DEVELOPER_ID_CERT_PASSWORD -R "${REPO}"
  rm -f "${TMP_P12}"
fi

if [[ -n "${P12_PATH}" ]]; then
  if [[ ! -f "${P12_PATH}" ]]; then
    printf 'setup-release-secrets: .p12 file not found: %s\n' "${P12_PATH}" >&2
    exit 1
  fi
  P12_PW=""
  if [[ -n "${P12_PASSWORD_ENV}" ]]; then
    P12_PW="${!P12_PASSWORD_ENV:-}"
  else
    read -r -s -p "Enter password for ${P12_PATH}: " P12_PW
    printf '\n'
  fi
  if [[ -z "${P12_PW}" ]]; then
    printf 'setup-release-secrets: .p12 password must not be empty\n' >&2
    exit 1
  fi
  base64 < "${P12_PATH}" | tr -d '\n' | gh secret set MACOS_DEVELOPER_ID_CERT_P12_BASE64 -R "${REPO}"
  printf '%s' "${P12_PW}" | gh secret set MACOS_DEVELOPER_ID_CERT_PASSWORD -R "${REPO}"
fi

if [[ -n "${P8_PATH}" || -n "${ASC_KEY_ID}" || -n "${ASC_ISSUER_ID}" ]]; then
  if [[ -z "${P8_PATH}" || -z "${ASC_KEY_ID}" || -z "${ASC_ISSUER_ID}" ]]; then
    printf 'setup-release-secrets: --p8, --key-id, and --issuer-id must be provided together\n' >&2
    exit 1
  fi
  if [[ ! -f "${P8_PATH}" ]]; then
    printf 'setup-release-secrets: .p8 file not found: %s\n' "${P8_PATH}" >&2
    exit 1
  fi
  base64 < "${P8_PATH}" | tr -d '\n' | gh secret set ASC_API_KEY_P8_BASE64 -R "${REPO}"
  printf '%s' "${ASC_KEY_ID}" | gh secret set ASC_API_KEY_ID -R "${REPO}"
  printf '%s' "${ASC_ISSUER_ID}" | gh secret set ASC_ISSUER_ID -R "${REPO}"
fi

if [[ -n "${ANDROID_ENV_PATH}" ]]; then
  if [[ ! -f "${ANDROID_ENV_PATH}" ]]; then
    printf 'setup-release-secrets: Android signing env file not found: %s\n' "${ANDROID_ENV_PATH}" >&2
    exit 1
  fi
  # shellcheck source=/dev/null
  source "${ANDROID_ENV_PATH}"
  base64 < "${SINGEE_ANDROID_KEYSTORE_PATH}" | tr -d '\n' | gh secret set ANDROID_KEYSTORE_BASE64 -R "${REPO}"
  printf '%s' "${SINGEE_ANDROID_KEYSTORE_PASSWORD}" | gh secret set ANDROID_KEYSTORE_PASSWORD -R "${REPO}"
  printf '%s' "${SINGEE_ANDROID_KEY_ALIAS}" | gh secret set ANDROID_KEY_ALIAS -R "${REPO}"
  printf '%s' "${SINGEE_ANDROID_KEY_PASSWORD}" | gh secret set ANDROID_KEY_PASSWORD -R "${REPO}"
fi

check_secrets || true
