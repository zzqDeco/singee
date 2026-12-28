#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

check_only=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      check_only=1
      shift
      ;;
    -h|--help)
      printf 'Usage: %s [--check]\n' "$0"
      exit 0
      ;;
    *)
      printf 'codegen: unknown argument: %s\n' "$1" >&2
      printf 'Usage: %s [--check]\n' "$0" >&2
      exit 1
      ;;
  esac
done

if ! command -v python3 >/dev/null 2>&1; then
  printf 'codegen: missing required tool: python3\n' >&2
  exit 1
fi

shopt -s nullglob
schemas=(contracts/schema/*.json)
shopt -u nullglob

if [[ ${#schemas[@]} -eq 0 ]]; then
  printf 'codegen: no schema files found under contracts/schema/*.json\n' >&2
  exit 1
fi

for schema in "${schemas[@]}"; do
  python3 -m json.tool "${schema}" >/dev/null
done

python3 - "${schemas[@]}" <<'PY'
import json
import sys

errors = []
for path in sys.argv[1:]:
    try:
        with open(path, "r", encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, json.JSONDecodeError) as exc:
        errors.append(f"{path}: failed to parse JSON ({exc})")
        continue
    if type(data) is not dict:
        errors.append(f"{path}: top-level JSON value must be an object")
        continue
    schema_uri = data.get("$schema")
    if type(schema_uri) is not str or not schema_uri.strip():
        errors.append(f"{path}: missing non-empty top-level '$schema' string")
    required = data.get("required")
    if type(required) is not list or not all(type(item) is str and item for item in required):
        errors.append(f"{path}: missing top-level 'required' list of non-empty strings")

if errors:
    for err in errors:
        print(f"codegen: schema validation failed: {err}", file=sys.stderr)
    sys.exit(1)
PY

missing_tools=()
for tool in cargo cbindgen; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    missing_tools+=("${tool}")
  fi
done

if [[ ${#missing_tools[@]} -gt 0 ]]; then
  printf 'UNVERIFIED: missing tool(s) for binding codegen: %s (validated %d schema file(s) under contracts/schema/)\n' \
    "${missing_tools[*]}" "${#schemas[@]}" >&2
  if [[ "${CI:-}" == "true" ]]; then
    exit 1
  fi
  exit 2
fi

tmp_dir="$(mktemp -d)"
kt_tmp_dir="$(mktemp -d)"
cleanup() {
  rm -rf "${tmp_dir}" "${kt_tmp_dir}"
}
trap cleanup EXIT

mkdir -p "${tmp_dir}/swift" "${tmp_dir}/ffi"

cargo build -p singee-bridge --lib

lib_ext="dylib"
if [[ "$(uname -s)" == "Linux" ]]; then
  lib_ext="so"
fi
lib_path="target/debug/libsingee_bridge.${lib_ext}"
if [[ ! -f "${lib_path}" ]]; then
  printf 'codegen: expected compiled library at %s\n' "${lib_path}" >&2
  exit 1
fi

cargo run -p singee-bridge --features cli --bin uniffi-bindgen -- \
  generate \
  --library "${lib_path}" \
  --language swift \
  --out-dir "${tmp_dir}/swift"

if [[ -f "${tmp_dir}/swift/singee_bridgeFFI.modulemap" && ! -f "${tmp_dir}/swift/module.modulemap" ]]; then
  mv "${tmp_dir}/swift/singee_bridgeFFI.modulemap" "${tmp_dir}/swift/module.modulemap"
fi

cargo run -p singee-bridge --features cli --bin uniffi-bindgen -- \
  generate \
  --library "${lib_path}" \
  --language kotlin \
  --no-format \
  --out-dir "${kt_tmp_dir}"

if [[ ! -s "${kt_tmp_dir}/uniffi/singee_bridge/singee_bridge.kt" ]]; then
  printf 'codegen: UniFFI did not emit Kotlin bindings at %s/uniffi/singee_bridge/singee_bridge.kt\n' "${kt_tmp_dir}" >&2
  exit 1
fi

cbindgen --config cbindgen.toml --crate singee-audio --output "${tmp_dir}/ffi/singee_rt.h"

if [[ ${check_only} -eq 1 ]]; then
  if [[ ! -d "contracts/gen" ]]; then
    printf 'codegen: contracts/gen directory is missing; run "make gen".\n' >&2
    exit 1
  fi
  if ! diff -ru -x '.gitkeep' "${tmp_dir}" "contracts/gen"; then
    printf 'codegen: contracts/gen is out of sync with sources; run "make gen".\n' >&2
    exit 1
  fi
  printf 'codegen: OK (%d schema file(s) valid; contracts/gen is in sync).\n' "${#schemas[@]}"
  exit 0
fi

mkdir -p "contracts/gen/swift" "contracts/gen/ffi"
find "contracts/gen" -mindepth 1 -maxdepth 1 ! -name '.gitkeep' ! -name 'swift' ! -name 'ffi' -exec rm -rf {} +
find "contracts/gen/swift" "contracts/gen/ffi" -mindepth 1 ! -name '.gitkeep' -delete
cp -R "${tmp_dir}/swift/." "contracts/gen/swift/"
cp -R "${tmp_dir}/ffi/." "contracts/gen/ffi/"

printf 'codegen: OK (%d schema file(s) valid; contracts/gen updated).\n' "${#schemas[@]}"
