#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Convert the upstream DeepFilterNet3 PyTorch checkpoint into a Singee optional
Apple CoreAI (`.aimodel`) model pack (`denoise-dfnet3`, 48 kHz full-band vocal denoiser).

Weights are NEVER committed to Git; write outputs under `.runtime/` or outside
the repository (or pass `--install` to copy into `~/Library/Application Support/Singee/Models/`).

Example:
  uv venv --python 3.11 .runtime/ml-venv
  uv pip install --python .runtime/ml-venv/bin/python \\
    coreai-core coreai-torch torch numpy
  .runtime/ml-venv/bin/python tools/model-convert/convert_dfnet3_to_coreai.py --install --accept-license
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path
from typing import Any

PRESETS: dict[str, dict[str, Any]] = {
    "denoise-dfnet3": {
        "version": "1.0.0",
        "zip_filename": "DeepFilterNet3.zip",
        "zip_urls": [
            "https://raw.githubusercontent.com/Rikorose/DeepFilterNet/main/models/DeepFilterNet3.zip",
            "https://github.com/Rikorose/DeepFilterNet/raw/main/models/DeepFilterNet3.zip",
        ],
        "zip_sha256": "49c52edc8947ae1f9bf50d81530beaf3a2c3245aeaf34b6f31ff535cd22284d2",
        "sample_rate_hz": 48000,
        "fft_size": 960,
        "hop_size": 480,
        "nb_erb": 32,
        "nb_df": 96,
        "df_order": 5,
        "df_lookahead": 2,
        "conv_lookahead": 2,
        "norm_tau": 1.0,
        "chunk_frames": 50,
        "weights_license": "MIT OR Apache-2.0",
        "attribution": (
            "Hendrik Schröter et al. (DeepFilterNet3, "
            "FAU Erlangen-Nürnberg, MIT OR Apache-2.0)"
        ),
        "non_commercial_only": False,
    },
}

FEAT_ERB_INPUT = "feat_erb_pad"
FEAT_SPEC_INPUT = "feat_spec_pad"
HIDDEN_INPUT = "h_in"
ERB_MASK_OUTPUT = "erb_mask"
DF_COEFS_OUTPUT = "df_coefs"
HIDDEN_OUTPUT = "h_out"
FUNCTION_NAME = "main"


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


def download_file(urls: list[str], dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".tmp")
    last_error: Exception | None = None
    for url in urls:
        try:
            subprocess.run(
                ["curl", "-fL", "--retry", "3", "--connect-timeout", "15", "--progress-bar", "-o", str(tmp), url],
                check=True,
            )
            os.replace(tmp, dest)
            return
        except Exception as exc:
            last_error = exc
            if tmp.exists():
                tmp.unlink()
    raise SystemExit(f"Failed to download {dest.name} from all mirrors: {last_error}")


def ensure_zip(preset: dict[str, Any], zip_arg: Path | None, cache_dir: Path) -> Path:
    if zip_arg is not None:
        zip_path = zip_arg.expanduser().resolve()
        if not zip_path.is_file():
            raise SystemExit(f"Checkpoint archive not found: {zip_path}")
    else:
        zip_path = (cache_dir / preset["zip_filename"]).resolve()
        if not zip_path.is_file():
            print(f"Downloading {preset['zip_filename']}...")
            download_file(preset["zip_urls"], zip_path)

    expected = preset.get("zip_sha256")
    if expected:
        actual = sha256_file(zip_path)
        if actual != expected:
            raise SystemExit(
                f"SHA-256 mismatch for {zip_path.name}: expected {expected}, got {actual}"
            )
        print(f"Verified checkpoint archive SHA-256: {actual}")
    return zip_path


def compute_norm_alpha(sample_rate_hz: int, hop_size: int, tau: float) -> float:
    """Matches `DeepFilterNet/df/utils.py:get_norm_alpha` rounding."""
    raw = math.exp(-(hop_size / float(sample_rate_hz)) / float(tau))
    precision = 3
    alpha = 1.0
    while alpha >= 1.0:
        alpha = round(raw, precision)
        precision += 1
    return alpha


