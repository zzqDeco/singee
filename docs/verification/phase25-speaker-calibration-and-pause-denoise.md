# Phase 2.5 Verification: Universal-Mac Speaker-to-Mic Calibration & Pause-Noise Suppression

Date: 2026-12-19

## Summary

Phase 2.5 addresses two root causes identified on real built-in-speaker recordings (`take-20261218-220716.singee` and `take-20261218-210702.singee`):

- **Pause noise amplified during mixing/polish**: Ambient built-in mic noise plus residual speaker bleed sat in the `-58` to `-51 dBFS` range during pauses, bypassing the legacy `p15 * 1.8` downward expander, then receiving high-shelf EQ, FDN reverb feed, and `+11.5` to `+14.5 dB` auto-balance makeup gain (reaching `-50.2 dBFS` overall on `take-220716` and `-38.5 dBFS` on `take-210702`).
- **Residual speaker & original-singer bleed**: Short `75 ms` linear-only echo cancellation could not capture longer room reflections, Mac Smart Amp nonlinearity, or original-singer leakage (which Stage 2 MDX-Net preserves as human vocal).

Implemented changes (portable across all macOS 27 Macs, including dual independent USB DAC + USB mic rigs):

1. **Phrase-Aware VAD Gate & Reverb-Send Gate (`crates/singee-mix`)**:
   - Added `Biquad::lpf` (`crates/singee-mix/src/infra/biquad/mod.rs`).
   - Added `compute_phrase_vad_envelope` (`crates/singee-mix/src/infra/vocal_chain/mod.rs`): `140 ms` pre-onset look-ahead guard + 5-frame ramp-in, `260 ms` post-phrase hold + `180 ms` ramp-down, `floor_db = 16 + 24 * denoise`. Dry signal is gated by `g`; FDN plate reverb send is gated by `g * g` so natural phrase tails ring out without feeding pause hiss into the reverb tank.
   - Added unit regression test `phrase_vad_gate_silences_pauses_preserves_onset_and_gates_reverb_send` (`crates/singee-mix/src/lib.rs`).
2. **Local Speaker-to-Mic Acoustic & Neural Profile (`native/apple/Sources/SingeeAppleML/SpeakerAcousticProfile.swift`)**:
   - `SpeakerCalibrationStimulus`: deterministic `18.0 s`, `48 kHz` stereo stimulus (`2.5 s` silence + 3 × `2.5 s` log-sine sweeps at `-24 / -12 / -3.5 dBFS` + `8.0 s` dynamic 64-tone Smart-Amp multitone), plus `writeStereo48kWav(to:)` for atomic IEEE-754 float32 WAV export.
   - 26-basis Hammerstein complex transfer weights (`14` Mid taps across `[-1..19]` covering `-10.7..+213 ms`, `8` Side, `2` `nlOdd`, `2` `nlComp`).
   - `TinyResidualMLP` (`8 -> 24 (ReLU) -> 1 (Sigmoid)`): trained locally via self-supervised synthetic harmonic vocal mixup (Adam + `vDSP`).
   - `SpeakerAcousticProfileStore`: persists profiles under `~/Library/Application Support/Singee/AcousticProfiles/<fp>.json`, keyed strictly by anonymous 16-hex SHA-256 device-pair fingerprint `SHA256("singee-acoustic-v1|<outUID>|<inUID>")` (no raw audio, paths, device names, or titles stored).
3. **Upgraded `OfflineEchoCanceller` (`native/apple/Sources/SingeeAppleML/OfflineEchoCanceller.swift`)**:
   - Sliding-window GCC-PHAT + Theil-Sen clock-drift estimation and 4-point Catmull-Rom cubic Hermite resampling (`±250 ppm`, zero-overhead bypass when `|ppm| <= 3.0`).
   - 26-basis column-equilibrated Hammerstein IRLS solver with optional profile MAP prior (phase-rotated by `theta = +2 * pi * f * deltaLag / stftN` to match `vDSP_fft_zrip` `e^{-j 2 pi k n / N}` convention).
   - Original-singer-aware echo prediction (`orig = bgm - bgm_inst` via optional `bgmInstrumentalURL`), stationary mic-noise spectral floor subtraction, per-take `TinyResidualMLP` fine-tuning, and dynamic floor (`0.025` active vocal -> `0.0025` non-singing).
4. **macOS Calibration Wizard & Pipeline Wiring (`apps/Singee/Sources/Shared/Mac/`)**:
   - Added `SpeakerCalibrationSheet.swift`; centralized `.sheet` presentation in `MacMainView.swift`.
   - Added calibration entry buttons in `RecordView.swift` (built-in speaker banner: `本机采样标定…` / `已标定本机模型`, identifier `btn-record-speaker-calibrate`) and `MixExportView.swift` (`本机采样训练…`).
   - Updated `SingeeSessionStore.swift` to sequence `bgm_inst.wav` separation before `OfflineEchoCanceller` in one-click processing when `bgm_inst.wav` is missing, and to auto-refresh `vocal_polished.wav` after echo re-extraction when `usePolishedVocal == true`.
   - Added `speaker-calibration-sheet-opens-and-closes` to `ops/check-macos-ui.swift` (22 checks total).

