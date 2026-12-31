#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

if ! command -v python3 >/dev/null 2>&1; then
  printf 'ci-acceptance: missing required tool: python3\n' >&2
  exit 1
fi

printf 'ci-acceptance: [1/4] validating project.schema.json...\n'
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

printf 'ci-acceptance: [2/4] running manifest.py smoke tests...\n'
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

printf 'ci-acceptance: [3/4] running Rust workspace unit and integration tests...\n'
if ! command -v cargo >/dev/null 2>&1; then
  printf 'UNVERIFIED: missing cargo; skipped "cargo test --workspace".\n' >&2
  if [[ "${CI:-}" == "true" ]]; then
    exit 1
  fi
  exit 2
fi

recorded_manifest="${tmp_dir}/recorded-project.json"
SINGEE_SCHEMA_DUMP_PATH="${recorded_manifest}" cargo test --workspace

printf 'ci-acceptance: [4/4] verifying recorded project.json against project.schema.json...\n'
if [[ ! -f "${recorded_manifest}" ]]; then
  printf 'ci-acceptance: expected recorded project.json at %s\n' "${recorded_manifest}" >&2
  exit 1
fi

python3 - "${recorded_manifest}" <<'PY'
import datetime
import json
import re
import sys

RFC3339_RE = re.compile(
    r"^\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:[Zz]|[+-]\d{2}:\d{2})$"
)


def is_valid_rfc3339(value: object) -> bool:
    if type(value) is not str or not RFC3339_RE.match(value):
        return False
    normalized = value[:-1] + "+00:00" if value[-1] in ("Z", "z") else value
    try:
        dt = datetime.datetime.fromisoformat(normalized)
    except ValueError:
        return False
    return dt.tzinfo is not None


# Positive and negative createdAt date-time regression vectors (SG-021).
assert is_valid_rfc3339("2026-12-18T11:00:00Z")
assert is_valid_rfc3339("2026-12-18T19:00:00.250+08:00")
assert is_valid_rfc3339("2024-02-29T23:59:59-05:00")
for bad_ts in (
    "not-a-date",
    "",
    "2026-12-18T11:00:00",
    "2026-02-29T11:00:00Z",
    "2026-12-18 11:00:00Z",
    "2026-12-18T25:00:00Z",
):
    assert not is_valid_rfc3339(bad_ts), f"unexpectedly accepted invalid createdAt: {bad_ts!r}"

with open("contracts/schema/project.schema.json", "r", encoding="utf-8") as handle:
    schema = json.load(handle)
with open(sys.argv[1], "r", encoding="utf-8") as handle:
    doc = json.load(handle)

assert type(doc) is dict, "recorded project.json must be an object"
props = schema["properties"]
required = set(schema["required"])
missing = required - set(doc.keys())
assert not missing, f"missing required keys: {sorted(missing)}"
if schema.get("additionalProperties") is False:
    extra = set(doc.keys()) - set(props.keys())
    assert not extra, f"unexpected keys: {sorted(extra)}"

assert doc["schemaVersion"] == props["schemaVersion"]["const"]
assert doc["sampleRateHz"] in props["sampleRateHz"]["enum"]
assert props["projectId"]["minLength"] <= len(doc["projectId"]) <= props["projectId"]["maxLength"]
if "displayName" in doc:
    dn = doc["displayName"]
    assert type(dn) is str, "displayName must be string"
    assert props["displayName"]["minLength"] <= len(dn) <= props["displayName"]["maxLength"]
assert is_valid_rfc3339(doc["createdAt"]), f"createdAt must be valid RFC 3339 date-time: {doc['createdAt']!r}"
if "accompanimentMode" in doc:
    assert doc["accompanimentMode"] in props["accompanimentMode"]["enum"]
if "alignmentOffsetMs" in doc:
    assert props["alignmentOffsetMs"]["minimum"] <= doc["alignmentOffsetMs"] <= props["alignmentOffsetMs"]["maximum"]

tracks = doc["tracks"]
tracks_props = props["tracks"]["properties"]
assert set(tracks.keys()) <= set(tracks_props.keys())
assert tracks["vocalRaw"] == tracks_props["vocalRaw"]["const"]
if "bgmRaw" in tracks:
    assert tracks["bgmRaw"] in tracks_props["bgmRaw"]["enum"]

