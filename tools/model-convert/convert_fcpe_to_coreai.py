#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Convert upstream `torchfcpe` (MIT) into a Singee optional Apple CoreAI (`.aimodel`)
model pack (`pitch-fcpe`, 16 kHz / 100 Hz neural F0 & voicing estimator).

Weights are NEVER committed to Git; outputs default to `.runtime/models/pitch-fcpe/`
and can be installed atomically into `~/Library/Application Support/Singee/Models/pitch-fcpe/`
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
import tempfile
from pathlib import Path
from typing import Any

PACK_ID = "pitch-fcpe"
PACK_VERSION = "1.0.0"
INPUT_NAME = "mel"
OUTPUT_NAME = "pitch_probs"
FUNCTION_NAME = "main"

WINDOW_FRAMES = 1000
OVERLAP_FRAMES = 100
MEL_BINS = 128
OUT_BINS = 360
SAMPLE_RATE_HZ = 16_000
N_FFT = 1024
WIN_SIZE = 1024
HOP_SIZE = 160
FMIN_HZ = 0.0
FMAX_HZ = 8000.0
CLIP_VAL = 1e-5
F0_MIN_HZ = 32.7
F0_MAX_HZ = 1975.5
THRESHOLD = 0.006

WEIGHTS_LICENSE = "MIT"
WEIGHTS_ATTRIBUTION = "CNChTu (FCPE: Fast Context-based Pitch Estimation, MIT)"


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


def build_clean_fcpe_module():
    """Builds a pure-PyTorch, `einops`-free, weight-norm-fused `CFNaiveMelPE` copy
    loaded from the bundled `torchfcpe` checkpoint (`fcpe_c_v001.pt`).
    """
    import torch
    import torch.nn as nn
    import torch.nn.functional as F
    from torchfcpe import spawn_bundled_infer_model

    bundled = spawn_bundled_infer_model(device="cpu")
    ref_model = bundled.model.eval()
    args = bundled.args_dict["model"]
    if not args.get("conv_only", False):
        raise RuntimeError(
            "Expected bundled FCPE checkpoint to use conv_only=True; "
            "attention-based checkpoints need explicit attention lowering."
        )

    hidden_dims = int(args["hidden_dims"])
    n_layers = int(args["n_layers"])
    out_dims = int(args["out_dims"])

    class _CleanConvModule(nn.Module):
        def __init__(self, dim: int, expansion_factor: int = 2, kernel_size: int = 31) -> None:
            super().__init__()
            inner = dim * expansion_factor
            pad = kernel_size // 2
            self.norm = nn.LayerNorm(dim)
            self.pw1 = nn.Conv1d(dim, inner * 2, kernel_size=1)
            self.dw = nn.Conv1d(inner, inner, kernel_size=kernel_size, padding=pad, groups=inner)
            self.pw2 = nn.Conv1d(inner, dim, kernel_size=1)

        def forward(self, x: torch.Tensor) -> torch.Tensor:
            h = self.norm(x).transpose(1, 2)
            h = self.pw1(h)
            h = F.glu(h, dim=1)
            h = self.dw(h)
            h = F.silu(h)
            h = self.pw2(h)
            return h.transpose(1, 2)

    class _CleanCFNLayer(nn.Module):
        def __init__(self, dim: int) -> None:
            super().__init__()
            self.conformer = _CleanConvModule(dim)

        def forward(self, x: torch.Tensor) -> torch.Tensor:
            return x + self.conformer(x)

    class FcpeMelToProbsModule(nn.Module):
        """Pure-PyTorch FCPE graph: `[1, T, 128]` log-mel -> `[1, T, 360]` probabilities."""

        def __init__(self) -> None:
            super().__init__()
            self.input_stack = nn.Sequential(
                nn.Conv1d(MEL_BINS, hidden_dims, 3, 1, 1),
                nn.GroupNorm(4, hidden_dims),
                nn.LeakyReLU(0.01),
                nn.Conv1d(hidden_dims, hidden_dims, 3, 1, 1),
            )
            self.layers = nn.ModuleList([_CleanCFNLayer(hidden_dims) for _ in range(n_layers)])
            self.norm = nn.LayerNorm(hidden_dims)
            self.output_proj = nn.Linear(hidden_dims, out_dims)

        def forward(self, mel: torch.Tensor) -> torch.Tensor:
            x = self.input_stack(mel.transpose(1, 2)).transpose(1, 2)
            for layer in self.layers:
                x = layer(x)
            x = self.norm(x)
            x = self.output_proj(x)
            return torch.sigmoid(x)

    clean = FcpeMelToProbsModule().eval()
    # Copy parameters from upstream reference model (fusing parametrized weight_norm).
    with torch.no_grad():
        clean.input_stack[0].weight.copy_(ref_model.input_stack[0].weight)
        clean.input_stack[0].bias.copy_(ref_model.input_stack[0].bias)
        clean.input_stack[1].weight.copy_(ref_model.input_stack[1].weight)
        clean.input_stack[1].bias.copy_(ref_model.input_stack[1].bias)
        clean.input_stack[3].weight.copy_(ref_model.input_stack[3].weight)
        clean.input_stack[3].bias.copy_(ref_model.input_stack[3].bias)

        for dst_layer, src_layer in zip(clean.layers, ref_model.net.encoder_layers):
            src_seq = (
                src_layer.conformer[0].net
                if isinstance(src_layer.conformer, nn.Sequential)
                else src_layer.conformer.net
            )
            dst_layer.conformer.norm.weight.copy_(src_seq[0].weight)
            dst_layer.conformer.norm.bias.copy_(src_seq[0].bias)
            dst_layer.conformer.pw1.weight.copy_(src_seq[2].weight)
            dst_layer.conformer.pw1.bias.copy_(src_seq[2].bias)
            dst_layer.conformer.dw.weight.copy_(src_seq[4].conv.weight)
            dst_layer.conformer.dw.bias.copy_(src_seq[4].conv.bias)
            dst_layer.conformer.pw2.weight.copy_(src_seq[6].weight)
            dst_layer.conformer.pw2.bias.copy_(src_seq[6].bias)

        clean.norm.weight.copy_(ref_model.norm.weight)
        clean.norm.bias.copy_(ref_model.norm.bias)
        # Accessing `.weight` evaluates the weight_norm parametrization cleanly.
        clean.output_proj.weight.copy_(ref_model.output_proj.weight)
        clean.output_proj.bias.copy_(ref_model.output_proj.bias)

    return clean, ref_model, bundled


