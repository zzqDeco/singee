# Phase 2.6 Verification: 3-Stage Clean-Vocal Pipeline (`DeepFilterNet3` on CoreAI)

Date: 2026-12-19

## Summary

Phase 2.6 resolves the vocal degradation, spectral hollowing, and residual noise reported on the real built-in-speaker take `take-20261219-194806.singee` by replacing aggressive single-frame Wiener spectral gating with a dedicated **3-stage offline clean-vocal pipeline** (streaming real-time BG removal during recording was explicitly deferred per user request):

- **Root causes diagnosed on `take-20261219-194806.singee` (Phase 2.5 baseline)**:
  1. **Cross-mode acoustic profile `priorDeltaLag` double-shift**: Calibrating in `system_managed_mix` (`nominalLagSamples48 = 2194`) and recording in `system_passthrough` (`estimatedDelaySamples = 2257`, `deltaLag = +63` samples) rotated the MAP prior by `63` samples when `X` was already shifted to `2257`, creating an `89.3°` phase mismatch and a phantom lag-`2194` prior pull.
  2. **Swiss-cheese spectral holes before Stage 2 MDX-Net**: Aggressive per-bin single-frame Wiener + `TinyResidualMLP` post-filtering punched `> 18 dB` holes across `63.7%` of strong `300–4000 Hz` vocal bins and crushed `2.5–6 kHz` vocal harmonics by `-19.69 dB`, starving Stage 2 `UVR-MDX-NET` of clean harmonic structure.
  3. **No 48 kHz vocal-trained neural denoiser**: `TinyResidualMLP` (`8 -> 24 -> 1`) had only `~240` parameters and operated bin-by-bin without temporal/inter-harmonic modeling, leaving room noise and inter-harmonic hiss in `vocal_clean.wav` (`-72.07 dBFS` on `take-194806`, `-71.07 dBFS` on `take-220716`).

Implemented changes:

1. **Stage 1 — Hole-Free AEC Handoff & Cross-Mode Prior Fix (`native/apple/Sources/SingeeAppleML/OfflineEchoCanceller.swift`, `SpeakerAcousticProfile.swift`)**:
   - Widened `profileMaxDeltaLagSamples` from `256` to `4_800` (`±100 ms`) so acoustic profiles remain reusable across `system_managed_mix` and `system_passthrough` routing changes.
   - Replaced bulk `priorDeltaLag` rotation with 2-parameter broadband linear prior adaptation `estimateProfilePriorAdaptation` (`gainScale ∈ [0.25, 3.5]`, fractional `subLagSamples ∈ [-4.0, +4.0]` at `0.1`-sample resolution over `200–4000 Hz`) inside `solveHammersteinIRLS`.
   - Added `EchoCancellationOptions.preserveNaturalResidualForNeuralStage: Bool` and `applyNeuralStageFriendlyPostFilter`: preserves the linear+nonlinear additive residual `E = Y - H * X` strictly untouched (`g = 1.0`) during active singing (`u >= 0.28`) while applying smooth `±8`-bin wide-band gap attenuation (`g >= 0.08`) during pauses so downstream `UVR-MDX-NET` and `DeepFilterNet3` receive full, un-holed vocal harmonics.
2. **Stage 3 — 48 kHz CoreAI `DeepFilterNet3` Enhancer & Converter (`tools/model-convert/convert_dfnet3_to_coreai.py`, `native/apple/Sources/SingeeAppleML/CoreAIDeepFilterNet3Enhancer.swift`, `native/apple/Sources/SingeeAssets/ModelPackManager.swift`)**:
   - Added `tools/model-convert/convert_dfnet3_to_coreai.py` converting upstream `DeepFilterNet3.zip` (`MIT OR Apache-2.0`, `"nonCommercialOnly": false`, SHA-256 `49c52edc8947ae1f9bf50d81530beaf3a2c3245aeaf34b6f31ff535cd22284d2`) into a stateful `S = 50`-frame (`0.50 s`) CoreAI `.aimodel` bundle (`fp32`, `9.42 MiB`, canonical SHA-256 `6cf90139a414812a4733331d9d9d6bc3a369b35532de602ee435a83ed475d2d3`) carrying all 5 GRU hidden states (`h_in/h_out [5, 1, 256]`) across chunk boundaries (`2×50` vs `100`-frame unchunked parity `<= 2.12e-6`, all 133 checkpoint tensors accounted for).
   - Registered `ModelPackCatalog.vocalDenoiseID = "denoise-dfnet3"` in `ModelPackManager` with per-pack config resolution (`dfnet3_config.json` vs `stem_config.json`).
   - Implemented `DFNet3DSPProcessor` (`Accelerate` `vDSP_DFT_zrop` exact `libDF` 48 kHz `960/480` Vorbis STFT, causal ERB + complex unit-norm features, `convLookahead = 2` shift, ERB gain mask on bins `96..<481` + 5-tap complex multi-frame Deep Filtering on bins `0..<96`, `d = 480` latency trim) and `CoreAIDeepFilterNet3Enhancer` with unity-restored operating-level normalization for quiet built-in mic takes.
