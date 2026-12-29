#!/usr/bin/env python3
"""Unit tests for ops/manifest.py."""
from __future__ import annotations

import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

OPS_DIR = Path(__file__).resolve().parent
MANIFEST_SCRIPT = OPS_DIR / "manifest.py"
if str(OPS_DIR) not in sys.path:
    sys.path.insert(0, str(OPS_DIR))

import manifest  # noqa: E402

VALID_SHA = "0123456789abcdef0123456789abcdef01234567"
VALID_DIGEST_A = "a" * 64
VALID_DIGEST_B = "b" * 64


def sample_release_manifest() -> dict:
    return {
        "schemaVersion": 1,
        "repository": "zhaoziqian/singee",
        "version": "v1.2.3",
        "commitSha": VALID_SHA,
        "projectSchemaVersion": 1,
        "artifacts": [],
    }


def sample_pack(pack_id: str = "pitch-fcpe", **overrides) -> dict:
    pack = {
        "id": pack_id,
        "version": "1.0.0",
        "format": "aimodelc",
        "sha256": VALID_DIGEST_A,
        "sizeBytes": 4096,
        "weightsLicense": "MIT",
        "attribution": "CNChTu / torchfcpe",
        "minOsVersion": "27.0",
        "nonCommercialOnly": False,
    }
    pack.update(overrides)
    return pack


def sample_model_manifest(packs: list[dict] | None = None) -> dict:
    return {
        "schemaVersion": 1,
        "generatedAt": "2026-12-18T12:00:00Z",
        "packs": [sample_pack()] if packs is None else packs,
    }


def run_cli(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(MANIFEST_SCRIPT), *args],
        capture_output=True,
        text=True,
        check=False,
    )


