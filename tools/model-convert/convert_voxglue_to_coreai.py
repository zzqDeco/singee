#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Convert trained VoxGlue v4 PyTorch checkpoints (or ONNX exports) into Singee
optional Apple 27 CoreAI (`.aimodel`) model packs.

Presets:
  - `mix-voxglue-v4`         (general dry vocal profile)
  - `mix-voxglue-dfnet3-v4`  (DeepFilterNet3-cleaned vocal profile)

Weights are NEVER committed to Git; outputs default to `.runtime/models/<preset>/`
and can be installed atomically into `~/Library/Application Support/Singee/Models/<preset>/`
via `--install`.
"""

from __future__ import annotations

import argparse
import copy
import datetime as dt
import hashlib
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path
from typing import Any

DEFAULT_VOCAL_EQ_CENTERS_HZ: list[float] = [
    80.0,
    140.0,
    250.0,
    420.0,
    700.0,
    1150.0,
    1850.0,
    2900.0,
    4500.0,
    7000.0,
    10500.0,
    14000.0,
]

DEFAULT_BGM_MID_CUT_CENTERS_HZ: list[float] = [
    280.0,
    460.0,
    750.0,
    1200.0,
    1950.0,
    3000.0,
    4400.0,
    6000.0,
]

INPUT_NAME = "features"
OUTPUT_NAMES = ["rider_db", "vocal_eq_db", "bgm_mid_cut_db", "global_params"]
FUNCTION_NAME = "main"

WEIGHTS_LICENSE = "CC BY-NC-SA 4.0"
WEIGHTS_ATTRIBUTION = (
    "VoxGlue v4.3 (Apache-2.0 code); weights trained on MUSDB18-HQ / MedleyDB / MoisesDB "
    "(CC BY-NC-SA 4.0, non-commercial only)"
)
WEIGHTS_ATTRIBUTION_DFNET3 = (
    "VoxGlue v4.3 (Apache-2.0 code); weights trained on MUSDB18-HQ / MedleyDB / MoisesDB "
    "with DFNet3 vocal profile (CC BY-NC-SA 4.0, non-commercial only)"
)

PRESETS: dict[str, dict[str, Any]] = {
    "mix-voxglue-v4": {
        "version": "0.4.3",
        "vocal_profile": "general",
        "weights_license": WEIGHTS_LICENSE,
        "attribution": WEIGHTS_ATTRIBUTION,
        "non_commercial_only": True,
    },
    "mix-voxglue-dfnet3-v4": {
        "version": "0.4.3",
        "vocal_profile": "dfnet3",
        "weights_license": WEIGHTS_LICENSE,
        "attribution": WEIGHTS_ATTRIBUTION_DFNET3,
        "non_commercial_only": True,
    },
}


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


def default_install_root() -> Path:
    return Path.home() / "Library" / "Application Support" / "Singee" / "Models"


def default_voxglue_repo() -> Path:
    return Path(__file__).resolve().parents[3] / "voxglue"


def build_runtime_config(
    pack_id: str,
    preset: dict[str, Any],
    *,
    raw_cfg: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Builds the runtime `voxglue_config.json` consumed by Apple CoreAI and Android ONNX engines."""
    base: dict[str, Any] = dict(raw_cfg) if raw_cfg else {}
    out_cfg: dict[str, Any] = {
        "schemaVersion": int(base.get("schemaVersion", 1)),
        "packId": pack_id,
        "version": str(base.get("version", preset["version"])),
        "arch": str(base.get("arch", "v4_moe")),
        "featureSet": str(base.get("featureSet", "v4")),
        "consoleVersion": int(base.get("consoleVersion", 4)),
        "inferMoeTau": float(base.get("inferMoeTau", 0.12)),
        "preAnchorVocalLufs": bool(base.get("preAnchorVocalLufs", False)),
        "preAnchorTargetDb": float(base.get("preAnchorTargetDb", -1.5)),
        "activeVP90": bool(base.get("activeVP90", False)),
        "voicedMaskingCtx": bool(base.get("voicedMaskingCtx", False)),
        "smoothOutputLpf": bool(base.get("smoothOutputLpf", False)),
        "consoleV43": bool(base.get("consoleV43", False)),
        "expertDynamicsSkip": bool(base.get("expertDynamicsSkip", False)),
        "globalMaskingSkip": bool(base.get("globalMaskingSkip", False)),
        "voicedGatedRider": bool(base.get("voicedGatedRider", False)),
        "softplusBgmCarver": bool(base.get("softplusBgmCarver", False)),
        "useRefStream": bool(base.get("useRefStream", False)),
        "numExperts": int(base.get("numExperts", 4)),
        "numSpaceExperts": int(base.get("numSpaceExperts", 0)),
        "numGlobalParams": int(base.get("numGlobalParams", 13 if int(base.get("consoleVersion", 4)) >= 5 else 10)),
        "phraseRiderMaxDb": float(base.get("phraseRiderMaxDb", 0.0)),
        "timeVaryingRouter": bool(base.get("timeVaryingRouter", False)),
        "vocalProfile": str(base.get("vocalProfile", preset["vocal_profile"])),
        "sampleRateHz": int(base.get("sampleRateHz", 48_000)),
        "nFft": int(base.get("nFft", 2048)),
        "hopLength": int(base.get("hopLength", 960)),
        "frameRateHz": float(base.get("frameRateHz", 50.0)),
        "windowFrames": int(base.get("windowFrames", 500)),
        "overlapFrames": int(base.get("overlapFrames", 100)),
        "numErbBands": int(base.get("numErbBands", 64)),
        "bgmMidErbBands": int(base.get("bgmMidErbBands", 48)),
        "bgmSideErbBands": int(base.get("bgmSideErbBands", 48)),
        "inputFeatureDim": int(base.get("inputFeatureDim", 171)),
        "inputTensorName": INPUT_NAME,
        "inputShape": [1, int(base.get("windowFrames", 500)), int(base.get("inputFeatureDim", 171))],
        "riderOutputName": OUTPUT_NAMES[0],
        "vocalEqOutputName": OUTPUT_NAMES[1],
        "bgmMidCutOutputName": OUTPUT_NAMES[2],
        "globalParamsOutputName": OUTPUT_NAMES[3],
        "functionName": FUNCTION_NAME,
        "vocalEqFrames": int(base.get("vocalEqFrames", 25)),
        "vocalEqPoolFactor": int(base.get("vocalEqPoolFactor", 20)),
        "vocalEqCentersHz": list(base.get("vocalEqCentersHz", DEFAULT_VOCAL_EQ_CENTERS_HZ)),
        "bgmMidCutCentersHz": list(base.get("bgmMidCutCentersHz", DEFAULT_BGM_MID_CUT_CENTERS_HZ)),
    }
    if "outputRanges" in base:
        out_cfg["outputRanges"] = base["outputRanges"]
    return out_cfg