3. **macOS App 3-Stage Wiring & 2-Pack Model Manager (`apps/Singee/Sources/Shared/Mac/SingeeSessionStore.swift`, `ModelPackSheet.swift`, `MixExportView.swift`)**:
   - Wired Stage 1 (`OfflineEchoCanceller` with `preserveNaturalResidualForNeuralStage: true`) -> Stage 2 (`UVR-MDX-NET-Inst_HQ_3`) -> Stage 3 (`DeepFilterNet3`), serialized via `coreAIGate`, including direct Stage 3 denoise on `vocal_raw.wav` when no speaker bleed is detected (headphone recordings).
   - Updated `ModelPackSheet` with a segmented `Picker` (`picker-model-pack`) managing both optional packs (`stem-mdx-inst-hq-3` and `denoise-dfnet3`) and permissive-license badge display, preserving zero-model-pack independence and all existing accessibility identifiers.

No Rust crates, UniFFI/C-ABI contracts, or `project.json` schema fields changed. `singee-audio`, `singee-project`, and `singee-core-shared` remain completely ML-free, and `vocal_raw.wav` / `bgm_raw.wav` remain strictly immutable.

## Integration Fixes Resolved

1. **Swift 6.4 / Apple 27 `CoreAI` & Concurrency strictness**:
   - Added `isContiguous(_ strides: Span<Int>, matching contig: [Int])` and `try` on throwing `NDArray` buffer views in `CoreAIDeepFilterNet3Enhancer.swift` because Swift 6.4 exposes `NDArray` view strides as `Span<Int>`.
   - Captured immutable `stage2InputURL` / `stage3InputURL` snapshots before `inferenceGate.withLock` in `SingeeSessionStore.swift` to satisfy Swift 6 `#SendableClosureCaptures`.
2. **Swift-vs-PyTorch Exact Numerical Parity & Quiet-Mic Operating-Level Normalization**:
   - Initial live `DFNet3EnhancerTests` run reported `proj = 0.6726808` on a continuous 1.4 s unmodulated 6-sine drone. Cross-checking against Python PyTorch `DeepFilterNet3` on the identical waveform yielded `proj = 0.672680` (`< 1e-6` difference), confirming exact DSP and CoreAI parity; on an articulated 3-note formant vocal phrase, `DeepFilterNet3` achieved `proj = 0.9581` and `41.22 dB` pause drop.
   - Real-take diagnostics on `take-20261219-194806.singee` (`peak = -22.70 dBFS`, Verse 1 RMS `-44.8 dBFS`) revealed that `libDF`'s fixed `UNIT_NORM_INIT = [0.001, 0.0001]` (`tau = 1.0 s`) and `1e-10` (`-100 dB`) ERB power floor attenuated soft opening singing (`16–28 s`) by `-15` to `-35 dB` when fed raw at `-45 dBFS`. Adding transparent unity-restored operating-level scaling (`preGain = min(16.0, 0.5 / peak)` when `1e-4 <= peak < 0.5`, divided back by `preGain` after `synthesizeAndTrim`) lifted `16–28 s` Verse 1 preservation to `-1.5..-2.0 dB` (`corr = 0.931–0.953` on raw mic) while still driving `0–16 s` pauses to `-79.5..-98.8 dBFS` (and `-129.14 dBFS` / `-156.61 dBFS` in the full 3-stage pipeline).

## Verification Claims (Separated)

### 1. Model Conversion, Manifest & Architecture Gates (`PASS`)
- Converter & local install:
  - Command: `OMP_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1 .runtime/ml-venv/bin/python -u tools/model-convert/convert_dfnet3_to_coreai.py --install --accept-license`
  - Result: **PASS** (`19 s`; `133/133` tensors verified, `erbWidths` sum `= 481`, `2×50` vs `100`-frame parity `mask=6.56e-07`, `coefs=8.79e-07`, `h=2.12e-06`, installed to `~/Library/Application Support/Singee/Models/denoise-dfnet3/`).