def load_state_dict_from_zip(zip_path: Path) -> dict[str, Any]:
    import torch

    with tempfile.TemporaryDirectory(prefix="singee_df3_extract_") as tmp_str:
        tmp_dir = Path(tmp_str)
        with zipfile.ZipFile(zip_path, "r") as zf:
            zf.extractall(tmp_dir)
        ckpts = sorted(tmp_dir.rglob("*.ckpt.best"))
        if not ckpts:
            raise SystemExit(f"No *.ckpt.best file found inside {zip_path.name}")
        ckpt = torch.load(ckpts[0], map_location="cpu", weights_only=False)
        sd = ckpt["model"] if isinstance(ckpt, dict) and "model" in ckpt else ckpt
        if isinstance(sd, dict) and "enc.erb_conv0.1.weight" not in sd:
            for val in sd.values():
                if isinstance(val, dict) and "enc.erb_conv0.1.weight" in val:
                    sd = val
                    break
        if not isinstance(sd, dict) or "enc.erb_conv0.1.weight" not in sd or "erb_fb" not in sd:
            raise SystemExit("Loaded checkpoint does not match expected DeepFilterNet3 state dict layout.")
        return sd


def build_stateful_module(sd: dict[str, Any], chunk_frames: int) -> tuple[Any, list[int]]:
    import torch
    from torch import nn
    from torch.nn import functional as F

    used_keys: set[str] = set()

    def take(key: str) -> torch.Tensor:
        if key not in sd:
            raise KeyError(f"Missing expected DeepFilterNet3 checkpoint tensor: {key}")
        used_keys.add(key)
        return sd[key]

    erb_fb = take("erb_fb")
    if "mask.erb_inv_fb" in sd:
        used_keys.add("mask.erb_inv_fb")
    erb_widths = [int(v) for v in (erb_fb > 0).sum(dim=0).to(torch.int64).tolist()]
    if len(erb_widths) != 32 or sum(erb_widths) != 481:
        raise ValueError(f"Unexpected DeepFilterNet3 ERB filterbank widths: len={len(erb_widths)}, sum={sum(erb_widths)}")

    def fuse_conv_bn(conv_key: str, bn_prefix: str, eps: float = 1e-5) -> tuple[torch.Tensor, torch.Tensor]:
        conv_w = take(conv_key)
        bn_w = take(f"{bn_prefix}.weight")
        bn_b = take(f"{bn_prefix}.bias")
        bn_rm = take(f"{bn_prefix}.running_mean")
        bn_rv = take(f"{bn_prefix}.running_var")
        inv_std = torch.rsqrt(bn_rv + eps)
        scale = bn_w * inv_std
        fused_w = conv_w * scale.view(-1, 1, 1, 1)
        fused_b = bn_b - bn_rm * scale
        return fused_w, fused_b

    class GroupedLinear(nn.Module):
        def __init__(self, weight_key: str) -> None:
            super().__init__()
            weight = take(weight_key)
            self.groups, self.in_per_group, self.out_per_group = weight.shape
            self.register_buffer("weight", weight.clone())

        def forward(self, x: torch.Tensor) -> torch.Tensor:
            b, t, _ = x.shape
            xg = x.view(b, t, self.groups, self.in_per_group)
            out = torch.matmul(xg.unsqueeze(-2), self.weight.unsqueeze(0).unsqueeze(0)).squeeze(-2)
            return out.reshape(b, t, self.groups * self.out_per_group)

    class ManualGRU(nn.Module):
        def __init__(self, prefix: str, num_layers: int, steps: int) -> None:
            super().__init__()
            self.num_layers = num_layers
            self.steps = steps
            for layer in range(num_layers):
                self.register_buffer(f"w_ih_{layer}", take(f"{prefix}.weight_ih_l{layer}").T.contiguous())
                self.register_buffer(f"w_hh_{layer}", take(f"{prefix}.weight_hh_l{layer}").T.contiguous())
                self.register_buffer(f"b_ih_{layer}", take(f"{prefix}.bias_ih_l{layer}").clone())
                self.register_buffer(f"b_hh_{layer}", take(f"{prefix}.bias_hh_l{layer}").clone())

        def forward(self, x: torch.Tensor, h0: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
            cur = x
            h_outs: list[torch.Tensor] = []
            for layer in range(self.num_layers):
                w_ih = getattr(self, f"w_ih_{layer}")
                w_hh = getattr(self, f"w_hh_{layer}")
                b_ih = getattr(self, f"b_ih_{layer}")
                b_hh = getattr(self, f"b_hh_{layer}")
                hidden_size = b_hh.shape[0] // 3
                x_proj = torch.matmul(cur, w_ih) + b_ih  # [1, S, 3H]
                h = h0[layer]  # [1, H]
                ys: list[torch.Tensor] = []
                for t in range(self.steps):
                    xt = x_proj[:, t, :]
                    ht_proj = torch.matmul(h, w_hh) + b_hh
                    xr, xz, xn = torch.split(xt, hidden_size, dim=-1)
                    hr, hz, hn = torch.split(ht_proj, hidden_size, dim=-1)
                    r = torch.sigmoid(xr + hr)
                    z = torch.sigmoid(xz + hz)
                    n = torch.tanh(xn + r * hn)
                    h = (1.0 - z) * n + z * h
                    ys.append(h)
                cur = torch.stack(ys, dim=1)
                h_outs.append(h)
            return cur, torch.stack(h_outs, dim=0)

    def make_single_conv(
        prefix: str,
        in_ch: int,
        *,
        stride_f: int = 1,
        pad_t: int = 0,
        pad_f: int = 0,
        act: str | None = "relu",
        has_pad_layer: bool = False,
    ) -> nn.Module:
        idx = 1 if has_pad_layer else 0
        fused_w, fused_b = fuse_conv_bn(f"{prefix}.{idx}.weight", f"{prefix}.{idx + 1}")
        out_ch, in_per_group, kt, kf = fused_w.shape
        groups = in_ch // in_per_group
        conv = nn.Conv2d(
            in_ch,
            out_ch,
            kernel_size=(kt, kf),
            stride=(1, stride_f),
            padding=(pad_t, pad_f),
            groups=groups,
            bias=True,
        )
        conv.weight.data.copy_(fused_w)
        conv.bias.data.copy_(fused_b)
        if act == "relu":
            return nn.Sequential(conv, nn.ReLU())
        if act == "sigmoid":
            return nn.Sequential(conv, nn.Sigmoid())
        return conv

    def make_sep_conv(
        prefix: str,
        in_ch: int,
        *,
        stride_f: int = 1,
        pad_t: int = 0,
        pad_f: int = 1,
        act: str | None = "relu",
        has_pad_layer: bool = False,
    ) -> nn.Module:
        idx = 1 if has_pad_layer else 0
        dw_w = take(f"{prefix}.{idx}.weight")
        dw_out, dw_in_per_group, kt, kf = dw_w.shape
        groups = in_ch // dw_in_per_group
        dw = nn.Conv2d(
            in_ch,
            dw_out,
            kernel_size=(kt, kf),
            stride=(1, stride_f),
            padding=(pad_t, pad_f),
            groups=groups,
            bias=False,
        )
        dw.weight.data.copy_(dw_w)
        pw_w, pw_b = fuse_conv_bn(f"{prefix}.{idx + 1}.weight", f"{prefix}.{idx + 2}")
        pw = nn.Conv2d(pw_w.shape[1], pw_w.shape[0], kernel_size=1, bias=True)
        pw.weight.data.copy_(pw_w)
        pw.bias.data.copy_(pw_b)
        layers: list[nn.Module] = [dw, pw]
        if act == "relu":
            layers.append(nn.ReLU())
        elif act == "sigmoid":
            layers.append(nn.Sigmoid())
        return nn.Sequential(*layers)

    def make_sep_tconv(prefix: str) -> nn.Module:
        dw_w = take(f"{prefix}.0.weight")
        in_ch, out_per_group, kt, kf = dw_w.shape
        groups = in_ch // out_per_group
        dw = nn.ConvTranspose2d(
            in_ch,
            in_ch,
            kernel_size=(kt, kf),
            stride=(1, 2),
            padding=(0, 1),
            output_padding=(0, 1),
            groups=groups,
            bias=False,
        )
        dw.weight.data.copy_(dw_w)
        pw_w, pw_b = fuse_conv_bn(f"{prefix}.1.weight", f"{prefix}.2")
        pw = nn.Conv2d(pw_w.shape[1], pw_w.shape[0], kernel_size=1, bias=True)
        pw.weight.data.copy_(pw_w)
        pw.bias.data.copy_(pw_b)
        return nn.Sequential(dw, pw, nn.ReLU())

    class DFNet3StatefulChunk(nn.Module):
        """Exact causal stateful chunk module for DeepFilterNet3.

        Inputs:
          - feat_erb_pad:  [1, 1, S + 2, 32]  (2 prior frames prepended; zeros at start of file)
          - feat_spec_pad: [1, 2, S + 6, 96]  (6 prior frames prepended; zeros at start of file)
          - h_in:          [5, 1, 256]        (1 enc GRU + 2 erb_dec GRU + 2 df_dec GRU states)
        Outputs:
          - erb_mask:      [1, 1, S, 32]
          - df_coefs:      [1, S, 96, 10]     (5 complex taps * [re, im])
          - h_out:         [5, 1, 256]
        """

        def __init__(self, steps: int) -> None:
            super().__init__()
            self.steps = steps
            self.erb_conv0 = make_single_conv("enc.erb_conv0", 1, pad_f=1, act="relu", has_pad_layer=True)
            self.erb_conv1 = make_sep_conv("enc.erb_conv1", 64, stride_f=2, pad_f=1, act="relu")
            self.erb_conv2 = make_sep_conv("enc.erb_conv2", 64, stride_f=2, pad_f=1, act="relu")
            self.erb_conv3 = make_sep_conv("enc.erb_conv3", 64, stride_f=1, pad_f=1, act="relu")

            self.df_conv0 = make_sep_conv("enc.df_conv0", 2, stride_f=1, pad_f=1, act="relu", has_pad_layer=True)
            self.df_conv1 = make_sep_conv("enc.df_conv1", 64, stride_f=2, pad_f=1, act="relu")
            self.df_fc_emb = GroupedLinear("enc.df_fc_emb.0.weight")

            self.enc_lin_in = GroupedLinear("enc.emb_gru.linear_in.0.weight")
            self.enc_gru = ManualGRU("enc.emb_gru.gru", num_layers=1, steps=steps)
            self.enc_lin_out = GroupedLinear("enc.emb_gru.linear_out.0.weight")

            self.erb_lin_in = GroupedLinear("erb_dec.emb_gru.linear_in.0.weight")
            self.erb_gru = ManualGRU("erb_dec.emb_gru.gru", num_layers=2, steps=steps)
            self.erb_lin_out = GroupedLinear("erb_dec.emb_gru.linear_out.0.weight")
            self.conv3p = make_single_conv("erb_dec.conv3p", 64, pad_f=0, act="relu")
            self.convt3 = make_sep_conv("erb_dec.convt3", 64, stride_f=1, pad_f=1, act="relu")
            self.conv2p = make_single_conv("erb_dec.conv2p", 64, pad_f=0, act="relu")
            self.convt2 = make_sep_tconv("erb_dec.convt2")
            self.conv1p = make_single_conv("erb_dec.conv1p", 64, pad_f=0, act="relu")
            self.convt1 = make_sep_tconv("erb_dec.convt1")
            self.conv0p = make_single_conv("erb_dec.conv0p", 64, pad_f=0, act="relu")
            self.conv0_out = make_single_conv("erb_dec.conv0_out", 64, pad_f=1, act="sigmoid")

            self.df_convp = make_sep_conv("df_dec.df_convp", 64, stride_f=1, pad_f=0, act="relu", has_pad_layer=True)
            self.df_lin_in = GroupedLinear("df_dec.df_gru.linear_in.0.weight")
            self.df_gru = ManualGRU("df_dec.df_gru.gru", num_layers=2, steps=steps)
            self.df_skip = GroupedLinear("df_dec.df_skip.weight")
            self.df_out = GroupedLinear("df_dec.df_out.0.weight")

        def forward(
            self,
            feat_erb_pad: torch.Tensor,
            feat_spec_pad: torch.Tensor,
            h_in: torch.Tensor,
        ) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
            s = self.steps
            e0 = self.erb_conv0(feat_erb_pad)  # [1, 64, S, 32]
            e1 = self.erb_conv1(e0)            # [1, 64, S, 16]
            e2 = self.erb_conv2(e1)            # [1, 64, S, 8]
            e3 = self.erb_conv3(e2)            # [1, 64, S, 8]

            c0_ext = self.df_conv0(feat_spec_pad)  # [1, 64, S + 4, 96]
            c0 = c0_ext[:, :, 4:, :]               # [1, 64, S, 96]
            c1 = self.df_conv1(c0)                 # [1, 64, S, 48]
            cemb = c1.permute(0, 2, 3, 1).reshape(1, s, 48 * 64)
            cemb = F.relu(self.df_fc_emb(cemb))    # [1, S, 512]

            emb = e3.permute(0, 2, 3, 1).reshape(1, s, 8 * 64) + cemb
            emb_in = F.relu(self.enc_lin_in(emb))
            emb_g, h_enc_out = self.enc_gru(emb_in, h_in[0:1])
            emb = F.relu(self.enc_lin_out(emb_g))  # [1, S, 512]

            ed_in = F.relu(self.erb_lin_in(emb))
            ed_g, h_erb_out = self.erb_gru(ed_in, h_in[1:3])
            ed_emb = F.relu(self.erb_lin_out(ed_g)).view(1, s, 8, 64).permute(0, 3, 1, 2)
            d3 = self.convt3(self.conv3p(e3) + ed_emb)
            d2 = self.convt2(self.conv2p(e2) + d3)
            d1 = self.convt1(self.conv1p(e1) + d2)
            erb_mask = self.conv0_out(self.conv0p(e0) + d1)  # [1, 1, S, 32]

            dd_in = F.relu(self.df_lin_in(emb))
            dd_g, h_df_out = self.df_gru(dd_in, h_in[3:5])
            dd_c = dd_g + self.df_skip(emb)
            c0p = self.df_convp(c0_ext).permute(0, 2, 3, 1)  # [1, S, 96, 10]
            df_coefs = torch.tanh(self.df_out(dd_c)).view(1, s, 96, 10) + c0p

            h_out = torch.cat([h_enc_out, h_erb_out, h_df_out], dim=0)
            return erb_mask, df_coefs, h_out

    module = DFNet3StatefulChunk(steps=chunk_frames).eval()

    ignored_keys = {
        "enc.lsnr_fc.0.weight",
        "enc.lsnr_fc.0.bias",
        "df_dec.df_fc_a.0.weight",
        "df_dec.df_fc_a.0.bias",
    }
    unaccounted = [
        k for k in sd.keys()
        if k not in used_keys and k not in ignored_keys and not k.endswith(".num_batches_tracked")
    ]
    if unaccounted:
        raise RuntimeError(f"Unaccounted DeepFilterNet3 checkpoint tensors: {unaccounted}")

    return module, erb_widths


def verify_chunk_state_continuity(sd: dict[str, Any], chunk_frames: int) -> None:
    import torch
    from torch.nn import functional as F

    torch.manual_seed(2026)
    total_frames = chunk_frames * 2
    fe_full = torch.randn(1, 1, total_frames, 32)
    fs_full = torch.randn(1, 2, total_frames, 96)
    fe_pad_all = F.pad(fe_full, (0, 0, 2, 0))
    fs_pad_all = F.pad(fs_full, (0, 0, 6, 0))

    full_mod, _ = build_stateful_module(sd, total_frames)
    chunk_mod, _ = build_stateful_module(sd, chunk_frames)

    with torch.no_grad():
        h0 = torch.zeros(5, 1, 256)
        m_full, c_full, h_full = full_mod(fe_pad_all, fs_pad_all, h0)

        h = torch.zeros(5, 1, 256)
        ms = []
        cs = []
        for idx in range(2):
            t0 = idx * chunk_frames
            m_c, c_c, h = chunk_mod(
                fe_pad_all[:, :, t0 : t0 + chunk_frames + 2, :],
                fs_pad_all[:, :, t0 : t0 + chunk_frames + 6, :],
                h,
            )
            ms.append(m_c)
            cs.append(c_c)
        m_chunked = torch.cat(ms, dim=2)
        c_chunked = torch.cat(cs, dim=1)

    mask_diff = float((m_chunked - m_full).abs().max().item())
    coef_diff = float((c_chunked - c_full).abs().max().item())
    state_diff = float((h - h_full).abs().max().item())
    print(
        f"Stateful 2x{chunk_frames} vs full {total_frames}-frame parity: "
        f"mask={mask_diff:.2e}, coefs={coef_diff:.2e}, h={state_diff:.2e}"
    )
    if max(mask_diff, coef_diff, state_diff) > 1e-5:
        raise RuntimeError(
            f"Stateful chunk parity check failed: mask={mask_diff}, coefs={coef_diff}, h={state_diff}"
        )


def convert_to_aimodel(
    module: Any,
    aimodel_path: Path,
    *,
    chunk_frames: int,
    precision: str = "fp32",
) -> None:
    import torch
    from coreai_torch import TorchConverter, get_decomp_table

    class _FP16CoreWrapper(torch.nn.Module):
        def __init__(self, inner: torch.nn.Module) -> None:
            super().__init__()
            self.inner = inner.half()

        def forward(
            self,
            feat_erb_pad: torch.Tensor,
            feat_spec_pad: torch.Tensor,
            h_in: torch.Tensor,
        ) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
            m, coefs, h_out = self.inner(
                feat_erb_pad.to(torch.float16),
                feat_spec_pad.to(torch.float16),
                h_in.to(torch.float16),
            )
            return m.to(torch.float32), coefs.to(torch.float32), h_out.to(torch.float32)

    if precision == "fp32":
        model_to_export = module
    elif precision == "fp16":
        model_to_export = _FP16CoreWrapper(module).eval()
    else:
        raise ValueError(f"Unsupported precision: {precision}")

    ex_erb = torch.zeros((1, 1, chunk_frames + 2, 32), dtype=torch.float32)
    ex_spec = torch.zeros((1, 2, chunk_frames + 6, 96), dtype=torch.float32)
    ex_h = torch.zeros((5, 1, 256), dtype=torch.float32)

    print(f"Exporting DeepFilterNet3 PyTorch graph ({precision}, S={chunk_frames}, torch.export + CoreAI decompositions)...")
    exported = torch.export.export(model_to_export, (ex_erb, ex_spec, ex_h)).run_decompositions(
        get_decomp_table()
    )

    print(f"Converting to Apple CoreAI (.aimodel, {precision}, minimum OS 27)...")
    converter = TorchConverter()
    converter.add_exported_program(
        exported,
        input_names=[FEAT_ERB_INPUT, FEAT_SPEC_INPUT, HIDDEN_INPUT],
        output_names=[ERB_MASK_OUTPUT, DF_COEFS_OUTPUT, HIDDEN_OUTPUT],
        entrypoint_name=FUNCTION_NAME,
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
    os.environ.setdefault("OMP_NUM_THREADS", "1")
    os.environ.setdefault("VECLIB_MAXIMUM_THREADS", "1")
    import torch

    torch.set_num_threads(1)

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--preset",
        choices=sorted(PRESETS.keys()),
        default="denoise-dfnet3",
        help="Built-in DeepFilterNet3 preset to convert.",
    )
    parser.add_argument(
        "--zip",
        type=Path,
        default=None,
        help="Path to a pre-downloaded DeepFilterNet3.zip archive (skips download).",
    )
    parser.add_argument(
        "--cache-dir",
        type=Path,
        default=Path(".runtime/models"),
        help="Directory for caching the downloaded checkpoint archive.",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=None,
        help="Destination directory for the converted model pack (defaults to .runtime/models/<preset>).",
    )
    parser.add_argument(
        "--chunk-frames",
        type=int,
        default=None,
        help="Static frame sequence length S per stateful CoreAI call (default: 50 = 0.50 s).",
    )
    parser.add_argument(
        "--precision",
        choices=["fp32", "fp16"],
        default="fp32",
        help="Weight/compute precision inside the exported CoreAI model (default: fp32 for exact GRU state fidelity).",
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
    chunk_frames = args.chunk_frames or int(preset["chunk_frames"])
    if chunk_frames < 10:
        raise SystemExit("--chunk-frames must be >= 10")

    out_dir = (args.output_dir or (args.cache_dir / args.preset)).expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    zip_path = ensure_zip(preset, args.zip, args.cache_dir.expanduser().resolve())
    sd = load_state_dict_from_zip(zip_path)
    verify_chunk_state_continuity(sd, chunk_frames)
    module, erb_widths = build_stateful_module(sd, chunk_frames)

    aimodel_path = out_dir / "model.aimodel"
    convert_to_aimodel(
        module,
        aimodel_path,
        chunk_frames=chunk_frames,
        precision=args.precision,
    )

    digest, total_bytes = canonical_sha256_and_size(aimodel_path)
    now_iso = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    norm_alpha = compute_norm_alpha(
        preset["sample_rate_hz"], preset["hop_size"], preset["norm_tau"]
    )

    dfnet3_config = {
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
        "featErbInputName": FEAT_ERB_INPUT,
        "featSpecInputName": FEAT_SPEC_INPUT,
        "hiddenInputName": HIDDEN_INPUT,
        "erbMaskOutputName": ERB_MASK_OUTPUT,
        "dfCoefsOutputName": DF_COEFS_OUTPUT,
        "hiddenOutputName": HIDDEN_OUTPUT,
        "functionName": FUNCTION_NAME,
    }
    (out_dir / "dfnet3_config.json").write_text(
        json.dumps(dfnet3_config, indent=2) + "\n", encoding="utf-8"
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
    print(f"  erbWidths:        {erb_widths}")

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
                for item in ("model.aimodel", "dfnet3_config.json", "model-manifest.json"):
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