def _load_pytorch_model_from_checkpoint(
    checkpoint_path: Path,
    config_yaml: Path,
    voxglue_repo: Path,
) -> tuple[Any, dict[str, Any]]:
    import torch

    src_dir = voxglue_repo / "src"
    if not src_dir.is_dir():
        raise SystemExit(
            f"VoxGlue source directory not found at {src_dir}. "
            "Pass --voxglue-repo <path> or --onnx <model.onnx>."
        )
    if str(src_dir) not in sys.path:
        sys.path.insert(0, str(src_dir))

    from voxglue.config import VoxGlueConfig
    from voxglue.model import build_voxglue_model

    cfg = VoxGlueConfig.from_yaml(config_yaml)
    model = build_voxglue_model(cfg).to("cpu").eval()
    ckpt = torch.load(str(checkpoint_path), map_location="cpu", weights_only=False)
    state = ckpt.get("model_state_dict", ckpt)
    model.load_state_dict(state)

    with tempfile.TemporaryDirectory() as tmp:
        tmp_json = Path(tmp) / "voxglue_config.json"
        cfg.to_runtime_json(tmp_json)
        runtime_cfg = json.loads(tmp_json.read_text(encoding="utf-8"))
    return model, runtime_cfg


def _load_pytorch_model_from_onnx(onnx_path: Path) -> tuple[Any, dict[str, Any] | None]:
    import onnx2torch

    pt_model = onnx2torch.convert(str(onnx_path)).eval()
    sibling_cfg = onnx_path.parent / "voxglue_config.json"
    raw_cfg = json.loads(sibling_cfg.read_text(encoding="utf-8")) if sibling_cfg.is_file() else None
    return pt_model, raw_cfg


