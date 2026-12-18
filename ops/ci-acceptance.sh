#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

if ! command -v python3 >/dev/null 2>&1; then
  printf 'ci-acceptance: missing required tool: python3\n' >&2
  exit 1
fi

printf 'ci-acceptance: [1/3] validating project.schema.json...\n'
python3 -m json.tool contracts/schema/project.schema.json >/dev/null
python3 - <<'PY'
import json
import sys

with open("contracts/schema/project.schema.json", "r", encoding="utf-8") as handle:
    schema = json.load(handle)

assert type(schema) is dict, "project.schema.json must be a JSON object"
assert schema.get("$schema"), "project.schema.json missing $schema"
required = set(schema.get("required") or [])
expected_required = {"schemaVersion", "projectId", "createdAt", "sampleRateHz", "tracks", "mix"}
missing = expected_required - required
if missing:
    print(f"project.schema.json missing required keys: {sorted(missing)}", file=sys.stderr)
    sys.exit(1)
props = schema.get("properties") or {}
assert props.get("schemaVersion", {}).get("const") == 1, "expected schemaVersion const 1"
assert props.get("sampleRateHz", {}).get("enum") == [48000], "expected sampleRateHz enum [48000]"
PY

printf 'ci-acceptance: [2/3] running manifest.py smoke tests...\n'
tmp_dir="$(mktemp -d)"
cleanup() {
  rm -rf "${tmp_dir}"
}
trap cleanup EXIT

mkdir -p "${tmp_dir}/artifacts"
sample_artifact="${tmp_dir}/artifacts/singee-smoke.sha256"
printf 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855  empty\n' > "${sample_artifact}"

release_manifest="${tmp_dir}/release-manifest.json"
python3 ops/manifest.py create-release \
  --repository zhaoziqian/singee \
  --version v0.1.0 \
  --sha 0123456789abcdef0123456789abcdef01234567 \
  --project-schema-version 1 \
  --artifact "checksums:unsigned:${sample_artifact}" \
  > "${release_manifest}"

python3 ops/manifest.py verify-release \
  --manifest "${release_manifest}" \
  --artifacts-dir "${tmp_dir}/artifacts"

model_manifest="${tmp_dir}/model-manifest.json"
cat > "${model_manifest}" <<'JSON'
{
  "generatedAt": "2026-12-18T00:00:00Z",
  "packs": [
    {
      "attribution": "CNChTu / torchfcpe",
      "format": "aimodelc",
      "id": "pitch-fcpe",
      "minOsVersion": "27.0",
      "nonCommercialOnly": false,
      "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "sizeBytes": 1024,
      "version": "1.0.0",
      "weightsLicense": "MIT"
    },
    {
      "attribution": "OpenVPI / SingingVocoders",
      "format": "aimodelc",
      "id": "pro-vocoder-pc-nsf-hifigan",
      "minOsVersion": "27.0",
      "nonCommercialOnly": true,
      "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "sizeBytes": 2048,
      "version": "1.0.0",
      "weightsLicense": "CC BY-NC-SA 4.0"
    }
  ],
  "schemaVersion": 1
}
JSON

python3 ops/manifest.py verify-model-manifest --manifest "${model_manifest}"

printf 'ci-acceptance: [3/3] running Rust workspace tests...\n'
if ! command -v cargo >/dev/null 2>&1; then
  printf 'UNVERIFIED: missing cargo; skipped "cargo test --workspace".\n' >&2
  if [[ "${CI:-}" == "true" ]]; then
    exit 1
  fi
  exit 2
fi

cargo test --workspace

printf 'ci-acceptance: OK (offline synthetic acceptance passed).\n'