No external Rust crates were added; no UniFFI/C-ABI contract or `project.json` schema breaking changes were introduced. `vocal_raw.wav` and `bgm_raw.wav` remain strictly immutable.

## Integration Fixes Resolved

1. **Public calibration stimulus WAV helper**: Initial `SingeeMac` Release build failed with 1 compiler error (`SingeeSessionStore.swift:2660:25: cannot find 'WavFloat32Writer' in scope`) because `WavFloat32Writer` is `internal` to `SingeeAppleML`. Added `public static func writeStereo48kWav(to:)` on `SpeakerCalibrationStimulus` wrapping `WavFloat32Writer.writeStereo` and updated `SingeeSessionStore.swift` to call it, keeping `OfflineAudioIO.swift` internal and untouched.
2. **Residual original-singer bleed fixes (`OfflineEchoCanceller.swift` & `SpeakerAcousticProfile.swift`)**:
   - **48 kHz band-whitened GCC-PHAT sub-sample refinement & linear-consistency drift gate**: `refineLag48kSubsample` previously used unwhitened `vDSP_dotpr`, which wandered `+13..+48` samples on MacBook speaker bass roll-off and double-talk, falsely triggering `-3.1 ppm` drift on `take-220716` (`2296` vs true `2289` samples) and jumping `+38` samples (`2328` vs `2290`) on `take-210702`. Replaced it with `>= 80 Hz` phase-whitened 48 kHz GCC-PHAT (`4.0 s` windows on `>= 25 s` takes, `2.0 s` on shorter clips), direct-path cluster locking across asymmetric L/R speaker arrival times, and a linear-consistency drift gate (`|ppm| > 5.0`, `totalDriftSamples >= 2.5`, `madLinear <= 3.5`, `madLinear < 0.35 * madConst`).
   - **Block-stratified initialization, per-bin reference-normalized Cauchy IRLS, & 16 s overlapping local linear refinement**: `.doubleTalkCauchy` previously scaled by unnormalized per-bin `|E|^2` (`p25`), penalizing loud chorus echo-only frames relative to quiet intro and empty bins. Normalized by `binRefSq[t] + binRefFloor` (`p30` over bin-excited frames), added `1,000`-frame block-stratified `swInit` / `lowVocalIndices`, raised `alphaRaw` to `0.78` quantile (`[0.012, 0.95]`), and added `refineLocalLinearSegments` (`16 s` segments, `8 s` hop, raised-cosine blend, `22`-tap linear solve reading full-take shifted regressors with `0.22` MAP prior anchored to global Hammerstein weights) for takes `>= 24 s`.
   - **Short-gap original-singer suppression, asymmetric `xi` release, & balanced MLP `pOrig` sampling**: tightened `applyResidualPostFilter` vocal confidence smoothing from `±6` to `±2` frames (`~53 ms`), added per-bin `pOrig` late-reverb tracking (`poEff = po + 0.35 * poRev`, `0.88/0.12`), ramped `origWeight` from `2.4` (active singing) to `6.0` (inter-word pauses), switched decision-directed `xi` smoothing from symmetric `0.80` to asymmetric `0.65` (onset) / `0.22` (`pOrig`-active release) / `0.42` (general release), tightened peak-harmonic bypass guard from `po <= 0.5 * pe` to `po <= 0.12 * pe`, and matched the 20% synthetic `poVal` injection in `TinyResidualMLP.trainOnResiduals` positive mixup samples when `origArray == nil`.

## Verification Claims (Separated)

### 1. Architecture Gates & Contract Sync (`PASS`)
- Command: `CI=true bash ops/check-architecture.sh`
- Result: **7/7 PASS** (`failures=0 unverified=0`).
- Rust formatting & lint: `cargo fmt -p singee-mix && cargo clippy -p singee-mix --all-targets -- -D warnings` -> **PASS** (`0` warnings).

