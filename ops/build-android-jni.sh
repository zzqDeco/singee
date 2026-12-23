#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

bindings_only=0
abis_csv="arm64-v8a"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bindings-only)
      bindings_only=1
      shift
      ;;
    --abis)
      if [[ $# -lt 2 ]]; then
        printf 'build-android-jni: --abis requires a comma-separated list (e.g. arm64-v8a,x86_64)\n' >&2
        exit 1
      fi
      abis_csv="$2"
      shift 2
      ;;
    -h|--help)
      printf 'Usage: %s [--bindings-only] [--abis arm64-v8a,x86_64]\n' "$0"
      exit 0
      ;;
    *)
      printf 'build-android-jni: unknown argument: %s\n' "$1" >&2
      printf 'Usage: %s [--bindings-only] [--abis arm64-v8a,x86_64]\n' "$0" >&2
      exit 1
      ;;
  esac
done

if ! command -v cargo >/dev/null 2>&1; then
  printf 'UNVERIFIED: missing required tool: cargo\n' >&2
  if [[ "${CI:-}" == "true" ]]; then
    exit 1
  fi
  exit 2
fi

kotlin_out="apps/SingeeAndroid/app/src/main/java"
jni_out="apps/SingeeAndroid/app/src/main/jniLibs"
mkdir -p "${kotlin_out}"

lib_for_bindgen=""

if [[ ${bindings_only} -eq 0 ]]; then
  if ! command -v cargo-ndk >/dev/null 2>&1; then
    printf 'UNVERIFIED: missing cargo-ndk (install with: cargo install --locked cargo-ndk)\n' >&2
    if [[ "${CI:-}" == "true" ]]; then
      exit 1
    fi
    exit 2
  fi

  mkdir -p "${jni_out}"
  IFS=',' read -r -a abis <<< "${abis_csv}"
  if [[ ${#abis[@]} -eq 0 ]]; then
    printf 'build-android-jni: empty ABI list\n' >&2
    exit 1
  fi

  ndk_args=()
  first_abi=""
  for abi in "${abis[@]}"; do
    case "${abi}" in
      arm64-v8a|armeabi-v7a|x86_64|x86)
        ndk_args+=(-t "${abi}")
        if [[ -z "${first_abi}" ]]; then
          first_abi="${abi}"
        fi
        ;;
      *)
        printf 'build-android-jni: unsupported Android ABI: %s\n' "${abi}" >&2
        exit 1
        ;;
    esac
  done

  printf 'build-android-jni: building singee-bridge for Android ABIs (%s)...\n' "${abis_csv}"
  cargo ndk "${ndk_args[@]}" --platform 29 -o "${jni_out}" build -p singee-bridge --lib --release

  lib_for_bindgen="${jni_out}/${first_abi}/libsingee_bridge.so"
  if [[ ! -f "${lib_for_bindgen}" ]]; then
    printf 'build-android-jni: expected compiled shared library at %s\n' "${lib_for_bindgen}" >&2
    exit 1
  fi
else
  printf 'build-android-jni: building host singee-bridge library for Kotlin UniFFI bindings...\n'
  cargo build -p singee-bridge --lib
  lib_ext="dylib"
  if [[ "$(uname -s)" == "Linux" ]]; then
    lib_ext="so"
  fi
  lib_for_bindgen="target/debug/libsingee_bridge.${lib_ext}"
  if [[ ! -f "${lib_for_bindgen}" ]]; then
    printf 'build-android-jni: expected host library at %s\n' "${lib_for_bindgen}" >&2
    exit 1
  fi
fi

rm -rf "${kotlin_out}/uniffi"
cargo run -p singee-bridge --features cli --bin uniffi-bindgen -- \
  generate "${lib_for_bindgen}" \
  --language kotlin \
  --no-format \
  --out-dir "${kotlin_out}"

if [[ ! -f "${kotlin_out}/uniffi/singee_bridge/singee_bridge.kt" ]]; then
  printf 'build-android-jni: UniFFI did not emit %s/uniffi/singee_bridge/singee_bridge.kt\n' "${kotlin_out}" >&2
  exit 1
fi

printf 'build-android-jni: OK (Kotlin bindings generated at %s/uniffi/singee_bridge/singee_bridge.kt)\n' "${kotlin_out}"
