#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

macos_only=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --macos-only)
      macos_only=1
      shift
      ;;
    -h|--help)
      printf 'Usage: %s [--macos-only]\n' "$0"
      exit 0
      ;;
    *)
      printf 'build-xcframework: unknown argument: %s\n' "$1" >&2
      printf 'Usage: %s [--macos-only]\n' "$0" >&2
      exit 1
      ;;
  esac
done

missing_tools=()
for tool in cargo rustup xcodebuild; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    missing_tools+=("${tool}")
  fi
done

if [[ ${#missing_tools[@]} -gt 0 ]]; then
  printf 'UNVERIFIED: missing required tool(s) for XCFramework build: %s\n' "${missing_tools[*]}" >&2
  if [[ "${CI:-}" == "true" ]]; then
    exit 1
  fi
  exit 2
fi

if [[ ${macos_only} -eq 1 ]]; then
  targets=("aarch64-apple-darwin")
else
  targets=("aarch64-apple-darwin" "aarch64-apple-ios" "aarch64-apple-ios-sim")
fi

installed_targets="$(rustup target list --installed)"
missing_targets=()
for target in "${targets[@]}"; do
  if ! grep -Fxq "${target}" <<< "${installed_targets}"; then
    missing_targets+=("${target}")
  fi
done

if [[ ${#missing_targets[@]} -gt 0 ]]; then
  printf 'UNVERIFIED: missing Rust target(s): %s (install with: rustup target add %s)\n' \
    "${missing_targets[*]}" "${missing_targets[*]}" >&2
  if [[ "${CI:-}" == "true" ]]; then
    exit 1
  fi
  exit 2
fi

modulemap_src=""
if [[ -f "contracts/gen/swift/module.modulemap" ]]; then
  modulemap_src="contracts/gen/swift/module.modulemap"
elif [[ -f "contracts/gen/swift/singee_bridgeFFI.modulemap" ]]; then
  modulemap_src="contracts/gen/swift/singee_bridgeFFI.modulemap"
fi

if [[ ! -f "contracts/gen/swift/singee_bridgeFFI.h" || -z "${modulemap_src}" ]]; then
  bash "${ROOT_DIR}/ops/codegen.sh"
  if [[ -f "contracts/gen/swift/module.modulemap" ]]; then
    modulemap_src="contracts/gen/swift/module.modulemap"
  elif [[ -f "contracts/gen/swift/singee_bridgeFFI.modulemap" ]]; then
    modulemap_src="contracts/gen/swift/singee_bridgeFFI.modulemap"
  fi
fi

if [[ ! -f "contracts/gen/swift/singee_bridgeFFI.h" || -z "${modulemap_src}" ]]; then
  printf 'build-xcframework: generated UniFFI header/modulemap missing under contracts/gen/swift/\n' >&2
  exit 1
fi

for target in "${targets[@]}"; do
  printf 'build-xcframework: building singee-bridge (%s, release)...\n' "${target}"
  cargo build -p singee-bridge --lib --release --target "${target}"
done

tmp_dir="$(mktemp -d)"
cleanup() {
  rm -rf "${tmp_dir}"
}
trap cleanup EXIT

headers_dir="${tmp_dir}/headers"
mkdir -p "${headers_dir}"
cp contracts/gen/swift/*.h "${headers_dir}/"
cp "${modulemap_src}" "${headers_dir}/module.modulemap"

xcf_args=()
for target in "${targets[@]}"; do
  lib_path="${ROOT_DIR}/target/${target}/release/libsingee_bridge.a"
  if [[ ! -f "${lib_path}" ]]; then
    printf 'build-xcframework: expected static library at %s\n' "${lib_path}" >&2
    exit 1
  fi
  xcf_args+=(-library "${lib_path}" -headers "${headers_dir}")
done

out_dir="${ROOT_DIR}/.runtime/build"
out_path="${out_dir}/SingeeCoreFFI.xcframework"
mkdir -p "${out_dir}"
rm -rf "${out_path}"

xcodebuild -create-xcframework "${xcf_args[@]}" -output "${out_path}"

# Invalidate stale Xcode ProcessXCFramework header copies & precompiled modules under .runtime/DerivedData*.
rm -rf \
  "${ROOT_DIR}"/.runtime/DerivedData*/Build/Products/*/include \
  "${ROOT_DIR}"/.runtime/DerivedData*/Build/Intermediates.noindex/*PrecompiledModules \
  "${ROOT_DIR}"/.runtime/DerivedData*/Build/Intermediates.noindex/XCBuildData

printf 'build-xcframework: OK (wrote %s for targets: %s)\n' "${out_path}" "${targets[*]}"