class ReleaseManifestTests(unittest.TestCase):
    def test_create_and_verify_with_artifacts_and_deterministic_order(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            art_dir = Path(tmp) / "artifacts"
            art_dir.mkdir()
            dmg_bytes = b"singee-dmg-payload-12345"
            sums_bytes = b"checksum-lines\n"
            dmg = art_dir / "Singee-v0.1.0-arm64.dmg"
            sums = art_dir / "SHA256SUMS.txt"
            dmg.write_bytes(dmg_bytes)
            sums.write_bytes(sums_bytes)

            res1 = run_cli(
                "create-release",
                "--repository", "zhaoziqian/singee",
                "--version", "v0.1.0",
                "--sha", VALID_SHA,
                "--project-schema-version", "1",
                "--artifact", f"macos-arm64:signed:{dmg}",
                "--artifact", f"checksums:unsigned:{sums}",
            )
            self.assertEqual(res1.returncode, 0, res1.stderr)

            res2 = run_cli(
                "create-release",
                "--repository", "zhaoziqian/singee",
                "--version", "v0.1.0",
                "--sha", VALID_SHA,
                "--project-schema-version", "1",
                "--artifact", f"checksums:unsigned:{sums}",
                "--artifact", f"macos-arm64:signed:{dmg}",
            )
            self.assertEqual(res2.returncode, 0, res2.stderr)
            self.assertEqual(res1.stdout, res2.stdout, "JSON output must be deterministic")

            parsed = json.loads(res1.stdout)
            self.assertEqual(parsed["schemaVersion"], 1)
            self.assertEqual(len(parsed["artifacts"]), 2)
            self.assertEqual(parsed["artifacts"][0]["name"], "SHA256SUMS.txt")
            self.assertFalse(parsed["artifacts"][0]["signed"])
            self.assertEqual(parsed["artifacts"][0]["sizeBytes"], len(sums_bytes))
            self.assertEqual(parsed["artifacts"][0]["sha256"], hashlib.sha256(sums_bytes).hexdigest())
            self.assertEqual(parsed["artifacts"][1]["name"], "Singee-v0.1.0-arm64.dmg")
            self.assertTrue(parsed["artifacts"][1]["signed"])
            self.assertEqual(parsed["artifacts"][1]["sizeBytes"], len(dmg_bytes))
            self.assertEqual(parsed["artifacts"][1]["sha256"], hashlib.sha256(dmg_bytes).hexdigest())

            manifest_path = Path(tmp) / "release-manifest.json"
            manifest_path.write_text(res1.stdout, encoding="utf-8")

            verify = run_cli("verify-release", "--manifest", str(manifest_path), "--artifacts-dir", str(art_dir))
            self.assertEqual(verify.returncode, 0, verify.stderr)
            self.assertIn("v0.1.0", verify.stdout)

    def test_create_and_verify_macos_dmg_and_android_apk_bundle(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            art_dir = Path(tmp) / "release-assets"
            art_dir.mkdir()
            dmg_bytes = b"singee-macos-dmg-v0.5.0"
            apk_bytes = b"singee-android-apk-v0.5.0"
            sums_bytes = b"sha256-sums-v0.5.0\n"
            dmg = art_dir / "Singee-v0.5.0-macos-arm64.dmg"
            apk = art_dir / "Singee-v0.5.0-android-arm64.apk"
            sums = art_dir / "SHA256SUMS.txt"
            dmg.write_bytes(dmg_bytes)
            apk.write_bytes(apk_bytes)
            sums.write_bytes(sums_bytes)

            res = run_cli(
                "create-release",
                "--repository", "zzqDeco/singee",
                "--version", "v0.5.0",
                "--sha", VALID_SHA,
                "--project-schema-version", "1",
                "--artifact", f"macos-arm64:signed:{dmg}",
                "--artifact", f"android-arm64:signed:{apk}",
                "--artifact", f"checksums:unsigned:{sums}",
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            parsed = json.loads(res.stdout)
            self.assertEqual(
                [(a["name"], a["platform"], a["signed"]) for a in parsed["artifacts"]],
                [
                    ("SHA256SUMS.txt", "checksums", False),
                    ("Singee-v0.5.0-android-arm64.apk", "android-arm64", True),
                    ("Singee-v0.5.0-macos-arm64.dmg", "macos-arm64", True),
                ],
            )
            manifest_path = art_dir / "release-manifest.json"
            manifest_path.write_text(res.stdout, encoding="utf-8")
            verify = run_cli("verify-release", "--manifest", str(manifest_path), "--artifacts-dir", str(art_dir))
            self.assertEqual(verify.returncode, 0, verify.stderr)
            self.assertIn("3 artifact(s)", verify.stdout)

    def test_create_without_artifacts_and_verify_schema_only(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            res = run_cli(
                "create-release",
                "--repository", "org.example/singee-core",
                "--version", "v0.0.0",
                "--sha", VALID_SHA,
                "--project-schema-version", "2",
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            manifest_path = Path(tmp) / "release-manifest.json"
            manifest_path.write_text(res.stdout, encoding="utf-8")
            verify = run_cli("verify-release", "--manifest", str(manifest_path))
            self.assertEqual(verify.returncode, 0, verify.stderr)

    def test_empty_artifact_allowed_by_schema_minimum_zero(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            art_dir = Path(tmp) / "artifacts"
            art_dir.mkdir()
            empty = art_dir / "empty.txt"
            empty.write_bytes(b"")
            created = manifest.create_release_manifest(
                repository="zhaoziqian/singee",
                version="v1.0.0",
                commit_sha=VALID_SHA,
                project_schema_version=1,
                artifact_specs=[f"checksums:unsigned:{empty}"],
            )
            self.assertEqual(created["artifacts"][0]["sizeBytes"], 0)
            manifest.validate_release_manifest(created, artifacts_dir=art_dir)

    def test_rejects_tampered_artifact_checksum_size_and_missing_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            art_dir = Path(tmp) / "artifacts"
            art_dir.mkdir()
            payload = art_dir / "Singee.ipa"
            payload.write_bytes(b"original-bytes-0001")

            created = manifest.create_release_manifest(
                repository="zhaoziqian/singee",
                version="v1.0.0",
                commit_sha=VALID_SHA,
                project_schema_version=1,
                artifact_specs=[f"ios-arm64:signed:{payload}"],
            )
            manifest_path = Path(tmp) / "release-manifest.json"
            manifest_path.write_text(json.dumps(created), encoding="utf-8")

            # Same length, flipped byte -> checksum mismatch
            payload.write_bytes(b"original-bytes-0002")
            res = run_cli("verify-release", "--manifest", str(manifest_path), "--artifacts-dir", str(art_dir))
            self.assertEqual(res.returncode, 1)
            self.assertIn("sha256 mismatch", res.stderr)

            # Different length -> size mismatch
            payload.write_bytes(b"short")
            with self.assertRaisesRegex(ValueError, "size mismatch"):
                manifest.validate_release_manifest(created, artifacts_dir=art_dir)

            # Missing file
            payload.unlink()
            with self.assertRaisesRegex(ValueError, "missing artifact file"):
                manifest.validate_release_manifest(created, artifacts_dir=art_dir)

    def test_rejects_invalid_version(self) -> None:
        for bad in ("1.0.0", "v01.0.0", "v1.00.0", "v1.0.00", "v1.0", "v1.0.0-rc.1", "v1.0.0+build", "release/v1.0.0", ""):
            data = sample_release_manifest()
            data["version"] = bad
            with self.subTest(version=bad):
                with self.assertRaisesRegex(ValueError, "version"):
                    manifest.validate_release_manifest(data)

    def test_rejects_invalid_sha(self) -> None:
        for bad in ("0" * 39, "0" * 41, "A" * 40, "g" * 40, VALID_SHA + "\n", ""):
            data = sample_release_manifest()
            data["commitSha"] = bad
            with self.subTest(sha=bad):
                with self.assertRaisesRegex(ValueError, "commitSha"):
                    manifest.validate_release_manifest(data)

    def test_rejects_invalid_repository(self) -> None:
        for bad in ("singee", "a/b/c", "/singee", "zhaoziqian/", "zhao ziqian/singee", "org/repo@1", ""):
            data = sample_release_manifest()
            data["repository"] = bad
            with self.subTest(repository=bad):
                with self.assertRaisesRegex(ValueError, "repository"):
                    manifest.validate_release_manifest(data)

    def test_rejects_invalid_schema_and_project_schema_versions(self) -> None:
        for bad in (0, 2, True, "1", None):
            data = sample_release_manifest()
            data["schemaVersion"] = bad
            with self.assertRaisesRegex(ValueError, "schemaVersion"):
                manifest.validate_release_manifest(data)

        for bad in (0, -1, True, False, 1.5, "1"):
            data = sample_release_manifest()
            data["projectSchemaVersion"] = bad
            with self.assertRaisesRegex(ValueError, "projectSchemaVersion"):
                manifest.validate_release_manifest(data)

        res = run_cli(
            "create-release",
            "--repository", "zhaoziqian/singee",
            "--version", "v1.0.0",
            "--sha", VALID_SHA,
            "--project-schema-version", "0",
        )
        self.assertNotEqual(res.returncode, 0)

    def test_rejects_extra_fields_and_missing_fields(self) -> None:
        extra = sample_release_manifest()
        extra["unexpected"] = True
        with self.assertRaisesRegex(ValueError, "unexpected field"):
            manifest.validate_release_manifest(extra)

        missing = sample_release_manifest()
        del missing["commitSha"]
        with self.assertRaisesRegex(ValueError, "missing required field"):
            manifest.validate_release_manifest(missing)

    def test_rejects_bad_artifact_specs_duplicates_and_path_traversal(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            f1 = Path(tmp) / "a.dmg"
            f1.write_bytes(b"abc")
            sub = Path(tmp) / "sub"
            sub.mkdir()
            f2 = sub / "a.dmg"
            f2.write_bytes(b"def")

            with self.assertRaisesRegex(ValueError, "platform"):
                manifest.parse_artifact_spec(f"linux-amd64:unsigned:{f1}")
            with self.assertRaisesRegex(ValueError, "signed"):
                manifest.parse_artifact_spec(f"macos-arm64:yes:{f1}")
            with self.assertRaisesRegex(ValueError, "format"):
                manifest.parse_artifact_spec("macos-arm64:signed")
            with self.assertRaisesRegex(ValueError, "does not exist"):
                manifest.parse_artifact_spec(f"macos-arm64:signed:{Path(tmp) / 'missing.dmg'}")
            with self.assertRaisesRegex(ValueError, "duplicate artifact name"):
                manifest.create_release_manifest(
                    repository="zhaoziqian/singee",
                    version="v1.0.0",
                    commit_sha=VALID_SHA,
                    project_schema_version=1,
                    artifact_specs=[f"macos-arm64:signed:{f1}", f"macos-universal:signed:{f2}"],
                )

        for bad_name in ("../evil.dmg", "sub/file.dmg", "sub\\file.dmg", "..", ".", "bad\x00name"):
            data = sample_release_manifest()
            data["artifacts"] = [
                {
                    "name": bad_name,
                    "platform": "macos-arm64",
                    "sha256": VALID_DIGEST_A,
                    "sizeBytes": 1,
                    "signed": False,
                }
            ]
            with self.subTest(name=bad_name):
                with self.assertRaises(ValueError):
                    manifest.validate_release_manifest(data)

    def test_rejects_duplicate_json_keys(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "dup.json"
            path.write_text(
                '{"schemaVersion": 1, "schemaVersion": 1, "repository": "a/b", '
                f'"version": "v1.0.0", "commitSha": "{VALID_SHA}", '
                '"projectSchemaVersion": 1, "artifacts": []}',
                encoding="utf-8",
            )
            res = run_cli("verify-release", "--manifest", str(path))
            self.assertEqual(res.returncode, 1)
            self.assertIn("duplicate JSON object key", res.stderr)


class ModelManifestTests(unittest.TestCase):
    def test_accepts_valid_model_manifest_including_nc_pack_and_unlicense(self) -> None:
        data = sample_model_manifest(
            packs=[
                sample_pack("pitch-fcpe", weightsLicense="MIT", nonCommercialOnly=False),
                sample_pack("denoise-dfnet3", sha256=VALID_DIGEST_B, weightsLicense="MIT OR Apache-2.0"),
                sample_pack("public-helper", format="onnx", weightsLicense="Unlicense", nonCommercialOnly=False),
                sample_pack(
                    "pro-vocoder-pc-nsf-hifigan",
                    weightsLicense="CC BY-NC-SA 4.0",
                    attribution="OpenVPI / SingingVocoders",
                    nonCommercialOnly=True,
                ),
            ]
        )
        data["generatedAt"] = "2026-12-18T12:34:56+08:00"
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "model-manifest.json"
            path.write_text(json.dumps(data), encoding="utf-8")
            res = run_cli("verify-model-manifest", "--manifest", str(path))
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("4 pack(s)", res.stdout)

    def test_rejects_duplicate_pack_ids(self) -> None:
        data = sample_model_manifest(
            packs=[
                sample_pack("pitch-fcpe", sha256=VALID_DIGEST_A),
                sample_pack("pitch-fcpe", sha256=VALID_DIGEST_B),
            ]
        )
        with self.assertRaisesRegex(ValueError, "duplicate model pack id"):
            manifest.validate_model_manifest(data)

    def test_rejects_nc_license_when_non_commercial_only_is_false(self) -> None:
        for lic in ("CC BY-NC-SA 4.0", "CC-BY-NC-4.0", "CC BY-NC-ND 4.0", "OpenRAIL-NC", "Custom Non-Commercial"):
            data = sample_model_manifest(
                packs=[sample_pack("pro-midi-game", weightsLicense=lic, nonCommercialOnly=False)]
            )
            with self.subTest(weightsLicense=lic):
                with self.assertRaisesRegex(ValueError, "nonCommercialOnly=true"):
                    manifest.validate_model_manifest(data)

    def test_rejects_invalid_pack_fields(self) -> None:
        bad_cases = [
            ("id", "A-uppercase"),
            ("id", "-leading-dash"),
            ("id", "a"),
            ("id", "a" * 65),
            ("id", "has_underscore"),
            ("version", "v1.0.0"),
            ("version", "01.0.0"),
            ("version", "1.0"),
            ("format", "mlpackage"),
            ("format", "pt"),
            ("sha256", "A" * 64),
            ("sha256", "a" * 63),
            ("sizeBytes", 0),
            ("sizeBytes", -5),
            ("sizeBytes", True),
            ("weightsLicense", ""),
            ("weightsLicense", "   "),
            ("attribution", ""),
            ("minOsVersion", "27"),
            ("minOsVersion", "27.0.1"),
            ("nonCommercialOnly", "true"),
            ("nonCommercialOnly", 1),
        ]
        for field, bad_value in bad_cases:
            data = sample_model_manifest(packs=[sample_pack(**{field: bad_value})])
            with self.subTest(field=field, value=bad_value):
                with self.assertRaises(ValueError):
                    manifest.validate_model_manifest(data)

    def test_rejects_invalid_generated_at_and_extra_keys(self) -> None:
        for bad_ts in ("2026-12-18", "2026-12-18T12:00:00", "2026-12-18 12:00:00Z", "2026-13-01T00:00:00Z"):
            data = sample_model_manifest()
            data["generatedAt"] = bad_ts
            with self.subTest(generatedAt=bad_ts):
                with self.assertRaisesRegex(ValueError, "generatedAt"):
                    manifest.validate_model_manifest(data)

        extra_root = sample_model_manifest()
        extra_root["notes"] = "nope"
        with self.assertRaisesRegex(ValueError, "unexpected field"):
            manifest.validate_model_manifest(extra_root)

        extra_pack = sample_model_manifest(packs=[sample_pack(downloadUrl="https://example.invalid/m")])
        with self.assertRaisesRegex(ValueError, "unexpected field"):
            manifest.validate_model_manifest(extra_pack)


if __name__ == "__main__":
    unittest.main()
