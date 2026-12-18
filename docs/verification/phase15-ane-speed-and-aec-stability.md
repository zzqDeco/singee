# Phase 1.5 Verification: ANE Acceleration & Stereo PBFDAF Stability

Date: 2026-12-18  
Host: Apple M1 Pro (8-core CPU, 14-core GPU, 16-core Apple Neural Engine), macOS 27.2, Xcode 27 toolchain (Swift 6.4).

## 1. Root-Cause Findings

### 1.1 Distorted Playback on `take-20261218-210702`
- **Raw recordings untouched & clean**:
  - `bgm_raw.wav` (`304.344 s`, `14,608,509` stereo frames @ 48 kHz) vs `vocal_raw.wav` (`304.355 s`, `14,609,024` mono frames @ 48 kHz; delta `11 ms`).
  - Leading `10.501 s` (`504,070` frames) is intentional alignment silence recorded before playback started.
  - From `10.5 s` to `304.3 s`: `0` zero-run dropouts (`>= 4` frames), `0` callback-boundary jumps (`max |d1| = 0.0486`), `0` clipping (`peak = 0.1001`, `-20 dBFS`), and `0` clock drift against acoustic bleed in `vocal_raw.wav` (GCC-PHAT locked at `+47.88 ms`, `z = 58.8–103.5` across `5–280 s`).
  - Previously generated `render_cache/bgm_inst.wav` was also clean (`peak = 0.0948`, `0` jumps).
- **Actual culprit**: derived cache `render_cache/vocal_clean.wav` diverged (`rms = 6.4316`, `peak = 199.2401` / `+46 dBFS`, `5,895,177` jumps `> 0.15`, narrowband oscillation at `421.8 Hz`). Because the project had `useCleanVocal = true`, mixing `+46 dBFS` oscillation against `-38 dBFS` accompaniment drove `MacMixPlayer`'s `-1.0 dBFS` `PeakLimiter` on the main mixer bus, crushing and modulating the heard accompaniment.
- **DSP defect (`native/apple/Sources/SingeeAppleML/OfflineEchoCanceller.swift`, `runStereoPBFDAF`)**:
  - Under near-collinear stereo sections (`L/R corr ≈ 0.97` around `422 Hz` at `45–75 s`), the 2×2 stereo normal matrix becomes rank-1 singular (`W_L - W_R` nullspace unconstrained). Without L2 weight leakage, `114,000+` updates drifted `W_L` and `W_R` toward `±50.0` bounds until positive feedback oscillation occurred, amplified further by Stage 2 AI residual cleanup.

### 1.2 Offline AI Processing Latency
- `CoreAI` was already executing on the **GPU** (`SpecializationOptions.default`: `250.6 ms/chunk` vs `cpuOnly`: `1000.7 ms/chunk` for FP32).
- Four bottlenecks inflated total wall-clock time on a 5-minute track (`~94 s` Release; `~360 s` earlier Debug):
  1. `NDArray(scalars:shape:)` generic-sequence copy (`248.03 ms/chunk` CPU) -> replaced with pre-allocated `NDArray(shape:scalarType:)` + scoped `mutableView` memcpy (`0.61 ms/chunk`, `406×` faster).
  2. Serial `AVSampleRateConverterAlgorithm_Mastering` `.max` resampling (`8.22 s/pass`) -> replaced with parallel L/R `AVSampleRateConverterAlgorithm_Normal` `.max` (`primeMethod = .normal`, `32,768`-frame buffers; `0.19 s/pass`, `43×` faster, `0`-sample round-trip shift).
  3. FP32 weights (`63.73 MiB`) could not target the 16-core ANE (`250 ms/chunk` GPU fallback) -> default `--precision fp16` export (`31.92 MiB`, external I/O remains `float32`) + ANE-first `.persistent` `AIModelCache` specialization (`122.1 ms/chunk`, `48.6×` RT, `1.70 ms` cached load; quiet-signal parity `corr = 0.999777` vs FP32; graceful fallback `.gpu` -> `.default`).
  4. `echoUseAIResidualCleanup` defaulted to `true`, triggering a serialized second full CoreAI pass -> changed default to `false` (remains opt-in inside the vocal detail drawer) so one-click processing runs CPU PBFDAF and ANE stem separation concurrently.

