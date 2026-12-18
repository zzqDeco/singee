#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Convert an upstream MDX-Net ONNX vocal/instrumental separation checkpoint
into a Singee optional Apple CoreAI (`.aimodel`) model pack.

Default preset: `stem-mdx-inst-hq-3` (`UVR-MDX-NET-Inst_HQ_3.onnx`).
Weights are NEVER committed to Git; write outputs under `.runtime/` or outside
the repository (or pass `--install` to copy into `~/Library/Application Support/Singee/Models/`).

Example:
  uv venv --python 3.11 .runtime/ml-venv
  uv pip install --python .runtime/ml-venv/bin/python \\
    coreai-core coreai-torch torch numpy onnx onnx2torch
  .runtime/ml-venv/bin/python tools/model-convert/convert_mdx_to_coreai.py --install
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

PRESETS: dict[str, dict[str, Any]] = {
    "stem-mdx-inst-hq-3": {
        "version": "1.1.0",
        "onnx_filename": "UVR-MDX-NET-Inst_HQ_3.onnx",
        "onnx_url": (
            "https://github.com/TRvlvr/model_repo/releases/download/"
            "all_public_uvr_models/UVR-MDX-NET-Inst_HQ_3.onnx"
        ),
        "onnx_sha256": "317554b07fe1ea5279a77f2b1520a41ea4b93432560c4ffd08792c30fddf9adc",
        "n_fft": 6144,
        "hop_length": 1024,
        "dim_f": 3072,
        "dim_t": 256,
        "sample_rate_hz": 44100,
        "compensate": 1.022,
        "primary_stem": "Instrumental",
        "weights_license": (
            "Upstream UVR / KUIELab MDX-Net (MIT code; verify UVR weight terms "
            "before commercial redistribution)"
        ),
        "attribution": (
            "KUIELab & Woosung Choi (MDX-Net, MIT); "
            "Anjok07 / Ultimate Vocal Remover (UVR-MDX-NET-Inst_HQ_3)"
        ),
        "non_commercial_only": True,
    },
}

DEFAULT_INPUT_NAME = "spectrogram"
DEFAULT_OUTPUT_NAME = "instrumental"
DEFAULT_FUNCTION_NAME = "main"


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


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
        if not child.is_file() or child.name == ".DS_Store":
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


def download_file(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".tmp")
    try:
        subprocess.run(
            ["curl", "-fL", "--progress-bar", "-o", str(tmp), url],
            check=True,
        )
        os.replace(tmp, dest)
    finally:
        if tmp.exists():
            tmp.unlink()


def ensure_onnx(preset: dict[str, Any], onnx_arg: Path | None, cache_dir: Path) -> Path:
    if onnx_arg is not None:
        onnx_path = onnx_arg.expanduser().resolve()
        if not onnx_path.is_file():
            raise SystemExit(f"ONNX file not found: {onnx_path}")
    else:
        onnx_path = (cache_dir / preset["onnx_filename"]).resolve()
        if not onnx_path.is_file():
            print(f"Downloading {preset['onnx_filename']}...")
            download_file(preset["onnx_url"], onnx_path)

    expected = preset.get("onnx_sha256")
    if expected:
        actual = sha256_file(onnx_path)
        if actual != expected:
            raise SystemExit(
                f"SHA-256 mismatch for {onnx_path.name}: expected {expected}, got {actual}"
            )
        print(f"Verified ONNX SHA-256: {actual}")
    return onnx_path


