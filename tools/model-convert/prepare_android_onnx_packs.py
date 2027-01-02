#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Prepare optional ONNX model packs for Singee Android (`ONNX Runtime`).

Exports / stages:
  - `stem-mdx-inst-hq-3` (`UVR-MDX-NET-Inst_HQ_3.onnx`, verified SHA-256)
  - `denoise-dfnet3` (`DeepFilterNet3` stateful causal chunk S=50 -> ONNX opset 17)

Weights are NEVER committed to Git; default outputs live under `.runtime/android-models/`.

Example:
  .runtime/ml-venv/bin/python tools/model-convert/prepare_android_onnx_packs.py --accept-license
  .runtime/ml-venv/bin/python tools/model-convert/prepare_android_onnx_packs.py --accept-license --adb-push
"""

from __future__ import annotations

import argparse
import datetime as dt
import inspect
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import convert_dfnet3_to_coreai as df3_conv  # noqa: E402
import convert_fcpe_to_coreai as fcpe_conv  # noqa: E402
import convert_mdx_to_coreai as mdx_conv  # noqa: E402
import convert_voxglue_to_coreai as vg_conv  # noqa: E402

ANDROID_STAGING_BASE = "/sdcard/Android/data/dev.singee.android/files/Models"


def prepare_mdx_pack(
    cache_dir: Path,
    output_root: Path,
    *,
    accept_license: bool,
    onnx_arg: Path | None = None,
) -> Path:
    import onnx

    pack_id = "stem-mdx-inst-hq-3"
    preset = mdx_conv.PRESETS[pack_id]
    onnx_src = mdx_conv.ensure_onnx(preset, onnx_arg, cache_dir)

    out_dir = output_root / pack_id
    out_dir.mkdir(parents=True, exist_ok=True)
    onnx_dst = out_dir / "model.onnx"
    if onnx_src.resolve() != onnx_dst.resolve():
        shutil.copy2(onnx_src, onnx_dst)

    model_proto = onnx.load(str(onnx_dst), load_external_data=False)
    input_name = model_proto.graph.input[0].name if model_proto.graph.input else "input"
    output_name = model_proto.graph.output[0].name if model_proto.graph.output else "output"

    digest, total_bytes = mdx_conv.canonical_sha256_and_size(onnx_dst)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    stem_config: dict[str, Any] = {
        "nFft": preset["n_fft"],
        "hopLength": preset["hop_length"],
        "dimF": preset["dim_f"],
        "dimT": preset["dim_t"],
        "sampleRateHz": preset["sample_rate_hz"],
        "compensate": preset["compensate"],
        "primaryStem": preset["primary_stem"],
        "inputName": input_name,
        "outputName": output_name,
        "functionName": "main",
    }
    (out_dir / "stem_config.json").write_text(
        json.dumps(stem_config, indent=2) + "\n", encoding="utf-8"
    )

    pack_meta: dict[str, Any] = {
        "id": pack_id,
        "version": preset["version"],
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

    manifest: dict[str, Any] = {
        "schemaVersion": 1,
        "generatedAt": now_iso,
        "packs": [
            {
                "id": pack_id,
                "version": preset["version"],
                "format": "onnx",
                "sha256": digest,
                "sizeBytes": total_bytes,
                "weightsLicense": preset["weights_license"],
                "attribution": preset["attribution"],
                "minOsVersion": "10.0",
                "nonCommercialOnly": bool(preset["non_commercial_only"]),
            }
        ],
    }
    (out_dir / "model-manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )

    print(f"Prepared Android ONNX pack: {out_dir}")
    print(f"  input/output: {input_name} -> {output_name}")
    print(f"  sha256:       {digest}")
    print(f"  sizeBytes:    {total_bytes} ({total_bytes / (1024 * 1024):.2f} MiB)")
    return out_dir


def prepare_fcpe_pack(
    output_root: Path,
    *,
    accept_license: bool,
    window_frames: int = fcpe_conv.WINDOW_FRAMES,
) -> Path:
    os.environ.setdefault("OMP_NUM_THREADS", "1")
    import numpy as np
    import onnx
    import onnxruntime as ort
    import torch

    torch.set_num_threads(1)

    pack_id = fcpe_conv.PACK_ID
    clean_model, _, _ = fcpe_conv.build_clean_fcpe_module()
    clean_model.eval()

    out_dir = output_root / pack_id
    out_dir.mkdir(parents=True, exist_ok=True)
    onnx_dst = out_dir / "model.onnx"

    example = torch.zeros((1, window_frames, fcpe_conv.MEL_BINS), dtype=torch.float32)
    export_kwargs: dict[str, Any] = {
        "input_names": [fcpe_conv.INPUT_NAME],
        "output_names": [fcpe_conv.OUTPUT_NAME],
        "opset_version": 17,
        "do_constant_folding": True,
    }
    if "dynamo" in inspect.signature(torch.onnx.export).parameters:
        export_kwargs["dynamo"] = False

    torch.onnx.export(clean_model, (example,), str(onnx_dst), **export_kwargs)
    model_proto = onnx.load(str(onnx_dst))
    onnx.checker.check_model(model_proto)

    # Verify ONNXRuntime numerical parity against PyTorch.
    rng = np.random.default_rng(20261230)
    probe = rng.standard_normal((1, window_frames, fcpe_conv.MEL_BINS)).astype(np.float32)
    with torch.no_grad():
        ref_out = clean_model(torch.from_numpy(probe)).numpy()
    sess = ort.InferenceSession(str(onnx_dst), providers=["CPUExecutionProvider"])
    ort_out = sess.run([fcpe_conv.OUTPUT_NAME], {fcpe_conv.INPUT_NAME: probe})[0]
    max_diff = float(np.max(np.abs(ref_out - ort_out)))
    if max_diff > 1e-4:
        raise RuntimeError(f"FCPE ONNXRuntime parity failed: max_abs_diff={max_diff:.6f}")

    digest, total_bytes = fcpe_conv.canonical_sha256_and_size(onnx_dst)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    runtime_cfg = fcpe_conv.build_runtime_config(window_frames=window_frames)
    (out_dir / "fcpe_config.json").write_text(
        json.dumps(runtime_cfg, indent=2) + "\n", encoding="utf-8"
    )
    pack_meta: dict[str, Any] = {
        "id": pack_id,
        "version": fcpe_conv.PACK_VERSION,
        "sha256": digest,
        "sizeBytes": total_bytes,
        "licenseAccepted": bool(accept_license),
        "acceptedAt": now_iso if accept_license else None,
        "weightsLicense": fcpe_conv.WEIGHTS_LICENSE,
        "attribution": fcpe_conv.WEIGHTS_ATTRIBUTION,
    }
    (out_dir / "pack_meta.json").write_text(
        json.dumps(pack_meta, indent=2) + "\n", encoding="utf-8"
    )
    manifest: dict[str, Any] = {
        "schemaVersion": 1,
        "generatedAt": now_iso,
        "packs": [
            {
                "id": pack_id,
                "version": fcpe_conv.PACK_VERSION,
                "format": "onnx",
                "sha256": digest,
                "sizeBytes": total_bytes,
                "weightsLicense": fcpe_conv.WEIGHTS_LICENSE,
                "attribution": fcpe_conv.WEIGHTS_ATTRIBUTION,
                "minOsVersion": "10.0",
                "nonCommercialOnly": False,
            }
        ],
    }
    (out_dir / "model-manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )

    print(f"Prepared Android ONNX pack: {out_dir}")
    print(f"  ORT max_diff: {max_diff:.6e}")
    print(f"  sha256:       {digest}")
    print(f"  sizeBytes:    {total_bytes} ({total_bytes / (1024 * 1024):.2f} MiB)")
    return out_dir


def prepare_dfnet3_pack(
    cache_dir: Path,
    output_root: Path,
    *,
    accept_license: bool,
    chunk_frames: int = 50,
    zip_arg: Path | None = None,
) -> Path:
    os.environ.setdefault("OMP_NUM_THREADS", "1")
    import onnx
    import torch

    torch.set_num_threads(1)

    pack_id = "denoise-dfnet3"
    preset = df3_conv.PRESETS[pack_id]
    zip_path = df3_conv.ensure_zip(preset, zip_arg, cache_dir)
    sd = df3_conv.load_state_dict_from_zip(zip_path)
    df3_conv.verify_chunk_state_continuity(sd, chunk_frames)
    module, erb_widths = df3_conv.build_stateful_module(sd, chunk_frames)
    module.eval()

    out_dir = output_root / pack_id
    out_dir.mkdir(parents=True, exist_ok=True)
    onnx_dst = out_dir / "model.onnx"

    ex_erb = torch.zeros((1, 1, chunk_frames + 2, 32), dtype=torch.float32)
    ex_spec = torch.zeros((1, 2, chunk_frames + 6, 96), dtype=torch.float32)
    ex_h = torch.zeros((5, 1, 256), dtype=torch.float32)

    export_kwargs: dict[str, Any] = {
        "input_names": [
            df3_conv.FEAT_ERB_INPUT,
            df3_conv.FEAT_SPEC_INPUT,
            df3_conv.HIDDEN_INPUT,
        ],
        "output_names": [
            df3_conv.ERB_MASK_OUTPUT,
            df3_conv.DF_COEFS_OUTPUT,
            df3_conv.HIDDEN_OUTPUT,
        ],
        "opset_version": 17,
        "do_constant_folding": True,
    }
    if "dynamo" in inspect.signature(torch.onnx.export).parameters:
        export_kwargs["dynamo"] = False

    print(f"Exporting DeepFilterNet3 stateful module (S={chunk_frames}) to ONNX opset 17...")
    tmp_onnx = onnx_dst.with_suffix(".onnx.tmp")
    try:
        torch.onnx.export(module, (ex_erb, ex_spec, ex_h), str(tmp_onnx), **export_kwargs)
        onnx.checker.check_model(str(tmp_onnx))
        os.replace(tmp_onnx, onnx_dst)
    finally:
        if tmp_onnx.exists():
            tmp_onnx.unlink()

    digest, total_bytes = mdx_conv.canonical_sha256_and_size(onnx_dst)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    norm_alpha = df3_conv.compute_norm_alpha(
        preset["sample_rate_hz"], preset["hop_size"], preset["norm_tau"]
    )

    dfnet3_config: dict[str, Any] = {
        "sampleRateHz": preset["sample_rate_hz"],
        "fftSize": preset["fft_size"],
        "hopSize": preset["hop_size"],
        "nbErb": preset["nb_erb"],
        "nbDf": preset["nb_df"],
        "dfOrder": preset["df_order"],
        "dfLookahead": preset["df_lookahead"],
        "convLookahead": preset["conv_lookahead"],
        "chunkFrames": chunk_frames,
        "normTau": preset["norm_tau"],
        "normAlpha": norm_alpha,
        "erbWidths": erb_widths,
        "featErbInputName": df3_conv.FEAT_ERB_INPUT,
        "featSpecInputName": df3_conv.FEAT_SPEC_INPUT,
        "hiddenInputName": df3_conv.HIDDEN_INPUT,
        "erbMaskOutputName": df3_conv.ERB_MASK_OUTPUT,
        "dfCoefsOutputName": df3_conv.DF_COEFS_OUTPUT,
        "hiddenOutputName": df3_conv.HIDDEN_OUTPUT,
        "functionName": df3_conv.FUNCTION_NAME,
    }
    (out_dir / "dfnet3_config.json").write_text(
        json.dumps(dfnet3_config, indent=2) + "\n", encoding="utf-8"
    )

    pack_meta: dict[str, Any] = {
        "id": pack_id,
        "version": preset["version"],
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

    manifest: dict[str, Any] = {
        "schemaVersion": 1,
        "generatedAt": now_iso,
        "packs": [
            {
                "id": pack_id,
                "version": preset["version"],
                "format": "onnx",
                "sha256": digest,
                "sizeBytes": total_bytes,
                "weightsLicense": preset["weights_license"],
                "attribution": preset["attribution"],
                "minOsVersion": "10.0",
                "nonCommercialOnly": bool(preset["non_commercial_only"]),
            }
        ],
    }
    (out_dir / "model-manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )

    print(f"Prepared Android ONNX pack: {out_dir}")
    print(f"  sha256:    {digest}")
    print(f"  sizeBytes: {total_bytes} ({total_bytes / (1024 * 1024):.2f} MiB)")
    return out_dir


def prepare_voxglue_pack(
    pack_id: str,
    output_root: Path,
    *,
    accept_license: bool,
    onnx_arg: Path | None = None,
    cache_dir: Path | None = None,
) -> Path:
    import onnx

    preset = vg_conv.PRESETS[pack_id]
    if onnx_arg is not None:
        onnx_src = onnx_arg.expanduser().resolve()
    elif cache_dir is not None and (cache_dir / pack_id / "model.onnx").is_file():
        onnx_src = (cache_dir / pack_id / "model.onnx").resolve()
    else:
        raise SystemExit(
            f"VoxGlue ONNX source not found for {pack_id}. "
            f"Pass --voxglue-general-onnx / --voxglue-dfnet3-onnx or stage under {cache_dir}/{pack_id}/model.onnx."
        )
    if not onnx_src.is_file():
        raise SystemExit(f"ONNX file not found: {onnx_src}")

    out_dir = output_root / pack_id
    out_dir.mkdir(parents=True, exist_ok=True)
    onnx_dst = out_dir / "model.onnx"
    if onnx_src.resolve() != onnx_dst.resolve():
        shutil.copy2(onnx_src, onnx_dst)

    model_proto = onnx.load(str(onnx_dst), load_external_data=False)
    onnx.checker.check_model(str(onnx_dst))
    input_name = model_proto.graph.input[0].name if model_proto.graph.input else vg_conv.INPUT_NAME

    sibling_cfg_path = onnx_src.parent / "voxglue_config.json"
    raw_cfg = (
        json.loads(sibling_cfg_path.read_text(encoding="utf-8"))
        if sibling_cfg_path.is_file()
        else None
    )
    runtime_cfg = vg_conv.build_runtime_config(pack_id, preset, raw_cfg=raw_cfg)
    runtime_cfg["inputTensorName"] = input_name
    (out_dir / "voxglue_config.json").write_text(
        json.dumps(runtime_cfg, indent=2) + "\n", encoding="utf-8"
    )

    digest, total_bytes = mdx_conv.canonical_sha256_and_size(onnx_dst)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    pack_meta: dict[str, Any] = {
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

    manifest: dict[str, Any] = {
        "schemaVersion": 1,
        "generatedAt": now_iso,
        "packs": [
            {
                "id": pack_id,
                "version": runtime_cfg["version"],
                "format": "onnx",
                "sha256": digest,
                "sizeBytes": total_bytes,
                "weightsLicense": preset["weights_license"],
                "attribution": preset["attribution"],
                "minOsVersion": "10.0",
                "nonCommercialOnly": bool(preset["non_commercial_only"]),
            }
        ],
    }
    (out_dir / "model-manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )

    print(f"Prepared Android ONNX pack: {out_dir}")
    print(f"  input:     {input_name}")
    print(f"  sha256:    {digest}")
    print(f"  sizeBytes: {total_bytes} ({total_bytes / (1024 * 1024):.2f} MiB)")
    return out_dir


def prepare_voxtune_pack(
    output_root: Path,
    *,
    accept_license: bool,
    onnx_arg: Path | None = None,
    cache_dir: Path | None = None,
) -> Path:
    import onnx

    pack_id = "pitch-voxtune"
    version = "2.3.1"
    weights_license = "CC BY-NC-SA 4.0"
    attribution = (
        "VoxTune v2.3.1 (Apache-2.0 code); weights trained on GTSinger / OpenSinger / "
        "M4Singer / VocalSet / Vocadito (CC BY-NC-SA 4.0, non-commercial only)"
    )

    if onnx_arg is not None:
        onnx_src = onnx_arg.expanduser().resolve()
    elif cache_dir is not None and (cache_dir / pack_id / "model.onnx").is_file():
        onnx_src = (cache_dir / pack_id / "model.onnx").resolve()
    else:
        raise SystemExit(
            f"VoxTune ONNX source not found for {pack_id}. "
            f"Pass --voxtune-onnx or stage under {cache_dir}/{pack_id}/model.onnx."
        )
    if not onnx_src.is_file():
        raise SystemExit(f"ONNX file not found: {onnx_src}")

    out_dir = output_root / pack_id
    out_dir.mkdir(parents=True, exist_ok=True)
    onnx_dst = out_dir / "model.onnx"
    if onnx_src.resolve() != onnx_dst.resolve():
        shutil.copy2(onnx_src, onnx_dst)

    onnx.checker.check_model(str(onnx_dst))
    sibling_cfg = onnx_src.parent / "voxtune_config.json"
    if sibling_cfg.is_file():
        shutil.copy2(sibling_cfg, out_dir / "voxtune_config.json")
    else:
        default_cfg: dict[str, Any] = {
            "windowFrames": 4000,
            "overlapFrames": 800,
            "featureDim": 64,
            "controlsDim": 4,
            "featuresInputName": "features",
            "controlsInputName": "controls",
            "deltaOutputName": "delta_cents",
            "boundaryOutputName": "note_boundary_probs",
            "centerDeltaOutputName": "note_center_delta_cents",
        }
        (out_dir / "voxtune_config.json").write_text(
            json.dumps(default_cfg, indent=2) + "\n", encoding="utf-8"
        )

    digest, total_bytes = mdx_conv.canonical_sha256_and_size(onnx_dst)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    pack_meta: dict[str, Any] = {
        "id": pack_id,
        "version": version,
        "sha256": digest,
        "sizeBytes": total_bytes,
        "licenseAccepted": bool(accept_license),
        "acceptedAt": now_iso if accept_license else None,
        "weightsLicense": weights_license,
        "attribution": attribution,
    }
    (out_dir / "pack_meta.json").write_text(
        json.dumps(pack_meta, indent=2) + "\n", encoding="utf-8"
    )
    manifest: dict[str, Any] = {
        "schemaVersion": 1,
        "generatedAt": now_iso,
        "packs": [
            {
                "id": pack_id,
                "version": version,
                "format": "onnx",
                "sha256": digest,
                "sizeBytes": total_bytes,
                "weightsLicense": weights_license,
                "attribution": attribution,
                "minOsVersion": "10.0",
                "nonCommercialOnly": True,
            }
        ],
    }
    (out_dir / "model-manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )

    print(f"Prepared Android ONNX pack: {out_dir}")
    print(f"  sha256:    {digest}")
    print(f"  sizeBytes: {total_bytes} ({total_bytes / (1024 * 1024):.2f} MiB)")
    return out_dir


def push_packs_with_adb(pack_dirs: list[Path]) -> None:
    adb = shutil.which("adb")
    if not adb:
        raise SystemExit("adb not found in PATH; cannot execute --adb-push.")
    for pack_dir in pack_dirs:
        remote_tmp = f"/data/local/tmp/singee_model_{pack_dir.name}"
        private_dir = f"files/models/{pack_dir.name}"
        print(f"Installing {pack_dir} -> app-private {private_dir} ...")
        subprocess.run([adb, "shell", "rm", "-rf", remote_tmp], check=True)
        subprocess.run([adb, "shell", "mkdir", "-p", remote_tmp], check=True)
        try:
            subprocess.run(
                [adb, "shell", "run-as", "dev.singee.android", "mkdir", "-p", private_dir],
                check=True,
            )
            for item in (
                "model.onnx",
                "stem_config.json",
                "dfnet3_config.json",
                "fcpe_config.json",
                "voxtune_config.json",
                "voxglue_config.json",
                "pack_meta.json",
                "model-manifest.json",
            ):
                src = pack_dir / item
                if not src.is_file():
                    continue
                subprocess.run([adb, "push", str(src), f"{remote_tmp}/{item}"], check=True)
                subprocess.run(
                    [
                        adb,
                        "shell",
                        f"run-as dev.singee.android cp '{remote_tmp}/{item}' '{private_dir}/{item}' && "
                        f"run-as dev.singee.android chmod 600 '{private_dir}/{item}'",
                    ],
                    check=True,
                )
            subprocess.run(
                [adb, "shell", "run-as", "dev.singee.android", "chmod", "700", private_dir],
                check=True,
            )
        finally:
            subprocess.run([adb, "shell", "rm", "-rf", remote_tmp], check=False)
    print("ADB model install complete. Re-open Singee -> 设置 to see ONNX packs ready.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--pack",
        choices=[
            "all",
            "stem-mdx-inst-hq-3",
            "denoise-dfnet3",
            "pitch-fcpe",
            "pitch-voxtune",
            "mix-voxglue-v4",
            "mix-voxglue-dfnet3-v4",
            "voxglue",
        ],
        default="all",
        help="Which Android ONNX model pack(s) to prepare.",
    )
    parser.add_argument(
        "--cache-dir",
        type=Path,
        default=Path(".runtime/models"),
        help="Directory holding cached upstream checkpoints.",
    )
    parser.add_argument(
        "--output-root",
        type=Path,
        default=Path(".runtime/android-models"),
        help="Output root directory for Android ONNX model packs.",
    )
    parser.add_argument(
        "--mdx-onnx",
        type=Path,
        default=None,
        help="Optional pre-downloaded UVR-MDX-NET-Inst_HQ_3.onnx path.",
    )
    parser.add_argument(
        "--dfnet3-zip",
        type=Path,
        default=None,
        help="Optional pre-downloaded DeepFilterNet3.zip path.",
    )
    parser.add_argument(
        "--voxtune-onnx",
        type=Path,
        default=None,
        help="Optional path to exported pitch-voxtune model.onnx.",
    )
    parser.add_argument(
        "--voxglue-general-onnx",
        type=Path,
        default=None,
        help="Optional path to exported mix-voxglue-v4 model.onnx.",
    )
    parser.add_argument(
        "--voxglue-dfnet3-onnx",
        type=Path,
        default=None,
        help="Optional path to exported mix-voxglue-dfnet3-v4 model.onnx.",
    )
    parser.add_argument(
        "--chunk-frames",
        type=int,
        default=50,
        help="Static frame sequence length S for DeepFilterNet3 ONNX export (default: 50).",
    )
    parser.add_argument(
        "--accept-license",
        action="store_true",
        help="Set licenseAccepted=true in pack_meta.json (by default false so Singee prompts once).",
    )
    parser.add_argument(
        "--adb-push",
        action="store_true",
        help=f"Push prepared pack directories to {ANDROID_STAGING_BASE}/<pack_id>/ via adb.",
    )
    args = parser.parse_args()

    cache_dir = args.cache_dir.expanduser().resolve()
    output_root = args.output_root.expanduser().resolve()
    output_root.mkdir(parents=True, exist_ok=True)

    prepared: list[Path] = []
    if args.pack in ("all", "stem-mdx-inst-hq-3"):
        prepared.append(
            prepare_mdx_pack(
                cache_dir,
                output_root,
                accept_license=args.accept_license,
                onnx_arg=args.mdx_onnx,
            )
        )
    if args.pack in ("all", "denoise-dfnet3"):
        prepared.append(
            prepare_dfnet3_pack(
                cache_dir,
                output_root,
                accept_license=args.accept_license,
                chunk_frames=args.chunk_frames,
                zip_arg=args.dfnet3_zip,
            )
        )
    if args.pack in ("all", "pitch-fcpe"):
        prepared.append(
            prepare_fcpe_pack(
                output_root,
                accept_license=args.accept_license,
            )
        )
    if args.pack == "pitch-voxtune" or (
        args.pack == "all" and args.voxtune_onnx is not None
    ):
        prepared.append(
            prepare_voxtune_pack(
                output_root,
                accept_license=args.accept_license,
                onnx_arg=args.voxtune_onnx,
                cache_dir=cache_dir,
            )
        )
    if args.pack in ("voxglue", "mix-voxglue-v4") or (
        args.pack == "all" and args.voxglue_general_onnx is not None
    ):
        prepared.append(
            prepare_voxglue_pack(
                "mix-voxglue-v4",
                output_root,
                accept_license=args.accept_license,
                onnx_arg=args.voxglue_general_onnx,
                cache_dir=cache_dir,
            )
        )
    if args.pack in ("voxglue", "mix-voxglue-dfnet3-v4") or (
        args.pack == "all" and args.voxglue_dfnet3_onnx is not None
    ):
        prepared.append(
            prepare_voxglue_pack(
                "mix-voxglue-dfnet3-v4",
                output_root,
                accept_license=args.accept_license,
                onnx_arg=args.voxglue_dfnet3_onnx,
                cache_dir=cache_dir,
            )
        )

    if args.adb_push:
        push_packs_with_adb(prepared)

    return 0


if __name__ == "__main__":
    sys.exit(main())