- Model manifest verification:
  - Command: `python3 ops/manifest.py verify-model-manifest --manifest .runtime/models/denoise-dfnet3/model-manifest.json`
  - Result: **PASS** (`OK: model manifest verified (1 pack(s))`).
- Architecture gates (re-run after all final edits):
  - Command: `CI=true bash ops/check-architecture.sh`
  - Result: **7/7 PASS** (`failures=0 unverified=0`).

### 2. Offline Synthetic Acceptance & Unit Tests (`PASS`)
- Rust CI acceptance & schema checks:
  - Command: `CI=true bash ops/ci-acceptance.sh`
  - Result: **PASS** (**62/62** Rust unit & integration tests + schema validation + manifest smoke checks).
- Release Apple ML / AEC / DFNet3 tests (includes live CoreAI `denoise-dfnet3` inference):
  - Command: `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test -c release --package-path native/apple --filter "DFNet3EnhancerTests|SpeakerAcousticProfileTests|StemAndEchoTests"`
  - Result: **PASS** (**17/17** in `9.214 s`, `0` warnings; `testCoreAIDeepFilterNet3EnhancerRealModelDenoises48kVocalIfInstalled` passed in `0.744 s` on quiet `-22 dBFS` peak articulated formant vocal + `-50 dBFS` hiss; `testCrossModeProfileLagOffsetAndNeuralHandoffEliminatesPhantomEchoAndPreservesSingingSpectrum` passed in `1.104 s`).
- Full Apple Swift package suite:
  - Command: `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test --package-path native/apple`
  - Result: **PASS** (**55/55**, `0` failures, `0` compiler warnings).

### 3. Xcode Multi-Target Builds & Codesign (`PASS`)
- `xcodegen generate --spec apps/Singee/project.yml` -> **PASS**.
- Commands (all with `CODE_SIGNING_ALLOWED=NO`, `-derivedDataPath .runtime/DerivedData`):
  - `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeMac -configuration Release -destination 'platform=macOS' build` -> **PASS** (`0` compiler warnings).
  - `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -destination 'generic/platform=iOS Simulator' build` -> **PASS** (`0` compiler warnings).
  - `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -destination 'generic/platform=iOS' build` -> **PASS** (`0` compiler warnings).
- Ad-hoc codesign & strict verify:
  - `codesign --force --deep --sign - .runtime/DerivedData/Build/Products/Release/Singee.app && codesign --verify --deep --strict .runtime/DerivedData/Build/Products/Release/Singee.app` -> **PASS**.

### 4. Real-Take 3-Stage Re-Processing & Real-Apple-ML (`CoreAI` + `MusicUnderstanding`) (`PASS`)
Executed with a temporary Release Swift helper (removed via `trap`) linking `SingeeAppleML`, `SingeeAssets`, and `SingeeCore`, using the saved acoustic profile `~/Library/Application Support/Singee/AcousticProfiles/cf05c43c8f40142e.json` (`nominalLag=2194`, `erleTotal=28.22 dB`), `stem-mdx-inst-hq-3`, and `denoise-dfnet3`:

| Take (`dur`) | Stage Timings (`S1 AEC / S2 MDX / S3 DF3 / Polish`) | S1 AEC (`delay / z / ERLE / prof / drift`) | Strict Pause `vocal_clean` (`before -> after`) | Strict Pause `pol+fader` (`before -> after`) | Singing Preservation (`before -> after`, `corr`) | Vocal Bands (`100–400 / 400–2500 / 2.5–6 kHz`, `before -> after`) | `xcorr z@2194` & WAV Health (`nan / cleanPeak`) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `take-20261219-194806` (`89.0 s`) | `2.51 s / 6.41 s / 18.55 s* / 9.80 s` | `47.02 ms (2257) / 136.2 / 4.57 dB / yes / 0.0 ppm` | `1–14 s`: `-72.07 -> -156.61 dBFS` (`0–15 s`: `-129.14 dBFS`) | `-79.23 -> -169.87 dBFS` (`+15.0 dB` fader) | Verse 1 `16–28 s`: `-4.84 -> -2.14 dB` (`0.823 -> 0.853`)<br>Chorus `60–80 s`: `-2.31 -> -1.27 dB` (`0.870 -> 0.880`) | `-2.59 -> -1.16 dB`<br>`-1.19 -> -0.93 dB`<br>`-19.69 -> -18.03 dB` | `2.16 -> 2.01`<br>`0 NaN / -23.42 dBFS` |
| `take-20261218-220716` (`93.2 s`) | `2.60 s / 3.44 s / 4.42 s / 2.93 s` | `47.69 ms (2289) / 161.5 / 6.67 dB / yes / 0.0 ppm` | `1–12 s`: `-71.07 -> -103.80 dBFS` | `-80.57 -> -112.67 dBFS` (`+12.0 dB` fader) | Active `20–50 s`: `-4.05 -> -2.83 dB` (`0.741 -> 0.749`) | `-3.47 -> -2.22 dB`<br>`-5.17 -> -4.02 dB`<br>`-15.33 -> -13.76 dB` | `1.84 -> 1.76`<br>`0 NaN / -19.32 dBFS` |
| `take-20261218-210702` (`304.4 s`) | `9.55 s / 10.46 s / 13.20 s / 10.35 s` | `47.71 ms (2290) / 131.2 / 4.86 dB / yes / 0.0 ppm` | `10–16 s` pure pause: `-88.74..-91.53 dBFS` | `10–16 s` `pol`: `-109.76..-118.27 dBFS` | Active `30–70 s`: `-4.47 -> -3.31 dB` (`0.691 -> 0.713`) | `-4.36 -> -2.89 dB`<br>`-4.35 -> -3.58 dB`<br>`-13.61 -> -11.58 dB` | `1.76 -> 1.79`<br>`0 NaN / -10.67 dBFS` |