## 2. Changes Implemented

- `native/apple/Sources/SingeeAppleML/OfflineEchoCanceller.swift`:
  - Raised `activeRefThreshold` to `max(1e-7, 0.05 * medianActiveERef)`, precomputed `vocalPeak` and `safeSampleClamp = max(1.0, min(4.0, 1.5 * vocalPeak))`, bounded weights to `[-10.0, 10.0]`, retuned `passMus = [0.24, 0.20, 0.02]`.
  - Added scale-invariant spectral floor + regularization (`reg = max(0.06 * meanPower, 1e-4)`, `binFloor = 0.04 * meanPower`) and Leaky NLMS decay (`leak = 1.0 - 1.0e-3 * mu * gate`).
  - Added per-block predicted-echo energy guard (`predScale` scaling / `0.0` bypass on divergence), final-pass `fallbackToVocal` guard (`blockErrEnergy > 1.5 * micE + 1e-7`), and `0.5×` weight damping on diverged blocks.
- `native/apple/Sources/SingeeAppleML/OfflineAudioIO.swift`:
  - Switched `resampleMono` to `AVSampleRateConverterAlgorithm_Normal` (`.max`, `primeMethod = .normal`, `32,768`-frame buffers) and parallelized `resampleStereo` via `DispatchQueue.concurrentPerform` for buffers `>= 48,000` frames when sample rates differ.
- `native/apple/Sources/SingeeAppleML/CoreAIStemSeparator.swift`:
  - Added `loadSpecializedFunction(at:functionName:)` preferring `.neuralEngine` -> `.gpu` -> `.default` with `cachePolicy: .persistent`.
  - Added reusable `NDArray` + `copySpectrogram(_:dimF:dimT:into:)` keeping the `~Escapable` `mutableView` borrow scoped strictly before `await fn.run(...)`.
  - Reused `MDXSTFTProcessor` inverse buffers (`inverseInto`) and cached `cachedInvWinSum` across matching chunk shapes; removed duplicate disk read in `extractVocalRemovingInstrumental`.
- `native/apple/Sources/SingeeAssets/ModelPackManager.swift`:
  - Updated `stem-mdx-inst-hq-3` catalog entry to `v1.1.0`, `sizeBytes = 33_450_000`, and FP16/ANE summary text.
- `native/apple/Tests/SingeeAppleTests/StemAndEchoTests.swift`:
  - Added `testOfflineEchoCancellerCollinearStereoAndQuietIntroNeverDiverges` (`24 s`, `4 s` near-silent intro, `L/R corr > 0.99`, `421.8 Hz` + `843.6 Hz` tones, `+48 ms` RIR with `|W| > 1`).
  - Extended `testCoreAINDArrayCopySpectrogramAndElementStrides` to test repeated `NDArray` reuse across dictionary copies.
- `tools/model-convert/convert_mdx_to_coreai.py`:
  - Bumped preset `stem-mdx-inst-hq-3` to `1.1.0`, added `--precision {fp16,fp32}` (default `fp16` via `_FP16CoreWrapper` with `torch.export` symbolic tracing only — no eager CPU FP16 forward), and added `--reset-license` while preserving an existing `licenseAccepted: true` on `--install` upgrades.
- `apps/Singee/Sources/Shared/Mac/SingeeSessionStore.swift` & `MixExportView.swift`:
  - Changed `echoUseAIResidualCleanup` default to `false` and updated the checkbox label to clarify it is opt-in and slower.

## 3. Verification Matrix (Separated Claims)