def convert_to_aimodel(
    pt_model: Any,
    aimodel_path: Path,
    *,
    window_frames: int,
    feature_dim: int,
    precision: str = "fp16",
    verify_parity: bool = True,
) -> dict[str, float]:
    import torch
    from coreai_torch import TorchConverter, get_decomp_table

    class _FP16CoreWrapper(torch.nn.Module):
        """Runs VoxGlue v4 in float16 (ANE/GPU acceleration & half size) with float32 I/O."""

        def __init__(self, inner: torch.nn.Module) -> None:
            super().__init__()
            self.inner = inner.half()

        def forward(
            self, features: torch.Tensor
        ) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor]:
            out = self.inner(features.to(torch.float16))
            return tuple(t.to(torch.float32) for t in out)  # type: ignore[return-value]

    parity_diffs: dict[str, float] = {}
    if precision == "fp16":
        fp32_copy = copy.deepcopy(pt_model).eval()
        wrapper: torch.nn.Module = _FP16CoreWrapper(copy.deepcopy(pt_model)).eval()
        if verify_parity:
            torch.manual_seed(20261226)
            probe = torch.randn((1, window_frames, feature_dim), dtype=torch.float32) * 0.5
            with torch.no_grad():
                ref_outs = fp32_copy(probe)
                fp16_outs = wrapper(probe)
            for name, ref_t, f16_t in zip(OUTPUT_NAMES, ref_outs, fp16_outs):
                diff = float((ref_t - f16_t).abs().max().item())
                parity_diffs[name] = diff
                if diff > 0.05:
                    raise RuntimeError(
                        f"FP16 parity error on '{name}' exceeded tolerance: max_abs_diff={diff:.6f} > 0.05"
                    )
        model_to_export = wrapper
    elif precision == "fp32":
        model_to_export = pt_model.eval()
    else:
        raise ValueError(f"Unsupported precision: {precision}")

    example = torch.zeros((1, window_frames, feature_dim), dtype=torch.float32)
    print(f"Exporting VoxGlue v4 PyTorch graph ({precision}, torch.export + CoreAI decompositions)...")
    exported = torch.export.export(model_to_export, (example,)).run_decompositions(
        get_decomp_table()
    )

    print(f"Converting to Apple 27 CoreAI (.aimodel, {precision}, minimum OS 27)...")
    converter = TorchConverter()
    converter.add_exported_program(
        exported,
        input_names=[INPUT_NAME],
        output_names=OUTPUT_NAMES,
        entrypoint_name=FUNCTION_NAME,
    )
    program = converter.to_coreai()

    if aimodel_path.exists():
        if aimodel_path.is_dir():
            shutil.rmtree(aimodel_path)
        else:
            aimodel_path.unlink()
    program.save_asset(aimodel_path.resolve())
    return parity_diffs