\* First run warmed the CoreAI specialization cache; warmed Stage 3 `DeepFilterNet3` throughput was `4.42 s` for `93.2 s` (`~21x` real-time) and `13.20 s` for `304.4 s` (`~23x` real-time).

Additional harmonic-vs-noise breakdown on `take-20261219-194806` Chorus (`60–80 s`, `150–4000 Hz`):
- Top-10% vocal harmonic peak retention: **`-1.01 dB`**
- Bottom-30% inter-harmonic noise floor drop: **`-5.02 dB`**
- Settled auto-tune pitch error (`renderProjectVocalPolish`): `34.7¢ -> 10.3¢` (`158` notes on `take-194806`), `31.5¢ -> 16.7¢` (`148` notes on `take-220716`), `35.4¢ -> 13.5¢` (`582` notes on `take-210702`).

**Raw WAV Immutability (all 6 SHA-256 hashes verified byte-identical before and after):**
- `take-20261219-194806.singee/vocal_raw.wav`: `cc3e69dffd736705eb68790cc59e06206e476e0c212f0c86ce601f0998f49271`
- `take-20261219-194806.singee/bgm_raw.wav`: `1a2aef1a6b20db18c78ea006aa0218c1e4fd78da11e02ea42ee998444820fcc0`
- `take-20261218-220716.singee/vocal_raw.wav`: `db2f1d1993d51fe4f94a41615a7d335142eb4b81f45a9c897dfa436c58551c0a`
- `take-20261218-220716.singee/bgm_raw.wav`: `06e157ea6cc2a76c07be93295ba9c7f38735bdb0985804d0e71a8097ed68d6c5`
- `take-20261218-210702.singee/vocal_raw.wav`: `a9c01b7f227dadd854606335f67d5d6441e5374cc57b725f9e39ee098cb2139a`
- `take-20261218-210702.singee/bgm_raw.wav`: `6a4691d1c75bee06eaaec4664b2714a84375fa55246f6faad700ac539d425d3f`

### 5. macOS Accessibility UI Regression (`PASS`)
- Command: `pkill -9 -x Singee 2>/dev/null || true; sleep 1.5; SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift ops/check-macos-ui.swift .runtime/DerivedData/Build/Products/Release/Singee.app`
- Result: **22/22 passed, 0 failed**, including `[PASS] model-pack-sheet-opens-and-closes`, `[PASS] speaker-calibration-sheet-opens-and-closes`, `[PASS] one-click-ai-and-drawers`, and `[PASS] polish-presets-present-and-interactive`.

### 6. Explicitly `unverified`
- `SINGEE_HARDWARE_ACCEPTANCE=1` live microphone / audio-interface end-to-end recording loop with Phase 2.6 changes: **unverified**.
- Physical iOS 27 device execution and CoreAI `DeepFilterNet3` runtime on iOS hardware: **unverified** (only `generic/platform=iOS` and `generic/platform=iOS Simulator` compilation verified).
- Dual independent USB DAC + USB mic hardware clock-drift session: **unverified** (covered by synthetic unit tests only).
- Subjective listening evaluation of the re-processed `vocal_clean.wav` / `vocal_polished.wav` files: **unverified** (awaiting user playback in relaunched `Singee.app`).
- Streaming real-time BG removal during live recording: **explicitly deferred** per user request (not implemented).