def verify_torch_parity(clean_model, ref_model, bundled, window_frames: int) -> dict[str, float]:
    """Asserts FP32 exact parity and FP16 pitch parity against upstream `torchfcpe`."""
    import math
    import torch

    def _decode_cents(probs: torch.Tensor, cent_table: torch.Tensor, thresh: float = THRESHOLD) -> torch.Tensor:
        b, n, d = probs.shape
        ci = cent_table[None, None, :].expand(b, n, -1)
        conf, idx = torch.max(probs, dim=-1, keepdim=True)
        offsets = torch.arange(-4, 5, device=probs.device)
        loc_idx = (idx + offsets).clamp(0, d - 1)
        ci_l = torch.gather(ci, -1, loc_idx)
        p_l = torch.gather(probs, -1, loc_idx)
        cents = (ci_l * p_l).sum(dim=-1, keepdim=True) / p_l.sum(dim=-1, keepdim=True).clamp_min(1e-12)
        return torch.where(conf > thresh, cents, torch.zeros_like(cents))

    sr = SAMPLE_RATE_HZ
    dur_sec = window_frames * HOP_SIZE / sr
    t = torch.arange(int(sr * dur_sec), dtype=torch.float32) / sr
    # Multi-pitch voiced singing-like harmonic probe (A3, D4, G4, C5).
    freqs = torch.where(
        t < dur_sec * 0.25,
        torch.full_like(t, 220.0),
        torch.where(
            t < dur_sec * 0.50,
            torch.full_like(t, 293.66),
            torch.where(t < dur_sec * 0.75, torch.full_like(t, 392.0), torch.full_like(t, 523.25)),
        ),
    )
    phase = 2.0 * math.pi * torch.cumsum(freqs / sr, dim=0)
    wav = (0.30 * torch.sin(phase) + 0.15 * torch.sin(2.0 * phase) + 0.08 * torch.sin(3.0 * phase))
    wav = wav.clamp(-0.99, 0.99).unsqueeze(0).unsqueeze(-1)

    with torch.no_grad():
        mel = bundled.wav2mel(wav, sample_rate=sr)
        if mel.shape[1] < window_frames:
            mel = torch.nn.functional.pad(mel, (0, 0, 0, window_frames - mel.shape[1]))
        mel = mel[:, :window_frames, :].contiguous()
        ref_probs = ref_model(mel)
        clean_probs = clean_model(mel)
        fp32_max_diff = float((ref_probs - clean_probs).abs().max().item())

        class _Fp16Wrap(torch.nn.Module):
            def __init__(self, inner: torch.nn.Module) -> None:
                super().__init__()
                self.inner = inner.half()

            def forward(self, x: torch.Tensor) -> torch.Tensor:
                return self.inner(x.to(torch.float16)).to(torch.float32)

        fp16_model = _Fp16Wrap(copy.deepcopy(clean_model)).eval()
        fp16_probs = fp16_model(mel)
        fp16_max_diff = float((ref_probs - fp16_probs).abs().max().item())

        ref_c = _decode_cents(ref_probs, ref_model.cent_table)
        clean_c = _decode_cents(clean_probs, ref_model.cent_table)
        fp16_c = _decode_cents(fp16_probs, ref_model.cent_table)
        voiced = (ref_c > 0.0) & (fp16_c > 0.0)
        fp32_cents_max = float((ref_c[voiced] - clean_c[voiced]).abs().max().item())
        fp16_cents_max = float((ref_c[voiced] - fp16_c[voiced]).abs().max().item())

    if fp32_max_diff > 1e-4:
        raise RuntimeError(f"Clean FCPE FP32 parity failed: max_abs_diff={fp32_max_diff:.6f}")
    if fp16_max_diff > 0.025 or fp16_cents_max > 3.0:
        raise RuntimeError(
            f"FCPE FP16 parity failed: probs_diff={fp16_max_diff:.6f}, cents_max={fp16_cents_max:.3f}"
        )
    return {
        "fp32_probs_max_diff": fp32_max_diff,
        "fp16_probs_max_diff": fp16_max_diff,
        "fp32_cents_max_diff": fp32_cents_max,
        "fp16_cents_max_diff": fp16_cents_max,
    }


