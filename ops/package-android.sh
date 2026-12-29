#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

VERSION=""
OUT_DIR="${ROOT_DIR}/.runtime/release-dist/android"
ABIS="arm64-v8a"
REQUIRE_SIGNED=0
SKIP_JNI_BUILD=0

usage() {
  cat <<'EOF'
Usage: ops/package-android.sh --version <vX.Y.Z> [OPTIONS]

Build and package the Singee Android release APK (optionally signed via
SINGEE_ANDROID_KEYSTORE_* environment variables and verified with apksigner).

Options:
  --version <vX.Y.Z>   Semantic release tag (required, e.g. v0.5.0)
  --out-dir <DIR>      Output directory (default: .runtime/release-dist/android)
  --abis <CSV>         Comma-separated Android ABIs (default: arm64-v8a)
  --require-signed     Require a signed release APK and verify with apksigner
  --skip-jni-build     Skip rebuilding Rust JNI library and Kotlin UniFFI bindings
  -h, --help           Show this help message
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
    --abis)
      ABIS="$2"
      shift 2
      ;;
    --require-signed)
      REQUIRE_SIGNED=1
      shift
      ;;
    --skip-jni-build)
      SKIP_JNI_BUILD=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'package-android: unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ ! "${VERSION}" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  printf 'package-android: --version must match vMAJOR.MINOR.PATCH (got: %s)\n' "${VERSION:-<empty>}" >&2
  exit 1
fi
PLAIN_VERSION="${VERSION#v}"

if ! grep -Eq "versionName[[:space:]]*=[[:space:]]*\"${PLAIN_VERSION}\"" apps/SingeeAndroid/app/build.gradle.kts; then
  printf 'package-android: apps/SingeeAndroid/app/build.gradle.kts versionName does not match %s\n' "${PLAIN_VERSION}" >&2
  exit 1
fi

if [[ ${REQUIRE_SIGNED} -eq 1 ]]; then
  for var_name in SINGEE_ANDROID_KEYSTORE_PATH SINGEE_ANDROID_KEYSTORE_PASSWORD SINGEE_ANDROID_KEY_ALIAS SINGEE_ANDROID_KEY_PASSWORD; do
    if [[ -z "${!var_name:-}" ]]; then
      printf 'package-android: --require-signed requires environment variable %s\n' "${var_name}" >&2
      exit 1
    fi
  done
  if [[ ! -f "${SINGEE_ANDROID_KEYSTORE_PATH}" ]]; then
    printf 'package-android: keystore file does not exist: %s\n' "${SINGEE_ANDROID_KEYSTORE_PATH}" >&2
    exit 1
  fi
fi

# Auto-discover JDK on macOS Homebrew installations when JAVA_HOME is unset.
if ! java -version >/dev/null 2>&1; then
  for jdk_cand in \
    /opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
    /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
    /usr/local/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
    /usr/local/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home; do
    if [[ -x "${jdk_cand}/bin/java" ]]; then
      export JAVA_HOME="${jdk_cand}"
      export PATH="${JAVA_HOME}/bin:${PATH}"
      break
    fi
  done
fi

if ! java -version >/dev/null 2>&1; then
  printf 'package-android: missing working Java runtime (set JAVA_HOME to JDK 17/21)\n' >&2
  exit 1
fi

if [[ -z "${ANDROID_HOME:-}" ]]; then
  if [[ -n "${ANDROID_SDK_ROOT:-}" && -d "${ANDROID_SDK_ROOT}" ]]; then
    export ANDROID_HOME="${ANDROID_SDK_ROOT}"
  elif [[ -d "${HOME}/Library/Android/sdk" ]]; then
    export ANDROID_HOME="${HOME}/Library/Android/sdk"
  fi
fi

if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  if [[ -n "${ANDROID_NDK_ROOT:-}" && -d "${ANDROID_NDK_ROOT}" ]]; then
    export ANDROID_NDK_HOME="${ANDROID_NDK_ROOT}"
  elif [[ -n "${ANDROID_HOME:-}" && -d "${ANDROID_HOME}/ndk" ]]; then
    latest_ndk="$(find "${ANDROID_HOME}/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1)"
    if [[ -n "${latest_ndk}" ]]; then
      export ANDROID_NDK_HOME="${latest_ndk}"
    fi
  fi
fi

printf '=== [1/3] Building Android JNI + Kotlin UniFFI bindings (abis=%s) ===\n' "${ABIS}"
if [[ ${SKIP_JNI_BUILD} -eq 0 ]]; then
  bash ops/build-android-jni.sh --abis "${ABIS}"
else
  printf 'Skipping JNI rebuild (--skip-jni-build).\n'
fi

printf '\n=== [2/3] Assembling Release APK (%s) ===\n' "${VERSION}"
gradle -p apps/SingeeAndroid :app:assembleRelease --no-daemon

APK_OUT_DIR="apps/SingeeAndroid/app/build/outputs/apk/release"
SIGNED_APK="${APK_OUT_DIR}/app-release.apk"
UNSIGNED_APK="${APK_OUT_DIR}/app-release-unsigned.apk"
APK_SRC=""

if [[ -f "${SIGNED_APK}" ]]; then
  APK_SRC="${SIGNED_APK}"
elif [[ ${REQUIRE_SIGNED} -eq 0 && -f "${UNSIGNED_APK}" ]]; then
  APK_SRC="${UNSIGNED_APK}"
else
  printf 'package-android: expected signed release APK at %s (found neither signed nor permitted unsigned artifact)\n' "${SIGNED_APK}" >&2
  exit 1
fi

if [[ ${REQUIRE_SIGNED} -eq 1 ]]; then
  APKSIGNER="$(command -v apksigner || true)"
  if [[ -z "${APKSIGNER}" && -n "${ANDROID_HOME:-}" && -d "${ANDROID_HOME}/build-tools" ]]; then
    shopt -s nullglob
    bt_cands=("${ANDROID_HOME}"/build-tools/*/apksigner)
    shopt -u nullglob
    if [[ ${#bt_cands[@]} -gt 0 ]]; then
      APKSIGNER="${bt_cands[$((${#bt_cands[@]} - 1))]}"
    fi
  fi
  if [[ -z "${APKSIGNER}" || ! -x "${APKSIGNER}" ]]; then
    printf 'package-android: apksigner not found in PATH or ANDROID_HOME/build-tools\n' >&2
    exit 1
  fi
  printf '\n=== [3/3] Verifying APK signature via %s ===\n' "${APKSIGNER}"
  "${APKSIGNER}" verify --verbose "${APK_SRC}"
else
  printf '\n=== [3/3] Copying unsigned Release APK (no --require-signed) ===\n'
fi

ARCH_TAG="universal"
if [[ "${ABIS}" == "arm64-v8a" ]]; then
  ARCH_TAG="arm64"
fi

mkdir -p "${OUT_DIR}"
DEST_APK="${OUT_DIR}/Singee-${VERSION}-android-${ARCH_TAG}.apk"
cp -f "${APK_SRC}" "${DEST_APK}"

if command -v shasum >/dev/null 2>&1; then
  APK_SHA="$(shasum -a 256 "${DEST_APK}" | awk '{print $1}')"
else
  APK_SHA="$(sha256sum "${DEST_APK}" | awk '{print $1}')"
fi
printf 'package-android: OK %s (sha256=%s)\n' "${DEST_APK}" "${APK_SHA}"