### 2. Offline Synthetic Acceptance & Unit Tests (`PASS`)
- `cargo test -p singee-mix` -> **PASS** (**9/9**; new `phrase_vad_gate_silences_pauses_preserves_onset_and_gates_reverb_send` verified `38.75 dB` pause drop vs `denoise = 0.0`, late wet pause `+0.28 dB` vs dry floor, pre-onset breath `0.978x` normalized).
- `CI=true bash ops/ci-acceptance.sh` -> **PASS** (**62/62** Rust unit & integration tests + schema validation + `manifest.py` smoke checks).
- `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test -c release --package-path native/apple --filter "SpeakerAcousticProfileTests|StemAndEchoTests"` -> **PASS** (**12/12** in `6.742 s`; `1.471 s` 18 s calibration + 90-epoch MLP + 6 s take, `0.897 s` 16 s `+40 ppm` drift & original-singer test, `1.832 s` new 28 s zero-drift stereo-panning & `0.30 s` inter-word gap test).
- `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test --package-path native/apple` -> **PASS** (**50/50**, `0` failures, `0` compiler warnings).

### 3. XCFramework & Xcode Multi-Target Builds (`PASS`)
- `bash ops/build-xcframework.sh` -> **PASS** (`aarch64-apple-darwin`, `aarch64-apple-ios`, `aarch64-apple-ios-sim`).
- `xcodegen generate --spec apps/Singee/project.yml` -> **PASS** (registers `SpeakerCalibrationSheet.swift` in gitignored `Singee.xcodeproj`).
- Commands (all with `CODE_SIGNING_ALLOWED=NO`, `-derivedDataPath .runtime/DerivedData`):
  - `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeMac -configuration Release -destination 'platform=macOS' build` -> **PASS** (`0` compiler warnings)
  - `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -destination 'generic/platform=iOS Simulator' build` -> **PASS** (`0` compiler warnings)
  - `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -destination 'generic/platform=iOS' build` -> **PASS** (`0` compiler warnings)
- Ad-hoc signing: `codesign --force --deep --sign - .runtime/DerivedData/Build/Products/Release/Singee.app && codesign --verify --deep --strict .runtime/DerivedData/Build/Products/Release/Singee.app` -> **PASS**.

### 4. Real-Take Re-Processing & Real-Apple-ML (`CoreAI` + `MusicUnderstanding`) (`PASS`)
Executed with a temporary Release Swift helper (removed via `trap`). An initial built-in Mac `SpeakerAcousticProfile` was seeded from the `0..26 s` pure-silence and pure-bleed intro of `take-20261218-220716.singee` and saved to `~/Library/Application Support/Singee/AcousticProfiles/cf05c43c8f40142e.json` (`288 KB`):

- Seeded profile: `fp = cf05c43c8f40142e`, `delay = 48.15 ms (2311)`, `drift = +0.000 ppm` (previously `48.02 ms / +3.2 ppm`), `noise = -59.9 dBFS`, `erleLN = 15.54 dB` (previously `15.30 dB`), `erleTotal = 23.18 dB` (previously `22.06 dB`).

Both local bundles were then re-processed through upgraded Stage 1 `OfflineEchoCanceller` (with `bgm_inst.wav` + seeded profile) -> Stage 2 FP16 ANE `CoreAIStemSeparator` -> `renderProjectVocalPolish` (`PopKtv`, `0.65 / 0.45`):

| Take (`dur`) | Stage 1 / Stage 2 / Polish | AEC (`ERLE / delay / drift / prof`) | Settled Pitch (`PopKtv`) | Saved Gains (`v / b`) | Active Singing (`raw / cln / pol+f`) | Broad `50 ms` Unvoiced (`raw / cln / pol+f`) | Strict Pause `>0.8 s` (`cln / pol+f`) | Double-Talk Coherent Orig Drop (`raw -> cln`, `med_cos`) | Short Gap `<0.48 s` (`med_cos raw -> cln`) | WAV Health (`nan / max\|L-R\| / peak`) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `take-20261218-220716` (`93.2 s`) | `3.66 s / 3.61 s / 1782 ms` | `8.94 dB / +47.69 ms (2289) / +0.000 ppm / true` | `31.73¢ -> 12.28¢` | `+12.0 / +15.0 dB` | `-31.5 / -35.7 / -22.6 dBFS` | `-41.0 / -69.2 / -51.0 dBFS` (was `-63.3 / -43.5`) | `-72.7 / -84.9 dBFS` (`31.4 s`) | `23.7 dB` (`-8.9 -> -32.6 dB`, was `17.7 dB`; `cos=0.633`) | `0.874 -> 0.389` (was `0.429`; `n=258`) | `0 / 0.00709 / 0.11582` |
| `take-20261218-210702` (`304.4 s`) | `13.47 s / 10.52 s / 6956 ms` | `7.83 dB / +47.71 ms (2290) / +0.000 ppm / true` | `36.77¢ -> 13.80¢` | `+14.5 / +14.5 dB` | `-29.8 / -34.2 / -18.6 dBFS` | `-38.4 / -60.5 / -39.5 dBFS` (was `-62.3 / -40.1`) | `-71.6 / -81.5 dBFS` (`48.7 s`) | `28.3 dB` (`-8.5 -> -36.9 dB`; `cos=0.674`, was `0.768`) | `0.843 -> 0.384` (was `0.444`; `cln -14.3 -> -16.4 dB`, `n=862`) | `0 / 0.01142 / 0.27522` |