def build_runtime_config(window_frames: int = WINDOW_FRAMES) -> dict[str, Any]:
    return {
        "schemaVersion": 1,
        "packId": PACK_ID,
        "version": PACK_VERSION,
        "sampleRateHz": SAMPLE_RATE_HZ,
        "nFft": N_FFT,
        "winSize": WIN_SIZE,
        "hopSize": HOP_SIZE,
        "melBins": MEL_BINS,
        "fminHz": FMIN_HZ,
        "fmaxHz": FMAX_HZ,
        "clipVal": CLIP_VAL,
        "outBins": OUT_BINS,
        "f0MinHz": F0_MIN_HZ,
        "f0MaxHz": F0_MAX_HZ,
        "threshold": THRESHOLD,
        "windowFrames": int(window_frames),
        "overlapFrames": OVERLAP_FRAMES,
        "inputTensorName": INPUT_NAME,
        "outputTensorName": OUTPUT_NAME,
        "functionName": FUNCTION_NAME,
    }


def convert_to_aimodel(
    clean_model,
    aimodel_path: Path,
    *,
    window_frames: int,
    precision: str,
) -> None:
    import torch
    from coreai_torch import TorchConverter, get_decomp_table

    class _FP16CoreWrapper(torch.nn.Module):
        def __init__(self, inner: torch.nn.Module) -> None:
            super().__init__()
            self.inner = inner.half()

        def forward(self, mel: torch.Tensor) -> torch.Tensor:
            return self.inner(mel.to(torch.float16)).to(torch.float32)

    if precision == "fp16":
        model_to_export = _FP16CoreWrapper(copy.deepcopy(clean_model)).eval()
    elif precision == "fp32":
        model_to_export = clean_model.eval()
    else:
        raise ValueError(f"Unsupported precision: {precision}")

    example = torch.zeros((1, window_frames, MEL_BINS), dtype=torch.float32)
    print(f"Exporting FCPE PyTorch graph ({precision}, torch.export + CoreAI decompositions)...")
    exported = torch.export.export(model_to_export, (example,)).run_decompositions(
        get_decomp_table()
    )

    print(f"Converting to Apple 27 CoreAI (.aimodel, {precision}, minimum OS 27)...")
    converter = TorchConverter()
    converter.add_exported_program(
        exported,
        input_names=[INPUT_NAME],
        output_names=[OUTPUT_NAME],
        entrypoint_name=FUNCTION_NAME,
    )
    program = converter.to_coreai()

    if aimodel_path.exists():
        if aimodel_path.is_dir():
            shutil.rmtree(aimodel_path)
        else:
            aimodel_path.unlink()
    program.save_asset(aimodel_path.resolve())