def install_pack_atomically(
    pack_id: str,
    out_dir: Path,
    pack_meta: dict[str, Any],
    now_iso: str,
    *,
    accept_license: bool,
    reset_license: bool,
) -> tuple[Path, bool]:
    install_root = default_install_root()
    install_root.mkdir(parents=True, exist_ok=True)
    install_dir = install_root / pack_id
    installed_pack_meta = dict(pack_meta)
    preserved_license = False

    if not reset_license and not accept_license:
        existing_meta_path = install_dir / "pack_meta.json"
        if existing_meta_path.is_file():
            try:
                existing_meta = json.loads(existing_meta_path.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                existing_meta = None
            if (
                isinstance(existing_meta, dict)
                and existing_meta.get("id") == pack_id
                and existing_meta.get("licenseAccepted") is True
            ):
                installed_pack_meta["licenseAccepted"] = True
                installed_pack_meta["acceptedAt"] = existing_meta.get("acceptedAt") or now_iso
                preserved_license = True

    if install_dir.resolve() != out_dir.resolve():
        tmp_dir = Path(tempfile.mkdtemp(prefix=f".{pack_id}.tmp.", dir=install_root))
        try:
            for item in ("model.aimodel", "voxglue_config.json", "model-manifest.json"):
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
    return install_dir, preserved_license


def convert_single_preset(
    pack_id: str,
    *,
    checkpoint: Path | None,
    config_yaml: Path | None,
    onnx_path: Path | None,
    voxglue_repo: Path,
    out_dir: Path,
    precision: str,
    install: bool,
    accept_license: bool,
    reset_license: bool,
    skip_parity: bool,
) -> Path:
    preset = PRESETS[pack_id]
    out_dir = out_dir.expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    if checkpoint is not None:
        if config_yaml is None:
            candidate = checkpoint.parent / "config_used.yaml"
            if candidate.is_file():
                config_yaml = candidate
            else:
                raise SystemExit(f"--config is required when config_used.yaml is not beside {checkpoint}")
        pt_model, raw_cfg = _load_pytorch_model_from_checkpoint(
            checkpoint.expanduser().resolve(),
            config_yaml.expanduser().resolve(),
            voxglue_repo.expanduser().resolve(),
        )
    elif onnx_path is not None:
        pt_model, raw_cfg = _load_pytorch_model_from_onnx(onnx_path.expanduser().resolve())
    else:
        raise SystemExit(
            f"Pass --checkpoint <best.pt> (with --config) or --onnx <model.onnx> for {pack_id}."
        )

    runtime_cfg = build_runtime_config(pack_id, preset, raw_cfg=raw_cfg)
    aimodel_path = out_dir / "model.aimodel"

    parity_diffs = convert_to_aimodel(
        pt_model,
        aimodel_path,
        window_frames=int(runtime_cfg["windowFrames"]),
        feature_dim=int(runtime_cfg["inputFeatureDim"]),
        precision=precision,
        verify_parity=not skip_parity,
    )

    digest, total_bytes = canonical_sha256_and_size(aimodel_path)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    (out_dir / "voxglue_config.json").write_text(
        json.dumps(runtime_cfg, indent=2) + "\n", encoding="utf-8"
    )

    pack_meta = {
        "id": pack_id,
        "version": runtime_cfg["version"],
        "sha256": digest,
        "sizeBytes": total_bytes,
        "licenseAccepted": bool(accept_license),
        "acceptedAt": now_iso if accept_license else None,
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
                "id": pack_id,
                "version": runtime_cfg["version"],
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
    (out_dir / "model-manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )

    print(f"Pack written: {out_dir}")
    print(f"  canonical sha256: {digest}")
    print(f"  sizeBytes:        {total_bytes} ({total_bytes / (1024 * 1024):.2f} MiB)")
    if parity_diffs:
        diff_summary = ", ".join(f"{k}={v:.5f}" for k, v in parity_diffs.items())
        print(f"  FP16 vs FP32 max: {diff_summary}")

    if install:
        install_dir, preserved_license = install_pack_atomically(
            pack_id,
            out_dir,
            pack_meta,
            now_iso,
            accept_license=accept_license,
            reset_license=reset_license,
        )
        print(f"Installed to: {install_dir}")
        if preserved_license:
            print("Preserved existing licenseAccepted=true from previous installation.")
        elif not accept_license:
            print("Note: licenseAccepted=false; review and accept the license once inside Singee.")

    return out_dir


def main() -> int:
    os.environ.setdefault("OMP_NUM_THREADS", "1")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--preset",
        choices=["mix-voxglue-v4", "mix-voxglue-dfnet3-v4", "all"],
        default="mix-voxglue-v4",
        help="VoxGlue v4 preset(s) to convert.",
    )
    parser.add_argument(
        "--checkpoint",
        type=Path,
        default=None,
        help="Path to best.pt checkpoint (single-preset mode).",
    )
    parser.add_argument(
        "--config",
        type=Path,
        default=None,
        help="Path to config_used.yaml (defaults to sibling of --checkpoint).",
    )
    parser.add_argument(
        "--onnx",
        type=Path,
        default=None,
        help="Optional ONNX export path (alternative to --checkpoint).",
    )
    parser.add_argument(
        "--general-checkpoint",
        type=Path,
        default=None,
        help="General v4 best.pt checkpoint (used when --preset all).",
    )
    parser.add_argument(
        "--general-config",
        type=Path,
        default=None,
        help="General v4 config_used.yaml (used when --preset all).",
    )
    parser.add_argument(
        "--dfnet3-checkpoint",
        type=Path,
        default=None,
        help="DFNet3 v4 best.pt checkpoint (used when --preset all).",
    )
    parser.add_argument(
        "--dfnet3-config",
        type=Path,
        default=None,
        help="DFNet3 v4 config_used.yaml (used when --preset all).",
    )
    parser.add_argument(
        "--voxglue-repo",
        type=Path,
        default=default_voxglue_repo(),
        help="Path to local voxglue repository containing src/voxglue/.",
    )
    parser.add_argument(
        "--cache-dir",
        type=Path,
        default=Path(".runtime/models"),
        help="Root output directory for converted model packs (default: .runtime/models).",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=None,
        help="Explicit destination directory (single-preset mode only).",
    )
    parser.add_argument(
        "--precision",
        choices=["fp16", "fp32"],
        default="fp16",
        help="CoreAI internal precision (default: fp16 for ~17.3 MiB ANE/GPU execution).",
    )
    parser.add_argument(
        "--install",
        action="store_true",
        help="Atomically install pack(s) into ~/Library/Application Support/Singee/Models/<preset>.",
    )
    parser.add_argument(
        "--accept-license",
        action="store_true",
        help="Record licenseAccepted=true in pack_meta.json.",
    )
    parser.add_argument(
        "--reset-license",
        action="store_true",
        help="When used with --install, do not preserve an existing licenseAccepted=true.",
    )
    parser.add_argument(
        "--skip-parity",
        action="store_true",
        help="Skip FP16 vs FP32 random-probe numerical parity check.",
    )
    args = parser.parse_args()

    if args.preset == "all":
        jobs = [
            ("mix-voxglue-v4", args.general_checkpoint, args.general_config, None),
            ("mix-voxglue-dfnet3-v4", args.dfnet3_checkpoint, args.dfnet3_config, None),
        ]
        for pack_id, ckpt, cfg_path, onnx_p in jobs:
            convert_single_preset(
                pack_id,
                checkpoint=ckpt,
                config_yaml=cfg_path,
                onnx_path=onnx_p,
                voxglue_repo=args.voxglue_repo,
                out_dir=args.cache_dir / pack_id,
                precision=args.precision,
                install=args.install,
                accept_license=args.accept_license,
                reset_license=args.reset_license,
                skip_parity=args.skip_parity,
            )
        return 0

    out_dir = args.output_dir or (args.cache_dir / args.preset)
    convert_single_preset(
        args.preset,
        checkpoint=args.checkpoint,
        config_yaml=args.config,
        onnx_path=args.onnx,
        voxglue_repo=args.voxglue_repo,
        out_dir=out_dir,
        precision=args.precision,
        install=args.install,
        accept_license=args.accept_license,
        reset_license=args.reset_license,
        skip_parity=args.skip_parity,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
