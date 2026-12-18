# Phase 1.5 Verification Report: Offline AI Vocal Removal & Speaker-Mode Vocal Extraction

- **Date**: 2026-12-18
- **Environment**: Apple Silicon MacBook Pro, macOS 27.2, Xcode 27.0 (`MacOSX27.0.sdk`, `iPhoneOS27.0.sdk`, `iPhoneSimulator27.0.sdk`), Swift 6.4, Rust 1.100.1, `xcodegen 2.45.3`, `uv`, `coreai-core 1.0.0`, `coreai-torch 0.4.4`, `torch 2.16.0`, `onnx 1.24.0`, `onnx2torch 1.5.15`, `ffmpeg`, `but 0.23.0`
- **Scope**: Add optional offline AI vocal removal (`CoreAI` + `UVR-MDX-NET-Inst_HQ_3`, zero legacy `Core ML` / `ONNX Runtime` / Python inside the app), optional model-pack management with SHA-256 verification and explicit license acceptance, and zero-model-pack offline speaker-mode vocal extraction (stereo-reference GCC-PHAT + PBFDAF AEC with optional AI residual cleanup). All user raw recordings (`vocal_raw.wav`, `bgm_raw.wav`) remain immutable and untouched.

## 1. Key Changes

- **Contracts & Rust core** (`contracts/schema/project.schema.json`, `docs/contracts/{bridge-v1,project-format-v1}.md`, `crates/singee-core-shared`, `crates/singee-project`, `crates/singee-bridge`, `ops/ci-acceptance.sh`, regenerated `contracts/gen/`):
  - Kept `schemaVersion: 1` and `mix.required: ["vocalGainDb", "bgmGainDb"]`; added optional `mix.originalVocalMix` (`[0, 1]`, default `1.0`) and `mix.useCleanVocal` (`bool`, default `false`).
  - Documented disposable optional caches `render_cache/bgm_inst.wav` (48 kHz stereo float32) and `render_cache/vocal_clean.wav` (48 kHz mono float32).
  - Updated `ProjectSummary`, `ExportRequest`, and `save_project_mix`; `export_mix_wav` streams `((1 - alpha) * inst + alpha * raw) * bgm_lin` and substitutes `vocal_clean.wav` when requested and valid, safely falling back to raw WAVs when cache files are missing/corrupt.
  - Zero ML/AI dependencies added to `singee-core-shared`, `singee-audio`, or `singee-project`.
- **Native Apple ML, Assets & Audio** (`native/apple/`):
  - `SingeeAssets/ModelPackManager.swift`: Catalog entry `stem-mdx-inst-hq-3` (conservatively marked `nonCommercialOnly: true`), lifecycle states (`notInstalled`, `installedPendingLicense`, `ready`, `downloading`, `failed`), canonical directory SHA-256 (matching Python converter byte-for-byte), atomic local `.aimodel` import, license acceptance persistence, and pack removal.
  - `SingeeAppleML/OfflineAudioIO.swift`: Dedicated 44-byte IEEE-754 float32 WAV writer (`formatTag = 3`, matching `singee-project::WavFloatReader`) with `.tmp` + `fsync` + atomic replace, plus `AVAudioConverter` Mastering resampler (`primeMethod = .normal`, verified 0-sample 48k→44.1k→48k shift).
  - `SingeeAppleML/CoreAIStemSeparator.swift`: `#if canImport(CoreAI)`-guarded offline MDX-Net separator using `AIModel.specialize` + `AIModelCache` (released immediately upon return), `vDSP_DFT_zrop` STFT/iSTFT (`n_fft = 6144 = 3 * 2048`), 25% overlap raised-cosine crossfade, and `extractVocalRemovingInstrumental` helper for Stage 2 residual cleanup.
  - `SingeeAppleML/OfflineEchoCanceller.swift`: Zero-model-pack multi-window 16 kHz GCC-PHAT delay estimator with 48 kHz `[-24, +24]` refinement + 2-channel gradient-constrained overlap-save PBFDAF (`hop = 256`, `fftSize = 512`, 40 partitions = 213 ms, vectorized via `vDSP`, offline 30th-percentile double-talk gate, 2 adaptation passes + final tracking pass).
  - `SingeeAudioMac/MacMixPlayer.swift`: Added synchronized 3rd `AVAudioPlayerNode` (`bgmInstNode`), `setOriginalVocalMix(_:)`, and playhead/state-preserving `replaceVocalTrack(url:)` for instant A/B comparison.
