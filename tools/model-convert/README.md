# Model Conversion Pipeline (`tools/model-convert`)

This directory hosts reproducible offline scripts for converting upstream neural audio checkpoints into Singee's downloadable model packs:

- **Apple 27 (`CoreAI`):** Export PyTorch checkpoints with `coreai-torch` to `.aimodel` (Apple's runtime `AIModel.specialize` caches the device-specialized artifact in `AIModelCache`, or optionally precompile with `coreai-build` to `.aimodelc`). Do **not** target legacy Core ML (`.mlpackage` / `.mlmodelc`).
- **Future non-Apple ports (Windows/Android):** Export `.onnx` artifacts for the `ONNX Runtime` outbound adapter behind the same Rust domain ports.

## Available Conversion Scripts

### `convert_mdx_to_coreai.py` (`stem-mdx-inst-hq-3`)
Downloads `UVR-MDX-NET-Inst_HQ_3.onnx` (verified against its pinned SHA-256), converts it via `onnx2torch` + `torch.export` + `coreai-torch` into a CoreAI `.aimodel` bundle (`~32 MiB` FP16 default), emits `stem_config.json`, `pack_meta.json`, and a schema-compliant `model-manifest.json`, and can install it directly into `~/Library/Application Support/Singee/Models/stem-mdx-inst-hq-3/`:

```sh
uv venv --python 3.11 .runtime/ml-venv
uv pip install --python .runtime/ml-venv/bin/python coreai-core coreai-torch torch numpy onnx onnx2torch
.runtime/ml-venv/bin/python tools/model-convert/convert_mdx_to_coreai.py --install
python3 ops/manifest.py verify-model-manifest --manifest .runtime/models/stem-mdx-inst-hq-3/model-manifest.json
```

### `convert_dfnet3_to_coreai.py` (`denoise-dfnet3`)
Downloads `DeepFilterNet3.zip` (`MIT OR Apache-2.0`, verified against its pinned SHA-256), fuses all `BatchNorm2d` layers into a causal stateful-chunk (`S = 50` frames = `0.50 s`) PyTorch module carrying all 5 GRU hidden states across chunk boundaries with bit-exact continuity, converts via `torch.export` + `coreai-torch` into a CoreAI `.aimodel` bundle (`~8.5 MiB` FP32 default), emits `dfnet3_config.json`, `pack_meta.json`, and a schema-compliant `model-manifest.json`, and installs into `~/Library/Application Support/Singee/Models/denoise-dfnet3/`:

```sh
.runtime/ml-venv/bin/python tools/model-convert/convert_dfnet3_to_coreai.py --install --accept-license
python3 ops/manifest.py verify-model-manifest --manifest .runtime/models/denoise-dfnet3/model-manifest.json
```

### `convert_voxglue_to_coreai.py` (`mix-voxglue-v4`, `mix-voxglue-dfnet3-v4`)
Converts trained `VoxGlue v5` (`v5_factored_moe`, 171-dim 50 Hz features, Console v5, 13 global params) PyTorch checkpoints into FP16 Apple 27 CoreAI `.aimodel` packs (`~20.0 MiB` each, FP32 I/O), verifies FP16-vs-FP32 numerical parity, emits `voxglue_config.json`, `pack_meta.json`, and `model-manifest.json`, and can atomically install into `~/Library/Application Support/Singee/Models/<pack_id>/`:

```sh
.runtime/ml-venv/bin/python tools/model-convert/convert_voxglue_to_coreai.py \
  --preset all \
  --general-checkpoint path/to/general_v4/best.pt \
  --dfnet3-checkpoint path/to/dfnet3_v4/best.pt \
  --install
python3 ops/manifest.py verify-model-manifest --manifest .runtime/models/mix-voxglue-v4/model-manifest.json
python3 ops/manifest.py verify-model-manifest --manifest .runtime/models/mix-voxglue-dfnet3-v4/model-manifest.json
```

### `prepare_android_onnx_packs.py` (Android ONNX Runtime)
Stages `stem-mdx-inst-hq-3` (`UVR-MDX-NET-Inst_HQ_3.onnx`) and exports the causal stateful `denoise-dfnet3` (`S = 50`, ONNX opset 17) module into `.runtime/android-models/<pack_id>/` with schema-compliant `model-manifest.json` (`"format": "onnx"`, `"minOsVersion": "10.0"`), matching `stem_config.json` / `dfnet3_config.json`, and `pack_meta.json`:

```sh
.runtime/ml-venv/bin/python tools/model-convert/prepare_android_onnx_packs.py --accept-license
.runtime/ml-venv/bin/python tools/model-convert/prepare_android_onnx_packs.py --accept-license --adb-push
python3 ops/manifest.py verify-model-manifest --manifest .runtime/android-models/stem-mdx-inst-hq-3/model-manifest.json
python3 ops/manifest.py verify-model-manifest --manifest .runtime/android-models/denoise-dfnet3/model-manifest.json
```

## Packaging & Governance Rules

1. **Never commit model weights to Git.** Extensions `*.onnx`, `*.mlpackage`, `*.aimodel`, `*.aimodelc`, `*.pt`, `*.pth`, `*.safetensors`, and `*.ckpt` are rejected by `ops/check-architecture.sh`. Write intermediate and converted artifacts under `.runtime/` or outside the repository.
2. **Preserve upstream license and attribution.** Every pack entry in `model-manifest.json` must record exact `weightsLicense` and `attribution` fields matching [`MODEL_LICENSES.md`](../../MODEL_LICENSES.md).
3. **Mark non-commercial weights explicitly.** Any pack whose `weightsLicense` contains a non-commercial clause (for example `CC BY-NC-SA 4.0`, such as `pro-vocoder-pc-nsf-hifigan` and `pro-midi-game`) **must** set `"nonCommercialOnly": true`.
4. **Verify manifests before publishing:**

```sh
python3 ops/manifest.py verify-model-manifest --manifest path/to/model-manifest.json
```

See [`docs/architecture/apple-ml.md`](../../docs/architecture/apple-ml.md) and [`contracts/schema/model-manifest.schema.json`](../../contracts/schema/model-manifest.schema.json) for format and schema details.
