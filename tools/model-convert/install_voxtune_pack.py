#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Stage and optionally install a pre-exported `pitch-voxtune` (`VoxTune v1.1`) Apple CoreAI
(`.aimodel`) pack into `.runtime/models/pitch-voxtune/` and optionally into
`~/Library/Application Support/Singee/Models/pitch-voxtune/`.

Weights are NEVER committed to Git. `VoxTune v1.1` weights are licensed under
`CC BY-NC-SA 4.0` (non-commercial only); unless `--accept-license` is passed explicitly,
installed packs default to `licenseAccepted=false` so Singee prompts the user to review and
accept the license before first use.

Example:
  .runtime/ml-venv/bin/python tools/model-convert/install_voxtune_pack.py \
      --source-dir /path/to/coreai_pack --install --accept-license
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path
from typing import Any

PACK_ID = "pitch-voxtune"
DEFAULT_PACK_VERSION = "2.3.1"
V1_1_EXPECTED_CANONICAL_SHA256 = "e9977e62033f80d00875144ffed4eb7c2d756e9b67cf20f0a955dc73d4fa1063"
V2_3_1_EXPECTED_CANONICAL_SHA256 = "d2de50bc353e816e7939a148972a7c02090982bfbb5bc4813f40cf961675e4cb"
EXPECTED_CANONICAL_SHA256_BY_VERSION = {
    "1.1.0": V1_1_EXPECTED_CANONICAL_SHA256,
    "2.3.1": V2_3_1_EXPECTED_CANONICAL_SHA256,
}
WEIGHTS_LICENSE = "CC BY-NC-SA 4.0"


def _attribution_for_version(version: str) -> str:
    label = version if version == "2.3.1" else (version.rsplit(".", 1)[0] if version.count(".") >= 2 else version)
    return (
        f"VoxTune v{label} (Apache-2.0 code); weights trained on GTSinger / OpenSinger / "
        "M4Singer / VocalSet / Vocadito (CC BY-NC-SA 4.0, non-commercial only)"
    )


def canonical_sha256_and_size(path: Path) -> tuple[str, int]:
    """Matches `ModelPackManager.canonicalSHA256AndSize(at:)` in SingeeAssets."""
    digest = hashlib.sha256()
    if path.is_file():
        size = 0
        with path.open("rb") as handle:
            while chunk := handle.read(1024 * 1024):
                digest.update(chunk)
                size += len(chunk)
        return digest.hexdigest(), size

    if not path.is_dir():
        raise FileNotFoundError(f"Expected file or directory at {path}")

    entries: list[tuple[str, Path]] = []
    for child in path.rglob("*"):
        if not child.is_file() or child.name == ".DS_Store" or child.is_symlink():
            continue
        rel = child.relative_to(path).as_posix()
        entries.append((rel, child))
    entries.sort(key=lambda item: item[0].encode("utf-8"))

    total_size = 0
    for rel, child in entries:
        file_size = child.stat().st_size
        total_size += file_size
        digest.update(rel.encode("utf-8"))
        digest.update(b"\x00")
        digest.update(f"{file_size}\n".encode("utf-8"))
        with child.open("rb") as handle:
            while chunk := handle.read(1024 * 1024):
                digest.update(chunk)
    return digest.hexdigest(), total_size


def default_install_root() -> Path:
    return Path.home() / "Library" / "Application Support" / "Singee" / "Models"