Targeted window breakdown on `take-20261218-220716` (`fader = +12.0 dB`):

| Window | `vocal_raw` | `vocal_clean` (before -> after) | `vocal_polished + fader` (before -> after) | Notes |
| --- | --- | --- | --- | --- |
| `0.0–2.5 s` silence | `-55.2 dBFS` | `-70.8 -> -71.0 dBFS` | `-82.6 -> -82.8 dBFS` | Ambient mic noise floor |
| `4.0–26.0 s` intro bleed | `-44.1 dBFS` | `-70.6 -> -72.7 dBFS` | `-82.3 -> -84.9 dBFS` | Pure accompaniment bleed (`40.8 dB` post-fader reduction) |
| `53.0–55.3 s` chorus pause | `-35.2 dBFS` | `-63.1 -> -72.5 dBFS` | `-73.5 -> -84.4 dBFS` | Loud chorus bleed gap (`-10.9 dB` additional reduction) |
| `54.0–55.3 s` chorus pause interior | `-34.6 dBFS` | `-64.2 -> -72.4 dBFS` | `-75.1 -> -84.2 dBFS` | Peak chorus bleed (`-9.1 dB` additional reduction) |
| `90.2–93.0 s` tail | `-56.6 dBFS` | `-71.5 -> -72.2 dBFS` | `-83.2 -> -82.9 dBFS` | Post-song silence |

Note on `take-220716` short-gap subset & broad `50 ms` metric: because `pitch_f0_cache.json` is re-extracted from the cleaner `vocal_clean.wav`, strict pause duration expanded from `26.8 s` to `31.4 s` (fewer spurious voiced detections on residual original-singer bleed) and the `< 0.48 s` short-gap mask shrank from `n = 382` (`raw = -8.8`, `cln = -21.7 dB`) to a tighter `n = 258` (`raw = -7.3`, `cln = -20.1 dB`, `pol = -15.1 dB`) closer to actual onset breaths, while median spectral cosine similarity against `orig` improved from `0.429` to `0.389` and broad `50 ms`-margin unvoiced RMS dropped by `7.5 dB` (`-43.5 -> -51.0 dBFS`). Active singing RMS remained intact (`-22.2 -> -22.6 dBFS` on `take-220716`, `-18.4 -> -18.6 dBFS` on `take-210702`).

**Raw WAV Immutability (SHA-256 identical before and after):**
- `take-20261218-220716.singee/vocal_raw.wav`: `db2f1d1993d51fe4f94a41615a7d335142eb4b81f45a9c897dfa436c58551c0a`
- `take-20261218-220716.singee/bgm_raw.wav`: `06e157ea6cc2a76c07be93295ba9c7f38735bdb0985804d0e71a8097ed68d6c5`
- `take-20261218-210702.singee/vocal_raw.wav`: `a9c01b7f227dadd854606335f67d5d6441e5374cc57b725f9e39ee098cb2139a`
- `take-20261218-210702.singee/bgm_raw.wav`: `6a4691d1c75bee06eaaec4664b2714a84375fa55246f6faad700ac539d425d3f`

### 5. macOS Accessibility UI Regression (`PASS`)
- Command: `pkill -9 -x Singee 2>/dev/null || true; sleep 1.5; SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift ops/check-macos-ui.swift .runtime/DerivedData/Build/Products/Release/Singee.app`
- Result: **22/22 passed, 0 failed**, including `[PASS] speaker-calibration-sheet-opens-and-closes opened=true hasStart=true hasClose=true closed=true` and all 21 prior checks.

### 6. Explicitly `unverified`
- `SINGEE_HARDWARE_ACCEPTANCE=1` live microphone / audio-interface end-to-end recording loop with Phase 2.5 changes: **unverified**.
- Live `18.0 s` acoustic calibration stimulus playback & capture through physical speakers in `SpeakerCalibrationSheet` (the saved profile `cf05c43c8f40142e.json` was seeded offline from `take-20261218-220716.singee`'s `0..26 s` silence/bleed intro, while the full `18.0 s` stimulus + training path was verified via synthetic unit tests and UI sheet open/close checks): **unverified**.
- Physical iOS 27 device execution: **unverified** (only `generic/platform=iOS` and `generic/platform=iOS Simulator` compilation verified).
- Dual independent USB DAC + USB mic hardware clock-drift session: **unverified** (verified via synthetic `±250 ppm` drift unit test in `SpeakerAcousticProfileTests`).
- Subjective listening evaluation of the re-processed `vocal_polished.wav` files: **unverified** (awaiting user playback in `Singee.app`).