### 3.1 Contract Sync, Architecture Gates & Unit/RT Tests
- `python3 ops/manifest.py verify-model-manifest --manifest .runtime/models/stem-mdx-inst-hq-3/model-manifest.json` -> `OK: model manifest verified (1 pack(s))`
- `python3 -m unittest discover -s ops -p 'test_*.py'` -> `Ran 16 tests ... OK`
- `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test --package-path native/apple` -> **40/40 passed, 0 failures** (`8.405 s`)
- iOS 27 Swift 6 typechecks (`xcrun swiftc -typecheck -warnings-as-errors -swift-version 6` on `SingeeAssets` and `SingeeAppleML` for `arm64-apple-ios27.0-simulator` and `arm64-apple-ios27.0`) -> **PASS, 0 warnings**
- `CI=true bash ops/ci-acceptance.sh` -> **PASS** (38/38 Rust tests + manifest smoke tests + `project.schema.json` conformance)
- `CI=true bash ops/check-architecture.sh` -> **7/7 PASS** (`failures=0 unverified=0`)

### 3.2 Real Apple ML & Local Recording Benchmarks (Release `-O`, M1 Pro, `304.35 s` Take)
- Converted & installed FP16 pack: `33,470,220` bytes (`31.92 MiB`), canonical SHA-256 `9645c06956591beaa05c2a44c2125a533c39d18707e289e3c25cc19300aba706`, existing `licenseAccepted: true` preserved.
- After purging compiled `CoreAI` cache (`CoreAIStemSeparator.purgeCompiledCache`):
  - `OfflineEchoCanceller` solo (`304.355 s`): **`10.09 s`** (`bleed=true`, `delayMs=+48.146`, `peakZ=133.35`, `erleDb=+3.32 dB`).
  - `CoreAIStemSeparator` cold (includes compiling FP16 ANE graph into `.persistent` cache, 70 chunks): **`14.41 s`**.
  - `CoreAIStemSeparator` warm (cached ANE graph, 70 chunks): **`10.48 s`** (`29.0×` real-time).
  - Concurrent `async let` (`separateInstrumental` + `cancelEcho`, simulating one-click process all): **`10.41 s` wall-clock** (`stem=10.41 s`, `aec=8.43 s`, `erleDb=+3.32 dB`).
- Repaired `render_cache/vocal_clean.wav` (atomically replaced; raw files untouched):
  - `vocal_clean.wav`: `nonfinite=0`, `rms=0.021734`, `peak=0.293093` (down from `199.2401`), `max_d1=0.083278`, `jumps_gt_0.15=0` (down from `5,895,177`).
  - Previously diverging `45–75 s` segment: `raw_peak=0.110782 / raw_rms=0.018007` -> `cln_peak=0.095060 / cln_rms=0.014654`.
  - FP16 `bgm_inst` output: `nonfinite=0`, `rms=0.012056`, `peak=0.094719`, `jumps_gt_0.15=0`.
  - Raw SHA-256 & mtime verified identical before and after:
    - `vocal_raw.wav`: `a9c01b7f227dadd854606335f67d5d6441e5374cc57b725f9e39ee098cb2139a` (`58,436,140` bytes)
    - `bgm_raw.wav`: `6a4691d1c75bee06eaaec4664b2714a84375fa55246f6faad700ac539d425d3f` (`116,868,116` bytes)

### 3.3 Xcode App Builds & Live macOS UI Regression
- `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeMac -configuration Release -destination 'platform=macOS' -derivedDataPath .runtime/DerivedData build CODE_SIGNING_ALLOWED=NO` -> **BUILD SUCCEEDED, 0 warnings**
- `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -destination 'generic/platform=iOS Simulator' -derivedDataPath .runtime/DerivedData build CODE_SIGNING_ALLOWED=NO` -> **BUILD SUCCEEDED, 0 warnings**
- `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -destination 'generic/platform=iOS' -derivedDataPath .runtime/DerivedData build CODE_SIGNING_ALLOWED=NO` -> **BUILD SUCCEEDED, 0 warnings**
- Ad-hoc sign (`codesign --force --deep --sign -` + `--verify --deep --strict`) -> **PASS**
- `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift ops/check-macos-ui.swift .runtime/DerivedData/Build/Products/Release/Singee.app` -> **19/19 passed, 0 failed**

