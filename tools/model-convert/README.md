# Model Conversion Pipeline (`tools/model-convert`)

> **Phase 0 scaffold:** Conversion scripts are added alongside Phase 1/2 optional model packs.

This directory hosts reproducible offline scripts for converting upstream neural audio checkpoints into Singee's downloadable model packs:

- **Apple 27 (`CoreAI`):** Export PyTorch checkpoints with `coreai-torch` to `.aimodel` and ahead-of-time compile with `coreai-build` to `.aimodelc`. Do **not** target legacy Core ML (`.mlpackage` / `.mlmodelc`).
- **Future non-Apple ports (Windows/Android):** Export `.onnx` artifacts for the `ONNX Runtime` outbound adapter behind the same Rust domain ports.

## Packaging & Governance Rules

1. **Never commit model weights to Git.** Extensions `*.onnx`, `*.mlpackage`, `*.aimodel`, `*.aimodelc`, `*.pt`, `*.pth`, `*.safetensors`, and `*.ckpt` are rejected by `ops/check-architecture.sh`. Write intermediate and converted artifacts under `.runtime/` or outside the repository.
2. **Preserve upstream license and attribution.** Every pack entry in `model-manifest.json` must record exact `weightsLicense` and `attribution` fields matching [`MODEL_LICENSES.md`](../../MODEL_LICENSES.md).
3. **Mark non-commercial weights explicitly.** Any pack whose `weightsLicense` contains a non-commercial clause (for example `CC BY-NC-SA 4.0`, such as `pro-vocoder-pc-nsf-hifigan` and `pro-midi-game`) **must** set `"nonCommercialOnly": true`.
4. **Verify manifests before publishing:**

```sh
python3 ops/manifest.py verify-model-manifest --manifest path/to/model-manifest.json
```

See [`docs/architecture/apple-ml.md`](../../docs/architecture/apple-ml.md) and [`contracts/schema/model-manifest.schema.json`](../../contracts/schema/model-manifest.schema.json) for format and schema details.
