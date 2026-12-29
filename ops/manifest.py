#!/usr/bin/env python3
"""Release and optional model-pack manifest creation and verification."""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any

REPOSITORY_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
RELEASE_VERSION_RE = re.compile(r"^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$")
SEMVER_RE = re.compile(r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$")
COMMIT_SHA_RE = re.compile(r"^[0-9a-f]{40}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
PACK_ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{1,63}$")
MIN_OS_VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+$")
RFC3339_RE = re.compile(
    r"^[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt][0-9]{2}:[0-9]{2}:[0-9]{2}"
    r"(?:\.[0-9]+)?(?:[Zz]|[+-][0-9]{2}:[0-9]{2})$"
)
NON_COMMERCIAL_LICENSE_RE = re.compile(
    r"(?:^|[^A-Za-z0-9])NC(?:[^A-Za-z0-9]|$)|non-?commercial",
    re.IGNORECASE,
)

VALID_PLATFORMS = frozenset(
    {
        "macos-arm64",
        "macos-universal",
        "ios-arm64",
        "android-arm64",
        "android-universal",
        "checksums",
    }
)
VALID_PACK_FORMATS = frozenset({"aimodel", "aimodelc", "onnx"})

RELEASE_ROOT_KEYS = frozenset(
    {"schemaVersion", "repository", "version", "commitSha", "projectSchemaVersion", "artifacts"}
)
RELEASE_ARTIFACT_KEYS = frozenset({"name", "platform", "sha256", "sizeBytes", "signed"})

MODEL_ROOT_KEYS = frozenset({"schemaVersion", "generatedAt", "packs"})
MODEL_PACK_KEYS = frozenset(
    {
        "id",
        "version",
        "format",
        "sha256",
        "sizeBytes",
        "weightsLicense",
        "attribution",
        "minOsVersion",
        "nonCommercialOnly",
    }
)


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def _no_duplicate_object_pairs(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    obj: dict[str, Any] = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError(f"duplicate JSON object key: {key!r}")
        obj[key] = value
    return obj


def load_json_strict(path: Path) -> Any:
    try:
        raw = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise ValueError(f"unable to read manifest file: {path.name}") from exc
    try:
        return json.loads(raw, object_pairs_hook=_no_duplicate_object_pairs)
    except json.JSONDecodeError as exc:
        raise ValueError(f"invalid JSON in {path.name}: {exc.msg} (line {exc.lineno})") from exc


def hash_file(path: Path) -> tuple[str, int]:
    digest = hashlib.sha256()
    total = 0
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(65536)
            if not chunk:
                break
            digest.update(chunk)
            total += len(chunk)
    return digest.hexdigest(), total


def _validate_safe_artifact_name(name: Any, context: str) -> str:
    require(type(name) is str and len(name) >= 1, f"{context}.name must be a non-empty string")
    require("\x00" not in name, f"{context}.name must not contain NUL bytes")
    require("/" not in name and "\\" not in name, f"{context}.name must be a single filename without path separators")
    require(name not in (".", ".."), f"{context}.name must not be '.' or '..'")
    return name


def _validate_keys(obj: Any, expected: frozenset[str], context: str) -> dict[str, Any]:
    require(type(obj) is dict, f"{context} must be a JSON object")
    actual = set(obj.keys())
    missing = sorted(expected - actual)
    extra = sorted(actual - expected)
    require(not missing, f"{context} missing required field(s): {', '.join(missing)}")
    require(not extra, f"{context} has unexpected field(s): {', '.join(extra)}")
    return obj


def _validate_datetime(value: Any, context: str) -> None:
    require(type(value) is str, f"{context} must be an RFC 3339 date-time string")
    require(RFC3339_RE.fullmatch(value) is not None, f"{context} must include date, time, and timezone offset")
    normalized = value[:-1] + "+00:00" if value[-1] in ("Z", "z") else value
    try:
        parsed = dt.datetime.fromisoformat(normalized)
    except ValueError as exc:
        raise ValueError(f"{context} is not a valid calendar date-time") from exc
    require(parsed.tzinfo is not None, f"{context} must include a timezone offset")


def parse_artifact_spec(spec: str) -> dict[str, Any]:
    parts = spec.split(":", 2)
    require(len(parts) == 3, "artifact spec must use format <platform>:<signed|unsigned>:<path>")
    platform, signed_token, raw_path = parts
    require(platform in VALID_PLATFORMS, f"unsupported artifact platform: {platform!r}")
    require(signed_token in ("signed", "unsigned"), f"artifact signing state must be 'signed' or 'unsigned', got {signed_token!r}")
    require(bool(raw_path), "artifact path must not be empty")
    file_path = Path(raw_path)
    require(file_path.exists() and file_path.is_file(), f"artifact file does not exist or is not a regular file: {file_path.name or raw_path}")
    name = _validate_safe_artifact_name(file_path.name, "artifact")
    sha256_hex, size_bytes = hash_file(file_path)
    return {
        "name": name,
        "platform": platform,
        "sha256": sha256_hex,
        "signed": signed_token == "signed",
        "sizeBytes": size_bytes,
    }


def create_release_manifest(
    *,
    repository: str,
    version: str,
    commit_sha: str,
    project_schema_version: int,
    artifact_specs: list[str] | None = None,
) -> dict[str, Any]:
    artifacts = [parse_artifact_spec(spec) for spec in (artifact_specs or [])]
    artifacts.sort(key=lambda item: (item["name"], item["platform"]))
    manifest: dict[str, Any] = {
        "schemaVersion": 1,
        "repository": repository,
        "version": version,
        "commitSha": commit_sha,
        "projectSchemaVersion": project_schema_version,
        "artifacts": artifacts,
    }
    return validate_release_manifest(manifest)


def validate_release_manifest(data: Any, artifacts_dir: Path | None = None) -> dict[str, Any]:
    obj = _validate_keys(data, RELEASE_ROOT_KEYS, "release manifest")
    require(type(obj["schemaVersion"]) is int and obj["schemaVersion"] == 1, "release manifest schemaVersion must be integer 1")
    require(
        type(obj["repository"]) is str and REPOSITORY_RE.fullmatch(obj["repository"]) is not None,
        "repository must match '<owner>/<repo>' using [A-Za-z0-9_.-]",
    )
    require(
        type(obj["version"]) is str and RELEASE_VERSION_RE.fullmatch(obj["version"]) is not None,
        "version must be vMAJOR.MINOR.PATCH without leading zeroes",
    )
    require(
        type(obj["commitSha"]) is str and COMMIT_SHA_RE.fullmatch(obj["commitSha"]) is not None,
        "commitSha must be a 40-character lowercase hexadecimal SHA-1",
    )
    require(
        type(obj["projectSchemaVersion"]) is int and obj["projectSchemaVersion"] >= 1,
        "projectSchemaVersion must be an integer >= 1",
    )
    artifacts = obj["artifacts"]
    require(type(artifacts) is list, "artifacts must be an array")

    seen_names: set[str] = set()
    resolved_dir: Path | None = None
    if artifacts_dir is not None:
        require(artifacts_dir.exists() and artifacts_dir.is_dir(), "artifacts directory does not exist or is not a directory")
        resolved_dir = artifacts_dir.resolve()

    for idx, item in enumerate(artifacts):
        ctx = f"artifacts[{idx}]"
        entry = _validate_keys(item, RELEASE_ARTIFACT_KEYS, ctx)
        name = _validate_safe_artifact_name(entry["name"], ctx)
        require(name not in seen_names, f"duplicate artifact name: {name!r}")
        seen_names.add(name)
        require(
            type(entry["platform"]) is str and entry["platform"] in VALID_PLATFORMS,
            f"{ctx}.platform must be one of {sorted(VALID_PLATFORMS)}",
        )
        require(
            type(entry["sha256"]) is str and SHA256_RE.fullmatch(entry["sha256"]) is not None,
            f"{ctx}.sha256 must be a 64-character lowercase hexadecimal SHA-256",
        )
        require(
            type(entry["sizeBytes"]) is int and entry["sizeBytes"] >= 0,
            f"{ctx}.sizeBytes must be an integer >= 0",
        )
        require(type(entry["signed"]) is bool, f"{ctx}.signed must be a boolean")

        if resolved_dir is not None:
            candidate = (resolved_dir / name).resolve()
            try:
                candidate.relative_to(resolved_dir)
            except ValueError as exc:
                raise ValueError(f"{ctx}.name resolves outside artifacts directory: {name!r}") from exc
            require(candidate.exists() and candidate.is_file(), f"missing artifact file: {name}")
            actual_sha, actual_size = hash_file(candidate)
            require(
                actual_size == entry["sizeBytes"],
                f"artifact {name} size mismatch: expected {entry['sizeBytes']}, got {actual_size}",
            )
            require(
                actual_sha == entry["sha256"],
                f"artifact {name} sha256 mismatch: expected {entry['sha256']}, got {actual_sha}",
            )

    return obj


def is_non_commercial_license(weights_license: str) -> bool:
    return NON_COMMERCIAL_LICENSE_RE.search(weights_license) is not None


def validate_model_manifest(data: Any) -> dict[str, Any]:
    obj = _validate_keys(data, MODEL_ROOT_KEYS, "model manifest")
    require(type(obj["schemaVersion"]) is int and obj["schemaVersion"] == 1, "model manifest schemaVersion must be integer 1")
    _validate_datetime(obj["generatedAt"], "generatedAt")
    packs = obj["packs"]
    require(type(packs) is list, "packs must be an array")

    seen_ids: set[str] = set()
    for idx, item in enumerate(packs):
        ctx = f"packs[{idx}]"
        pack = _validate_keys(item, MODEL_PACK_KEYS, ctx)
        pack_id = pack["id"]
        require(
            type(pack_id) is str and PACK_ID_RE.fullmatch(pack_id) is not None,
            f"{ctx}.id must match ^[a-z0-9][a-z0-9-]{{1,63}}$",
        )
        require(pack_id not in seen_ids, f"duplicate model pack id: {pack_id!r}")
        seen_ids.add(pack_id)
        require(
            type(pack["version"]) is str and SEMVER_RE.fullmatch(pack["version"]) is not None,
            f"{ctx}.version must be MAJOR.MINOR.PATCH without leading zeroes",
        )
        require(
            type(pack["format"]) is str and pack["format"] in VALID_PACK_FORMATS,
            f"{ctx}.format must be one of {sorted(VALID_PACK_FORMATS)}",
        )
        require(
            type(pack["sha256"]) is str and SHA256_RE.fullmatch(pack["sha256"]) is not None,
            f"{ctx}.sha256 must be a 64-character lowercase hexadecimal SHA-256",
        )
        require(
            type(pack["sizeBytes"]) is int and pack["sizeBytes"] >= 1,
            f"{ctx}.sizeBytes must be an integer >= 1",
        )
        weights_license = pack["weightsLicense"]
        require(
            type(weights_license) is str and bool(weights_license.strip()),
            f"{ctx}.weightsLicense must be a non-empty string",
        )
        attribution = pack["attribution"]
        require(
            type(attribution) is str and bool(attribution.strip()),
            f"{ctx}.attribution must be a non-empty string",
        )
        require(
            type(pack["minOsVersion"]) is str and MIN_OS_VERSION_RE.fullmatch(pack["minOsVersion"]) is not None,
            f"{ctx}.minOsVersion must match MAJOR.MINOR (e.g. '27.0')",
        )
        non_commercial = pack["nonCommercialOnly"]
        require(type(non_commercial) is bool, f"{ctx}.nonCommercialOnly must be a boolean")
        if is_non_commercial_license(weights_license):
            require(
                non_commercial is True,
                f"{ctx} ({pack_id}) uses non-commercial weightsLicense {weights_license!r} and must set nonCommercialOnly=true",
            )

    return obj


def _strict_positive_int(raw: str) -> int:
    if not re.fullmatch(r"[0-9]+", raw):
        raise argparse.ArgumentTypeError("must be a positive base-10 integer")
    value = int(raw, 10)
    if value < 1:
        raise argparse.ArgumentTypeError("must be >= 1")
    return value


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="manifest.py",
        description="Create and verify Singee release and optional model-pack manifests.",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_create = sub.add_parser("create-release", help="Generate a release manifest JSON to stdout.")
    p_create.add_argument("--repository", required=True, help="GitHub repository (<owner>/<repo>).")
    p_create.add_argument("--version", required=True, help="Release version (vX.Y.Z).")
    p_create.add_argument("--sha", required=True, help="40-character lowercase Git commit SHA.")
    p_create.add_argument(
        "--project-schema-version",
        required=True,
        type=_strict_positive_int,
        help="Positive integer .singee project schemaVersion.",
    )
    p_create.add_argument(
        "--artifact",
        action="append",
        default=[],
        metavar="PLATFORM:STATE:PATH",
        help="Artifact entry as <platform>:<signed|unsigned>:<path> (repeatable).",
    )

    p_verify_rel = sub.add_parser("verify-release", help="Validate a release manifest JSON file.")
    p_verify_rel.add_argument("--manifest", required=True, help="Path to release-manifest.json.")
    p_verify_rel.add_argument(
        "--artifacts-dir",
        default=None,
        help="Optional directory containing artifact files to verify SHA-256 and byte sizes.",
    )

    p_verify_model = sub.add_parser("verify-model-manifest", help="Validate a model-pack manifest JSON file.")
    p_verify_model.add_argument("--manifest", required=True, help="Path to model-manifest.json.")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        if args.command == "create-release":
            manifest = create_release_manifest(
                repository=args.repository,
                version=args.version,
                commit_sha=args.sha,
                project_schema_version=args.project_schema_version,
                artifact_specs=args.artifact,
            )
            sys.stdout.write(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
            return 0
        if args.command == "verify-release":
            data = load_json_strict(Path(args.manifest))
            artifacts_dir = Path(args.artifacts_dir) if args.artifacts_dir is not None else None
            verified = validate_release_manifest(data, artifacts_dir=artifacts_dir)
            print(
                f"OK: release manifest {verified['version']} verified "
                f"({len(verified['artifacts'])} artifact(s))"
            )
            return 0
        if args.command == "verify-model-manifest":
            data = load_json_strict(Path(args.manifest))
            verified = validate_model_manifest(data)
            print(f"OK: model manifest verified ({len(verified['packs'])} pack(s))")
            return 0
        parser.error(f"unknown command: {args.command}")
    except ValueError as exc:
        print(f"manifest: error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