### 3.4 Explicitly `unverified`
- Physical iOS 27 device ANE/CoreAI execution (`SingeeIOS` was built and typechecked for `arm64-apple-ios27.0`, not executed on an iPhone/iPad).
- Subjective listening check on the user's speakers/headphones after cache repair (`unverified` until the user plays the take).
- Long-term (`SINGEE_HARDWARE_ACCEPTANCE=1`) live capture loopback / thermal throttling run on other Apple Silicon families (M2/M3/M4) or Intel Macs.

---

## 4. Follow-Up Upgrade: Offline Multi-Frame Mid/Side STFT Cauchy-IRLS + Peak-Preserving Wiener RES & Default Stage 2 AI Cleanup

### 4.1 Root Cause on `take-20261218-220716` (`93.22 s`)
- **Scale-invariance & accompaniment check**: `render_cache/bgm_inst.wav` already suppressed the original singer by `-13.0` to `-14.5 dB` during `20–35 s` (`mid/side` dropped from `2.399` to `1.045`). Scaling `bgm_raw.wav` by `8×` (`-21 dBFS -> -3 dBFS`) before FP16 inference and dividing back yielded `corr = 0.99533`, ruling out FP16 precision as the cause of residual original vocals.
- **Actual culprit**: `render_cache/vocal_clean.wav` still carried speaker bleed (both original singer and background music) because:
  1. The adaptive 40-partition PBFDAF only achieved `2.95 dB` ERLE overall (`+5.40 dB` coherent original-singer suppression, `mean_coh = 0.6376`; `+7.77 dB` coherent BGM suppression, `mean_coh = 0.0703`) under ~70% double-talk, and its broadband `0.10 * meanPower` floor throttled `2.5–10 kHz` adaptation (`1.8–3.0 dB` actual vs `0.956` / `13.5 dB` linear coherence ceiling).
  2. Defaulting `echoUseAIResidualCleanup` to `false` skipped Stage 2 nonlinear accompaniment removal.

### 4.2 Changes Implemented
- `native/apple/Sources/SingeeAppleML/OfflineEchoCanceller.swift`:
  - Replaced `runStereoPBFDAF` with `runStereoSTFTIRLSCanceller`: centered 2048-pt / 512-hop Hann STFT stored bin-major (`scipy.signal.stft`-matched `0.5 / sum(win)` scaling), parallelized across 32 bin chunks via `DispatchQueue.concurrentPerform`.
  - 4-iteration Cauchy-IRLS solving a `14 × 14` Hermitian positive-definite system per bin (`taps = [-1, 0, 1, 2, 3, 4, 5]` on Mid and Side, `-10.7 ms .. +75 ms`) via `Double`-precision Cholesky with Tikhonov ridge (`1e-3 * tr` Mid, `5e-3 * tr` Side) and `||h||_2 <= 20` norm cap.
  - Added Stage 1B residual echo suppressor (RES): 15-bin median-smoothed residual coupling `alpha(f)` with an exponential late-reverb envelope (`0.85` decay), decision-directed a-priori SNR Wiener gain (`g_floor = 0.03`), and peak-preserving neighbor dilation (`max(g[f], 0.65 * max(g[f-1], g[f+1]))`) to protect narrowband singing harmonics and Hann mainlobes.
  - Public `EchoCancellationOptions` / `EchoCancellationResult` / `cancelEcho` API and GCC-PHAT delay estimator remain unchanged (`tailPartitions` retained for compatibility).
- `native/apple/Tests/SingeeAppleTests/StemAndEchoTests.swift`:
  - Added `testOfflineEchoCancellerSuppressesOriginalSingerAndBgmWithNonlinearSpeakerAndDoubleTalk` (`12 s`, centered original singer + stereo BGM through 50 ms asymmetric RIR + `+45 ms` delay + cubic speaker nonlinearity, mixed with user singing at `5–9 s`).