def install_pack_atomically(out_dir: Path, pack_meta: dict[str, Any]) -> Path:
    install_root = default_install_root()
    install_root.mkdir(parents=True, exist_ok=True)
    install_dir = install_root / PACK_ID
    tmp_dir = Path(tempfile.mkdtemp(prefix=f".{PACK_ID}.tmp.", dir=install_root))
    try:
        for item in ("model.aimodel", "fcpe_config.json", "model-manifest.json"):
            src = out_dir / item
            dst = tmp_dir / item
            if src.is_dir():
                shutil.copytree(src, dst)
            else:
                shutil.copy2(src, dst)
        (tmp_dir / "pack_meta.json").write_text(
            json.dumps(pack_meta, indent=2) + "\n", encoding="utf-8"
        )
        if install_dir.exists():
            shutil.rmtree(install_dir)
        os.chmod(tmp_dir, 0o755)
        os.replace(tmp_dir, install_dir)
    except BaseException:
        if tmp_dir.exists():
            shutil.rmtree(tmp_dir)
        raise
    return install_dir


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=Path(".runtime/models") / PACK_ID,
        help="Output directory (defaults to .runtime/models/pitch-fcpe)",
    )
    parser.add_argument(
        "--precision",
        choices=("fp16", "fp32"),
        default="fp16",
        help="CoreAI graph precision (default: fp16)",
    )
    parser.add_argument(
        "--window-frames",
        type=int,
        default=WINDOW_FRAMES,
        help="Fixed time frames per CoreAI window (default: 1000 = 10.0 s)",
    )
    parser.add_argument(
        "--install",
        action="store_true",
        help="Atomically install into ~/Library/Application Support/Singee/Models/pitch-fcpe",
    )
    parser.add_argument(
        "--accept-license",
        action="store_true",
        help="Mark pack_meta.json licenseAccepted=true",
    )
    args = parser.parse_args()

    out_dir = args.out_dir.expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    clean_model, ref_model, bundled = build_clean_fcpe_module()
    parity = verify_torch_parity(clean_model, ref_model, bundled, args.window_frames)
    print(f"Parity verified: {json.dumps(parity)}")

    aimodel_path = out_dir / "model.aimodel"
    convert_to_aimodel(
        clean_model,
        aimodel_path,
        window_frames=args.window_frames,
        precision=args.precision,
    )

    digest, total_bytes = canonical_sha256_and_size(aimodel_path)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    runtime_cfg = build_runtime_config(args.window_frames)

    (out_dir / "fcpe_config.json").write_text(
        json.dumps(runtime_cfg, indent=2) + "\n", encoding="utf-8"
    )
    pack_meta = {
        "id": PACK_ID,
        "version": PACK_VERSION,
        "sha256": digest,
        "sizeBytes": total_bytes,
        "licenseAccepted": bool(args.accept_license),
        "acceptedAt": now_iso if args.accept_license else None,
        "weightsLicense": WEIGHTS_LICENSE,
        "attribution": WEIGHTS_ATTRIBUTION,
    }
    (out_dir / "pack_meta.json").write_text(
        json.dumps(pack_meta, indent=2) + "\n", encoding="utf-8"
    )
    manifest = {
        "schemaVersion": 1,
        "generatedAt": now_iso,
        "packs": [
            {
                "id": PACK_ID,
                "version": PACK_VERSION,
                "format": "aimodel",
                "sha256": digest,
                "sizeBytes": total_bytes,
                "weightsLicense": WEIGHTS_LICENSE,
                "attribution": WEIGHTS_ATTRIBUTION,
                "minOsVersion": "27.0",
                "nonCommercialOnly": False,
            }
        ],
    }
    (out_dir / "model-manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )

    print(f"Prepared CoreAI pack: {out_dir}")
    print(f"  sha256:    {digest}")
    print(f"  sizeBytes: {total_bytes} ({total_bytes / (1024 * 1024):.2f} MiB)")
    if args.install:
        installed = install_pack_atomically(out_dir, pack_meta)
        print(f"Installed atomically to: {installed}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