def atomic_copy_dir(src_model: Path, src_config: Path | None, dest_dir: Path, meta: dict[str, Any], manifest: dict[str, Any]) -> None:
    dest_dir.parent.mkdir(parents=True, exist_ok=True)
    tmp_dir = Path(tempfile.mkdtemp(prefix=f".{dest_dir.name}.", dir=str(dest_dir.parent)))
    os.chmod(tmp_dir, 0o755)
    try:
        dst_model = tmp_dir / "model.aimodel"
        if src_model.is_dir():
            shutil.copytree(src_model, dst_model)
        else:
            shutil.copy2(src_model, dst_model)
        if src_config is not None and src_config.is_file():
            shutil.copy2(src_config, tmp_dir / "voxtune_config.json")
        (tmp_dir / "pack_meta.json").write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
        (tmp_dir / "model-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

        backup_dir: Path | None = None
        if dest_dir.exists():
            backup_dir = Path(tempfile.mkdtemp(prefix=f".{dest_dir.name}.bak.", dir=str(dest_dir.parent)))
            shutil.rmtree(backup_dir)
            os.replace(dest_dir, backup_dir)
        try:
            os.replace(tmp_dir, dest_dir)
        except Exception:
            if backup_dir is not None and backup_dir.exists() and not dest_dir.exists():
                os.replace(backup_dir, dest_dir)
            raise
        if backup_dir is not None and backup_dir.exists():
            shutil.rmtree(backup_dir, ignore_errors=True)
    except Exception:
        shutil.rmtree(tmp_dir, ignore_errors=True)
        raise


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--source-dir",
        type=Path,
        default=Path(".runtime/models/pitch-voxtune"),
        help="Directory containing exported `model.aimodel` and `voxtune_config.json`.",
    )
    parser.add_argument(
        "--stage-dir",
        type=Path,
        default=Path(".runtime/models/pitch-voxtune"),
        help="Gitignored workspace staging directory (default: .runtime/models/pitch-voxtune).",
    )
    parser.add_argument(
        "--expected-sha256",
        default=None,
        help="Expected canonical SHA-256 of `model.aimodel` (defaults to pinned SHA for known versions 1.1.0/2.3.1; pass empty string to skip check).",
    )
    parser.add_argument(
        "--install",
        action="store_true",
        help="Also install atomically into ~/Library/Application Support/Singee/Models/pitch-voxtune/.",
    )
    parser.add_argument(
        "--install-root",
        type=Path,
        default=default_install_root(),
        help="Override target Singee Models directory when --install is set.",
    )
    parser.add_argument(
        "--accept-license",
        action="store_true",
        help="Mark CC BY-NC-SA 4.0 licenseAccepted=true in pack_meta.json.",
    )
    args = parser.parse_args()

    source_dir = args.source_dir.expanduser().resolve()
    src_model = source_dir / "model.aimodel"
    if not src_model.exists():
        raise SystemExit(f"Missing model.aimodel at {src_model}")
    src_config = source_dir / "voxtune_config.json"
    if not src_config.is_file():
        src_config = None

    pack_version = DEFAULT_PACK_VERSION
    if src_config is not None:
        try:
            cfg_obj = json.loads(src_config.read_text(encoding="utf-8"))
            mv = str(cfg_obj.get("modelVersion", "")).strip()
            if mv:
                pack_version = mv
        except (OSError, json.JSONDecodeError):
            pass
    attribution = _attribution_for_version(pack_version)

    sha256, size_bytes = canonical_sha256_and_size(src_model)
    if args.expected_sha256 is None:
        expected = EXPECTED_CANONICAL_SHA256_BY_VERSION.get(pack_version, "")
    else:
        expected = args.expected_sha256.strip().lower()
    if expected and sha256 != expected:
        raise SystemExit(
            f"Canonical SHA-256 mismatch for {src_model}:\n"
            f"  expected: {expected}\n"
            f"  actual:   {sha256}"
        )

    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    pack_meta: dict[str, Any] = {
        "id": PACK_ID,
        "version": pack_version,
        "sha256": sha256,
        "sizeBytes": size_bytes,
        "licenseAccepted": bool(args.accept_license),
        "acceptedAt": now_iso if args.accept_license else None,
        "weightsLicense": WEIGHTS_LICENSE,
        "attribution": attribution,
    }
    manifest: dict[str, Any] = {
        "schemaVersion": 1,
        "generatedAt": now_iso,
        "packs": [
            {
                "id": PACK_ID,
                "version": pack_version,
                "format": "aimodel",
                "sha256": sha256,
                "sizeBytes": size_bytes,
                "weightsLicense": WEIGHTS_LICENSE,
                "attribution": attribution,
                "minOsVersion": "27.0",
                "nonCommercialOnly": True,
            }
        ],
    }

    stage_dir = args.stage_dir.expanduser().resolve()
    if stage_dir != source_dir:
        atomic_copy_dir(src_model, src_config, stage_dir, pack_meta, manifest)
    else:
        (stage_dir / "pack_meta.json").write_text(json.dumps(pack_meta, indent=2) + "\n", encoding="utf-8")
        (stage_dir / "model-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"Staged CoreAI pack: {stage_dir}")
    print(f"  sha256:    {sha256}")
    print(f"  sizeBytes: {size_bytes} ({size_bytes / (1024 * 1024):.2f} MiB)")

    if args.install:
        install_dir = args.install_root.expanduser().resolve() / PACK_ID
        atomic_copy_dir(stage_dir / "model.aimodel", stage_dir / "voxtune_config.json", install_dir, pack_meta, manifest)
        print(f"Installed CoreAI pack: {install_dir} (licenseAccepted={bool(args.accept_license)})")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