- **SwiftUI UI & Regression Harness** (`apps/Singee/`, `ops/check-macos-ui.swift`):
  - Added `AI 伴奏与人声处理` card in `MixExportView` (offline AI vocal removal, continuous `原唱音量` slider without `step:`, `外放人声提取`, `原始人声 / 提取人声` A/B toggle, optional AI residual cleanup toggle, measured ERLE/delay strip with one-click alignment apply, progress/cancel, cache clear).
  - Added `ModelPackSheet.swift` showing license, attribution, non-commercial badge, size, canonical SHA-256, conversion command copy, local `.aimodel` import, license acceptance, and pack removal.
  - Added pre-recording `AI 去原唱` / `恢复原文件` in `RecordView` `.filePlayback` mode (cached under `Application Support/Singee/SeparatedCache/` with SHA-256-hashed filenames) and updated built-in speaker hint.
  - Extended `ops/check-macos-ui.swift` with `ai-processing-controls-present` and `model-pack-sheet-opens-and-closes` (16 total checks).
- **Reproducible Model Conversion & Licensing** (`tools/model-convert/convert_mdx_to_coreai.py`, `tools/model-convert/README.md`, `MODEL_LICENSES.md`):
  - Added Apache-2.0 conversion script with pinned ONNX SHA-256 (`317554b07fe1ea5279a77f2b1520a41ea4b93432560c4ffd08792c30fddf9adc`), `model-manifest.json` generation, and `--install` support. No weights committed to Git.

## 2. Automated Checks Run

| Check | Exact Command | Result |
| --- | --- | --- |
| Contract codegen & sync | `bash ops/codegen.sh` | **PASS** (exit 0; 3 schemas valid, `contracts/gen` updated) |
| Offline synthetic acceptance & Rust tests (36 tests) | `CI=true bash ops/ci-acceptance.sh` | **PASS** (exit 0; `singee-audio` 10+1, `singee-bridge` 5, `singee-core-shared` 5, `singee-project` 14+1) |
| Rust lint | `cargo clippy --workspace --all-targets -- -D warnings` | **PASS** (exit 0, 0 warnings) |
| XCFramework build (3 targets) | `bash ops/build-xcframework.sh` | **PASS** (exit 0; `aarch64-apple-darwin`, `aarch64-apple-ios`, `aarch64-apple-ios-sim`) |
| Shell syntax & lint | `bash -n ops/ci-acceptance.sh && shellcheck -x ops/ci-acceptance.sh` | **PASS** (exit 0) |
| Architecture gates (7/7) | `CI=true bash ops/check-architecture.sh` | **PASS** (exit 0; `failures=0 unverified=0`) |
| Ops Python tests | `python3 -m unittest discover -s ops -p 'test_*.py'` | **PASS** (exit 0; 16/16) |
| Swift/C package tests (macOS) | `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test --package-path native/apple` | **PASS** (exit 0; 39/39, 0 warnings, incl. 7 new `StemAndEchoTests`) |
| iOS 27 Simulator Swift 6 typecheck | `swiftc -typecheck -warnings-as-errors -swift-version 6 -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target arm64-apple-ios27.0-simulator` on `SingeeAssets` & `SingeeAppleML` | **PASS** (exit 0, 0 warnings) |
| iOS 27 Device Swift 6 typecheck | `swiftc -typecheck -warnings-as-errors -swift-version 6 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -target arm64-apple-ios27.0` on `SingeeAppleML` | **PASS** (exit 0, 0 warnings) |
| Legacy CoreML check | `grep -rn --exclude-dir=.build 'import CoreML' native/apple/` | **PASS** (0 matches) |
| Model pack conversion & manifest check | `convert_mdx_to_coreai.py --install` + `python3 ops/manifest.py verify-model-manifest` | **PASS** (exit 0; 498/498 ops, `66,829,446` bytes / `63.73 MiB`, canonical SHA-256 `52e53a32d18d38772d4794f7e2a943978be501f006be0ab8f0a00d0ecc959355`) |
| Xcode project generation | `rm -rf .runtime/DerivedData && make xcodeproj` | **PASS** (exit 0) |
| `SingeeMac` Debug build | `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeMac -configuration Debug -sdk macosx -destination 'platform=macOS,arch=arm64' -derivedDataPath .runtime/DerivedData CODE_SIGNING_ALLOWED=NO build` | **PASS** (exit 0; 0 Swift/C warnings) |
| `SingeeIOS` Simulator build | `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath .runtime/DerivedData CODE_SIGNING_ALLOWED=NO build` | **PASS** (exit 0; 0 Swift/C warnings) |
| `SingeeIOS` Device build | `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath .runtime/DerivedData CODE_SIGNING_ALLOWED=NO build` | **PASS** (exit 0; 0 Swift/C warnings) |

*Note*: Standalone `xcrun coreai-build` CLI in `MetalToolchain-v27.1` currently has a dyld symbol mismatch against macOS 27.2's `CoreAIAsset.framework`; Singee does not invoke `coreai-build` and instead specializes `.aimodel` bundles via Apple's runtime `AIModel.specialize(contentsOf:options:cache:cachePolicy:)`.