- `apps/Singee/Sources/Shared/Mac/SingeeSessionStore.swift` & `MixExportView.swift`:
  - Restored `echoUseAIResidualCleanup = true` by default and updated the checkbox label (`同时用 AI 深度清理残留伴奏（推荐）`).

### 4.3 Follow-Up Verification Results
- `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test --package-path native/apple` -> **41/41 passed, 0 failures** (`14.879 s` Debug).
- iOS 27 Swift 6 typechecks (`xcrun swiftc -typecheck -warnings-as-errors -swift-version 6` on `SingeeAppleML` for `arm64-apple-ios27.0-simulator` and `arm64-apple-ios27.0`) -> **PASS, 0 warnings**.
- `CI=true bash ops/ci-acceptance.sh` -> **PASS** (38/38 Rust tests + schema conformance).
- `CI=true bash ops/check-architecture.sh` -> **7/7 PASS** (`failures=0 unverified=0`).
- Release (`-O`) 2-stage repair & benchmarks (all 4 raw WAV SHA-256 hashes verified byte-identical before and after):
  - `take-20261218-220716.singee` (`93.22 s`): `stage1_aec = 1.72 s` (`delayMs = +47.729`, `peakZ = 156.68`, `erleDb = 8.15 dB`), `stage2_ai = 3.51 s` (22 chunks), `total_vocal = 5.23 s`; `nonfinite = 0`, `peak = 0.10963`, `jumps > 0.15 = 0`.
    - Intro BGM (`4–20 s`): `raw = 0.00596` | `old = 0.00325 (-5.26 dB)` | `stage1 = 0.00076 (-17.91 dB)` | **`stage2 = 0.00026 (-27.23 dB)`**.
    - Original-singer entry bleed (`22–25 s`): `raw = 0.00820` | `old = 0.00495 (-4.38 dB)` | `stage1 = 0.00086 (-19.60 dB)` | **`stage2 = 0.00027 (-29.65 dB)`**.
    - Singing section (`30–85 s`): `raw = 0.02503` | `old = 0.01994 (-1.98 dB)` | `stage1 = 0.01616 (-3.80 dB)` | `stage2 = 0.01612 (-3.82 dB)` (`0.02 dB` delta from Stage 2).
    - Raw hashes verified unchanged: `vocal_raw.wav` `db2f1d1993d51fe4f94a41615a7d335142eb4b81f45a9c897dfa436c58551c0a`, `bgm_raw.wav` `06e157ea6cc2a76c07be93295ba9c7f38735bdb0985804d0e71a8097ed68d6c5`.
  - `take-20261218-210702.singee` (`304.35 s`): `stage1_aec = 4.26 s` (`71.4×` real-time including WAV I/O + GCC-PHAT; down from `10.09 s` PBFDAF; `delayMs = +48.146`, `peakZ = 133.35`, `erleDb = 7.51 dB`), `stage2_ai = 10.38 s` (70 chunks), `total_vocal = 14.63 s`; `nonfinite = 0`, `peak = 0.29369`, `jumps > 0.15 = 0`.
    - Raw hashes verified unchanged: `vocal_raw.wav` `a9c01b7f227dadd854606335f67d5d6441e5374cc57b725f9e39ee098cb2139a`, `bgm_raw.wav` `6a4691d1c75bee06eaaec4664b2714a84375fa55246f6faad700ac539d425d3f`.
- `xcodebuild` `SingeeMac` (Release), `SingeeIOS` (Simulator), `SingeeIOS` (Device) -> **ALL `BUILD SUCCEEDED`, 0 warnings**; ad-hoc codesign `--verify --deep --strict` -> **PASS**.
- `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift ops/check-macos-ui.swift .runtime/DerivedData/Build/Products/Release/Singee.app` -> **19/19 passed, 0 failed** (after 1 rerun following a stale-process launch race on the first attempt).