mix = doc["mix"]
mix_props = props["mix"]["properties"]
assert set(mix.keys()) <= set(mix_props.keys())
for key in ("vocalGainDb", "bgmGainDb"):
    assert mix_props[key]["minimum"] <= mix[key] <= mix_props[key]["maximum"]
if "originalVocalMix" in mix:
    ovm = mix["originalVocalMix"]
    assert type(ovm) in (int, float), "mix.originalVocalMix must be numeric"
    assert mix_props["originalVocalMix"]["minimum"] <= ovm <= mix_props["originalVocalMix"]["maximum"]
if "useCleanVocal" in mix:
    assert type(mix["useCleanVocal"]) is bool, "mix.useCleanVocal must be boolean"
if "usePolishedVocal" in mix:
    assert isinstance(mix["usePolishedVocal"], bool), "mix.usePolishedVocal must be boolean"

if "polish" in doc:
    import math

    polish = doc["polish"]
    polish_schema = props["polish"]
    assert type(polish) is dict, "polish must be an object"
    polish_props = polish_schema["properties"]
    polish_required = set(polish_schema["required"])
    polish_missing = polish_required - set(polish.keys())
    assert not polish_missing, f"polish missing required keys: {sorted(polish_missing)}"
    if polish_schema.get("additionalProperties") is False:
        polish_extra = set(polish.keys()) - set(polish_props.keys())
        assert not polish_extra, f"polish unexpected keys: {sorted(polish_extra)}"
    assert polish["preset"] in polish_props["preset"]["enum"], "invalid polish.preset"
    if "keyRoot" in polish:
        kr = polish["keyRoot"]
        assert isinstance(kr, int) and not isinstance(kr, bool), "polish.keyRoot must be integer"
        assert polish_props["keyRoot"]["minimum"] <= kr <= polish_props["keyRoot"]["maximum"], "polish.keyRoot out of range"
    if "scale" in polish:
        assert polish["scale"] in polish_props["scale"]["enum"], "invalid polish.scale"
    if "keyManual" in polish:
        assert isinstance(polish["keyManual"], bool), "polish.keyManual must be boolean"
    for key in ("pitchAmount", "pitchSpeed", "clarity", "reverb"):
        val = polish[key]
        assert isinstance(val, (int, float)) and not isinstance(val, bool), f"polish.{key} must be numeric"
        assert math.isfinite(val), f"polish.{key} must be finite"
        assert polish_props[key]["minimum"] <= val <= polish_props[key]["maximum"], f"polish.{key} out of range"
    if "noteEdits" in polish:
        edits = polish["noteEdits"]
        edits_schema = polish_props["noteEdits"]
        assert isinstance(edits, list), "polish.noteEdits must be an array"
        assert len(edits) <= edits_schema["maxItems"], "polish.noteEdits exceeds maxItems"
        item_schema = edits_schema["items"]
        item_props = item_schema["properties"]
        item_required = set(item_schema["required"])
        for idx, item in enumerate(edits):
            assert type(item) is dict, f"polish.noteEdits[{idx}] must be an object"
            item_missing = item_required - set(item.keys())
            assert not item_missing, f"polish.noteEdits[{idx}] missing required keys: {sorted(item_missing)}"
            if item_schema.get("additionalProperties") is False:
                item_extra = set(item.keys()) - set(item_props.keys())
                assert not item_extra, f"polish.noteEdits[{idx}] unexpected keys: {sorted(item_extra)}"
            nid = item["noteId"]
            assert isinstance(nid, int) and not isinstance(nid, bool), f"polish.noteEdits[{idx}].noteId must be integer"
            assert nid >= item_props["noteId"]["minimum"], f"polish.noteEdits[{idx}].noteId out of range"
            semi = item["semitoneOffset"]
            assert isinstance(semi, int) and not isinstance(semi, bool), f"polish.noteEdits[{idx}].semitoneOffset must be integer"
            assert item_props["semitoneOffset"]["minimum"] <= semi <= item_props["semitoneOffset"]["maximum"], f"polish.noteEdits[{idx}].semitoneOffset out of range"
            assert item["mode"] in item_props["mode"]["enum"], f"invalid polish.noteEdits[{idx}].mode"
PY

printf 'ci-acceptance: OK (offline synthetic acceptance passed).\n'