def convert_to_aimodel(
    onnx_path: Path,
    aimodel_path: Path,
    *,
    dim_f: int,
    dim_t: int,
    input_name: str,
    output_name: str,
    function_name: str,
    precision: str = "fp16",
) -> None:
    import onnx2torch
    import torch
    from coreai_torch import TorchConverter, get_decomp_table

    class _FP16CoreWrapper(torch.nn.Module):
        """Runs the MDX-Net backbone in float16 (unlocking the 16-core Apple Neural
        Engine and halving weight size) while keeping external I/O float32."""

        def __init__(self, inner: torch.nn.Module) -> None:
            super().__init__()
            self.inner = inner.half()

        def forward(self, x: torch.Tensor) -> torch.Tensor:
            return self.inner(x.to(torch.float16)).to(torch.float32)

    print(f"Loading ONNX via onnx2torch: {onnx_path.name}")
    pt_model = onnx2torch.convert(str(onnx_path)).eval()
    if precision == "fp16":
        model_to_export: torch.nn.Module = _FP16CoreWrapper(pt_model).eval()
    elif precision == "fp32":
        model_to_export = pt_model
    else:
        raise ValueError(f"Unsupported precision: {precision}")

    example = torch.zeros((1, 4, dim_f, dim_t), dtype=torch.float32)

    # Trace symbolically via torch.export (do not run eager CPU FP16 Conv2d forward).
    print(f"Exporting PyTorch graph ({precision}, torch.export + CoreAI decompositions)...")
    exported = torch.export.export(model_to_export, (example,)).run_decompositions(
        get_decomp_table()
    )

    print(f"Converting to Apple CoreAI (.aimodel, {precision}, minimum OS 27)...")
    converter = TorchConverter()
    converter.add_exported_program(
        exported,
        input_names=[input_name],
        output_names=[output_name],
        entrypoint_name=function_name,
    )
    program = converter.to_coreai()

    if aimodel_path.exists():
        if aimodel_path.is_dir():
            shutil.rmtree(aimodel_path)
        else:
            aimodel_path.unlink()
    program.save_asset(aimodel_path.resolve())


