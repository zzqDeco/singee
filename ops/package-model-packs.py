#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Package installed CoreAI `.aimodel` packs into deterministic `.tar.gz` archives
for GitHub Releases (`model-packs-v1`) and print canonical SHA-256 checksums.

Usage:
  python3 ops/package-model-packs.py \
    [--models-dir "~/Library/Application Support/Singee/Models"] \
    [--out-dir ".runtime/release-model-packs"] \
    [--tag model-packs-v1]
"""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import sys
import tarfile

PACK_SPECS: list[tuple[str, str, str]] = [
    ("stem-mdx-inst-hq-3", "1.1.0", "stem_config.json"),
    ("denoise-dfnet3", "1.0.0", "dfnet3_config.json"),
    ("pitch-fcpe", "1.0.0", "fcpe_config.json"),
    ("pitch-voxtune", "1.1.0", "voxtune_config.json"),
    ("mix-voxglue-v4", "0.4.3", "voxglue_config.json"),
    ("mix-voxglue-dfnet3-v4", "0.4.3", "voxglue_config.json"),
]


def canonical_model_sha256(path: pathlib.Path) -> tuple[str, int]:
    """Matches `ModelPackManager.canonicalSHA256AndSize(at:)` in Swift."""
    root = path.resolve()
    h = hashlib.sha256()
    if root.is_file():
        data = root.read_bytes()
        h.update(data)
        return h.hexdigest(), len(data)

    entries: list[tuple[str, pathlib.Path]] = []
    for p in root.rglob("*"):
        if p.name == ".DS_Store" or p.is_symlink() or not p.is_file():
            continue
        rel = p.relative_to(root).as_posix()
        entries.append((rel, p))
    entries.sort(key=lambda item: item[0].encode("utf-8"))

    total = 0
    for rel, fp in entries:
        size = fp.stat().st_size
        h.update(rel.encode("utf-8"))
        h.update(b"\x00")
        h.update(f"{size}\n".encode("utf-8"))
        with fp.open("rb") as f:
            while True:
                chunk = f.read(1024 * 1024)
                if not chunk:
                    break
                h.update(chunk)
                total += len(chunk)
    return h.hexdigest(), total


def _deterministic_filter(info: tarfile.TarInfo) -> tarfile.TarInfo:
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    info.mtime = 1767225600  # 2026-01-01T00:00:00Z
    return info


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--models-dir",
        default=str(pathlib.Path.home() / "Library" / "Application Support" / "Singee" / "Models"),
        help="Directory containing installed Singee CoreAI model packs",
    )
    parser.add_argument(
        "--out-dir",
        default=".runtime/release-model-packs",
        help="Output directory for .tar.gz archives (gitignored under .runtime/)",
    )
    parser.add_argument(
        "--tag",
        default="model-packs-v1",
        help="GitHub Release tag for upload command suggestion",
    )
    args = parser.parse_args()

    models_dir = pathlib.Path(args.models_dir).expanduser().resolve()
    out_dir = pathlib.Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    summary: list[dict[str, object]] = []
    archives: list[pathlib.Path] = []

    for pack_id, version, cfg_name in PACK_SPECS:
        pack_dir = models_dir / pack_id
        model_path = pack_dir / "model.aimodel"
        if not model_path.exists():
            print(f"[skip] {pack_id}: not found at {model_path}", file=sys.stderr)
            continue

        model_sha, model_bytes = canonical_model_sha256(model_path)
        archive_path = out_dir / f"{pack_id}-{version}-coreai.tar.gz"
        with tarfile.open(archive_path, "w:gz", format=tarfile.USTAR_FORMAT) as tf:
            tf.add(model_path, arcname="model.aimodel", filter=_deterministic_filter)
            cfg_path = pack_dir / cfg_name
            if cfg_path.is_file():
                tf.add(cfg_path, arcname=cfg_name, filter=_deterministic_filter)

        archive_sha = hashlib.sha256(archive_path.read_bytes()).hexdigest()
        archive_bytes = archive_path.stat().st_size
        archives.append(archive_path)
        summary.append(
            {
                "id": pack_id,
                "version": version,
                "archive": archive_path.name,
                "archive_bytes": archive_bytes,
                "archive_sha256": archive_sha,
                "canonical_model_sha256": model_sha,
                "canonical_model_bytes": model_bytes,
            }
        )
        print(
            f"[ok] {archive_path.name} ({archive_bytes / (1024 * 1024):.2f} MiB) | "
            f"model_sha256={model_sha}"
        )

    manifest_out = out_dir / "release-checksums.json"
    manifest_out.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

    if archives:
        asset_args = " ".join(f'"{p}"' for p in archives)
        print("\nSuggested GitHub Release upload command:")
        print(
            f'  gh release create {args.tag} {asset_args} "{manifest_out}" '
            f'--title "Singee Optional CoreAI Model Packs ({args.tag})" '
            f'--notes "Optional on-device CoreAI model packs (SHA-256 verified; non-commercial packs require explicit in-app license acceptance)."'
        )
    else:
        print("No installed model packs found to package.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
