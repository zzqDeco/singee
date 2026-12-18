# Model Pack Integration Guide

1. Pin the exact upstream repository commit/release and verify its weight license in [`MODEL_LICENSES.md`](../../MODEL_LICENSES.md).
2. Convert PyTorch weights using `tools/model-convert/` to produce `.aimodel` / `.aimodelc` (`coreai-torch` + `coreai-build`) and optional `.onnx` for cross-platform parity.
3. Compute SHA-256 digests and generate a manifest conforming to `contracts/schema/model-manifest.schema.json`.
4. Never commit weights to Git. Distribute via Apple-Hosted `BackgroundAssets` (`ba-package`) for App Store builds or HTTPS releases for direct macOS DMG builds.
5. Verify numerical parity with `SINGEE_APPLE_ML_ACCEPTANCE=1 python3 ops/acceptance-apple-ml.py`.