## 3. Real-Apple-ML & Real-Recording Benchmark (Read-Only on `take-20261218-195448`)

Outputs were written strictly to a temporary `.runtime/bench/` directory (deleted after inspection); the user's `.singee` bundle was never modified.

- **Canonical SHA-256 parity (Swift `ModelPackManager` vs Python converter)**: exact match (`52e53a32d18d38772d4794f7e2a943978be501f006be0ab8f0a00d0ecc959355`, `66,829,446` bytes); initial state reported `installedPendingLicense`.
- **Raw `CoreAI` tensor probe** (`[1, 4, 3072, 256]`, `float32`):
  - `AIModel.specialize(.default)`: `1.27 s`
  - First run: `1.865 s`; warm run: `0.254 s` per 5.94 s chunk (~23× real-time)
  - Parity vs PyTorch: `maxErr = 0.000182`, `rmsErr = 0.000012`, `relErr = 0.0030%`
- **End-to-end Swift `CoreAIStemSeparator.separateInstrumental`** (20 s slice `t=30..50s` of `bgm_raw.wav`, 48 kHz stereo float32):
  - Elapsed: `5.48 s` (5 chunks, `960,000` frames, 48 kHz, `tag = 3`, all finite)
  - Phase shift vs original side channel: `0 samples` (`corr = 0.9975`, side `300–3000 Hz` `-0.1 dB`, mid `300–3000 Hz` `-3.5 dB`)
  - Parity vs PyTorch `torch.stft` + `onnx2torch` + `torch.istft` (`t=0.5..3.5s` interior): **`corr = 0.999988`**, `rel_rms_err = 0.496%`, `max_abs_diff = 0.00039`
- **End-to-end Swift `OfflineEchoCanceller.cancelEcho`** (full 109.35 s speaker-mode `take-20261218-195448`, Release build):
  - Elapsed: `3.37 s` (~32× real-time), `5,249,024` mono frames (`tag = 3`, 48 kHz)
  - Delay detection: `detected = true`, `delay = +40.46 ms` (`1942` samples @ 48 kHz), `z = 159.4`
  - Overall conservative lower-30%-block ERLE: `5.52 dB`; individual low-vocal echo-only 1 s windows reached `+10.87 dB` (`t=20s`), `+14.22 dB` (`t=77s`), `+14.90 dB` (`t=101s`), and **`+16.70 dB`** (`t=99s`, RMS `0.0164 -> 0.0024`); loudest singing window (`t=79s`) dropped only `0.59 dB` (RMS `0.0421 -> 0.0393`).
- **Stage 2 `extractVocalRemovingInstrumental`** (10 s slice `t=95..105s` of AEC output):
  - Elapsed: `2.80 s` (2 chunks, `480,000` mono frames, `tag = 3`, all finite, additional RMS change `-0.48 dB`).

## 4. Live macOS 27 UI Regression (`ops/check-macos-ui.swift`)

- **Command**:
  ```sh
  codesign --force --deep --sign - --entitlements apps/Singee/Resources/macOS/Singee.entitlements .runtime/DerivedData/Build/Products/Debug/Singee.app
  SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift ops/check-macos-ui.swift
  ```
- **Result**: **16/16 PASS, 0 FAIL** (exit 0), including `ai-processing-controls-present` (`extract=true separate=true slider=false`) and `model-pack-sheet-opens-and-closes` (`opened=true foundClose=true closed=true`).
- **Screenshots visually verified**: `.runtime/regression/record.png`, `.runtime/regression/projects.png`, `.runtime/regression/model_sheet.png`.

## 5. Explicitly Unverified Items

- Subjective human listening quality of the separated instrumental (`bgm_inst.wav`), extracted speaker-mode vocal (`vocal_clean.wav`), and real-time `原唱音量` slider blending in `Singee.app`: **unverified**.
- Interactive end-to-end UI clicks on `同意许可并启用`, `AI 去除原唱`, `提取干净人声`, `原始人声 / 提取人声` A/B toggle, `移除模型包`, and `本地伴奏` `AI 去原唱` (intentionally skipped in `ops/check-macos-ui.swift` to preserve the user's explicit license decision): **unverified**.
- Real-time `MacMixPlayer` 3-node synchronized playback & `export_mix_wav` listening audit with `0 < originalVocalMix < 1`: **unverified**.
- Full `SINGEE_HARDWARE_ACCEPTANCE=1` suite, wired `< 12 ms` RTL, Bluetooth auto-disable toggle on live AirPods Pro switch, Mode B crash/exit recovery, and physical iOS 27 device execution / memory pressure (Jetsam) during `CoreAI` separation: **unverified**.