def default_install_root() -> Path:
    return Path.home() / "Library" / "Application Support" / "Singee" / "Models"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--preset",
        choices=sorted(PRESETS.keys()),
        default="stem-mdx-inst-hq-3",
        help="Built-in MDX-Net preset to convert.",
    )
    parser.add_argument(
        "--onnx",
        type=Path,
        default=None,
        help="Path to a pre-downloaded ONNX checkpoint (skips download).",
    )
    parser.add_argument(
        "--cache-dir",
        type=Path,
        default=Path(".runtime/models"),
        help="Directory for caching the downloaded ONNX file.",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=None,
        help="Destination directory for the converted model pack (defaults to .runtime/models/<preset>).",
    )
    parser.add_argument(
        "--precision",
        choices=["fp16", "fp32"],
        default="fp16",
        help="Weight/compute precision inside the exported CoreAI model (default: fp16 for ANE acceleration).",
    )
    parser.add_argument(
        "--install",
        action="store_true",
        help="Also install the pack atomically into ~/Library/Application Support/Singee/Models/<preset>.",
    )
    parser.add_argument(
        "--accept-license",
        action="store_true",
        help="Record licenseAccepted=true in pack_meta.json (by default false so the app prompts once).",
    )
    parser.add_argument(
        "--reset-license",
        action="store_true",
        help="When used with --install, do not preserve an existing licenseAccepted=true decision.",
    )
    args = parser.parse_args()

    preset = PRESETS[args.preset]
    out_dir = (args.output_dir or (args.cache_dir / args.preset)).expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    onnx_path = ensure_onnx(preset, args.onnx, args.cache_dir.expanduser().resolve())
    aimodel_path = out_dir / "model.aimodel"

    convert_to_aimodel(
        onnx_path,
        aimodel_path,
        dim_f=preset["dim_f"],
        dim_t=preset["dim_t"],
        input_name=DEFAULT_INPUT_NAME,
        output_name=DEFAULT_OUTPUT_NAME,
        function_name=DEFAULT_FUNCTION_NAME,
        precision=args.precision,
    )

    digest, total_bytes = canonical_sha256_and_size(aimodel_path)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    stem_config = {
        "nFft": preset["n_fft"],
        "hopLength": preset["hop_length"],
        "dimF": preset["dim_f"],
        "dimT": preset["dim_t"],
        "sampleRateHz": preset["sample_rate_hz"],
        "compensate": preset["compensate"],
        "primaryStem": preset["primary_stem"],
        "inputName": DEFAULT_INPUT_NAME,
        "outputName": DEFAULT_OUTPUT_NAME,
        "functionName": DEFAULT_FUNCTION_NAME,
    }
    (out_dir / "stem_config.json").write_text(
        json.dumps(stem_config, indent=2) + "\n", encoding="utf-8"
    )

    pack_meta = {
        "id": args.preset,
        "version": preset["version"],
        "sha256": digest,
        "sizeBytes": total_bytes,
        "licenseAccepted": bool(args.accept_license),
        "acceptedAt": now_iso if args.accept_license else None,
        "weightsLicense": preset["weights_license"],
        "attribution": preset["attribution"],
    }
    (out_dir / "pack_meta.json").write_text(
        json.dumps(pack_meta, indent=2) + "\n", encoding="utf-8"
    )

    manifest = {
        "schemaVersion": 1,
        "generatedAt": now_iso,
        "packs": [
            {
                "id": args.preset,
                "version": preset["version"],
                "format": "aimodel",
                "sha256": digest,
                "sizeBytes": total_bytes,
                "weightsLicense": preset["weights_license"],
                "attribution": preset["attribution"],
                "minOsVersion": "27.0",
                "nonCommercialOnly": bool(preset["non_commercial_only"]),
            }
        ],
    }
    manifest_path = out_dir / "model-manifest.json"
    manifest_path.write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )

    print(f"Pack written: {out_dir}")
    print(f"  canonical sha256: {digest}")
    print(f"  sizeBytes:        {total_bytes} ({total_bytes / (1024 * 1024):.2f} MiB)")

    if args.install:
        install_root = default_install_root()
        install_root.mkdir(parents=True, exist_ok=True)
        install_dir = install_root / args.preset
        installed_pack_meta = dict(pack_meta)
        preserved_license = False
        if not args.reset_license and not args.accept_license:
            existing_meta_path = install_dir / "pack_meta.json"
            if existing_meta_path.is_file():
                try:
                    existing_meta = json.loads(existing_meta_path.read_text(encoding="utf-8"))
                except (OSError, json.JSONDecodeError):
                    existing_meta = None
                if (
                    isinstance(existing_meta, dict)
                    and existing_meta.get("id") == args.preset
                    and existing_meta.get("licenseAccepted") is True
                ):
                    installed_pack_meta["licenseAccepted"] = True
                    installed_pack_meta["acceptedAt"] = existing_meta.get("acceptedAt") or now_iso
                    preserved_license = True
        if install_dir.resolve() != out_dir:
            tmp_dir = Path(tempfile.mkdtemp(prefix=f".{args.preset}.tmp.", dir=install_root))
            try:
                for item in ("model.aimodel", "stem_config.json", "model-manifest.json"):
                    src = out_dir / item
                    dst = tmp_dir / item
                    if src.is_dir():
                        shutil.copytree(src, dst)
                    else:
                        shutil.copy2(src, dst)
                (tmp_dir / "pack_meta.json").write_text(
                    json.dumps(installed_pack_meta, indent=2) + "\n", encoding="utf-8"
                )
                if install_dir.exists():
                    shutil.rmtree(install_dir)
                os.chmod(tmp_dir, 0o755)
                os.replace(tmp_dir, install_dir)
            except BaseException:
                if tmp_dir.exists():
                    shutil.rmtree(tmp_dir)
                raise
        print(f"Installed to: {install_dir}")
        if preserved_license:
            print("Preserved existing licenseAccepted=true from previous installation.")
        elif not args.accept_license:
            print("Note: licenseAccepted=false; review and accept the license once inside Singee.")

    return 0


if __name__ == "__main__":
    sys.exit(main())
