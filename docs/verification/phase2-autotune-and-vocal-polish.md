# Phase 2 Verification: Improvisation-Safe Auto-Tune, 6-Stage Studio Vocal Polish & Note Capsule Editor

Date: 2026-12-18

## Summary

Phase 2 adds strictly non-destructive automatic pitch correction, a 6-stage stereo studio vocal polish chain, automatic vocal/accompaniment loudness balancing, native Apple 27 `MusicUnderstanding` key/LUFS analysis, and a macOS visual note-capsule editor (`NoteTuningSheet.swift`) with three **improvisation-safe** protections:

1. **Intentional Chromatic / Blue-Note Guard** (`crates/singee-pitch/src/domain/notes.rs`): enabled whenever `pitch_speed < 0.85`; notes lasting `>= 140 ms` whose trimmed interior pitch stability (`1.4826 * MAD`) is `< 18 cents` and whose median lies within `<= 22 cents` of an out-of-scale semitone snap to that chromatic semitone instead of being pulled `100 cents` to a diatonic scale degree.
2. **Pitch-Bend / Scoop / Melisma Dynamic Slope Bypass** (`crates/singee-pitch/src/domain/curve.rs`): precomputes macro pitch slope over continuous voiced runs (bridging `< 30 ms` micro-gaps) using a point-reflected 9-frame (`±4`, `90 ms`) moving average and `±3`-frame (`60 ms`) central difference (`5.0..11.0 st/s` ramp). Point reflection preserves exact linear slope (`12.0 st/s`) up to run endpoints while rejecting `5–7 Hz` vibrato and frame-to-frame YIN micro-jitter on sustained notes. Natural vibrato is preserved at `90%–100%` for `pitch_speed < 0.50` (`0%` in `Flatten`).
3. **Calibrated Presets + Phrase Bypass (`保留原音`)**:
   - `原声` (`enabled = false`)
   - `自然微修` (`Natural`): `amount = 0.45`, `speed = 0.30`, `clarity = 0.50`, `reverb = 0.30`
   - `流行 KTV` (`PopKtv`, default): `amount = 0.65`, `speed = 0.45`, `clarity = 0.60`, `reverb = 0.36`
   - `录音棚` (`Studio`): `amount = 0.75`, `speed = 0.58`, `clarity = 0.70`, `reverb = 0.24`
   - `温暖民谣` (`WarmFolk`): `amount = 0.50`, `speed = 0.35`, `clarity = 0.42`, `reverb = 0.32`
   - `轻电音` (`LightElectro`): `amount = 0.92`, `speed = 0.90`, `clarity = 0.80`, `reverb = 0.44`
   - Multi-note horizontal marquee selection in `NoteTuningSheet` allows marking an entire phrase as `Bypass` (`ratio = 1.0`, untouched pitch) in one undoable action while still routing it through the stereo EQ/compression/reverb polish chain.

No external crates were added to `Cargo.toml` / `Cargo.lock`. `vocal_raw.wav` and `bgm_raw.wav` remain strictly immutable; outputs are written atomically to disposable caches (`render_cache/vocal_polished.wav`, `render_cache/pitch_f0_cache.json`).

## Curve Calibration Regression Caught & Resolved

During the initial real-take check on `take-20261218-220716.singee`, computing `slope_st_per_sec` from raw unsmoothed `±2`-frame (`40 ms`) MIDI differences produced a median slope of `5.52 st/s` (`p75 = 11.31 st/s`) on sustained human singing due to vibrato and YIN micro-jitter, causing the slope bypass to throttle `PopKtv` (`0.65 / 0.45`) down to `40.41¢ -> 25.64¢`. Replacing the raw `40 ms` difference with a point-reflected `90 ms` continuous-run smoothed slope (`5.0..11.0 st/s`), calibrating `attack_tau_ms = 65.0 * (1.0 - speed)^1.15`, and reporting settled pitch-center error (`attack_env * slope_gain >= 0.5`) brought `PopKtv` on `take-20261218-220716` to `33.25¢ -> 12.54¢` while keeping linear `12 st/s` glides completely bypassed (`|ratio - 1.0| < 0.005`). A dedicated `6 Hz`, `±18¢` vibrato regression assertion was added to `crates/singee-pitch/src/lib.rs` (`test_6_pitch_bend_slope_bypass`).

## Verification Claims (Separated)

### 1. Architecture Gates & Contract Sync (`PASS`)
- Command: `CI=true bash ops/check-architecture.sh`
- Result: **7/7 PASS** (`failures=0 unverified=0`):
  1. Contract sync: PASS (`3` schemas valid, `contracts/gen` in sync)
  2. Generated code purity: PASS (`4` generated files verified)
  3. Recording independence: PASS (`Cargo.toml` and `cargo tree` clean)
  4. Clean DDD & structure: PASS (`5` business crates and shared whitelist clean)
  5. Real-time audio safety: PASS (`7` files scanned across `2` RT directories)
  6. License & asset purity: PASS (weights/audio clean, `cargo-deny` passed)
  7. Shell & workflow syntax: PASS (`bash -n`, `shellcheck`, `actionlint` passed)
- Codegen & lint commands:
  - `bash ops/codegen.sh` -> `codegen: OK (3 schema file(s) valid; contracts/gen updated).`
  - `cargo clippy --workspace --all-targets -- -D warnings` -> `PASS` (0 warnings)

### 2. Offline Synthetic Acceptance & Unit Tests (`PASS`)
- Command: `CI=true bash ops/ci-acceptance.sh`
- Result: **PASS** (**61/61** Rust unit & integration tests + schema validation + `manifest.py` smoke tests + emitted `project.json` schema validation):
  - `singee-audio`: 10 unit + 1 `rt_no_alloc`
  - `singee-bridge`: 6 unit (including polish render, F0 cache hit, toggle, stereo export, and raw WAV immutability)
  - `singee-core-shared`: 5 unit
  - `singee-mix`: 8 unit (length/finiteness, stereo reverb decorrelation, quiet `-36 dBFS` active-RMS preservation, `7.0 kHz` de-essing, `-1.0 dBTP` ceiling, auto-balance pocket preservation, downward expander, presets)
  - `singee-pitch`: 10 unit (FFT YIN vs naive, pitch + sibilance rejection, chroma/F0 key detection, chromatic blue-note guard, pitch-bend slope bypass + `6 Hz` vibrato sustained note, unity STFT reconstruction, end-to-end `+45¢` vocal `< 6¢` hard & `12–20¢` `PopKtv`, empty/NaN safety, segmentation & 44.1 kHz)
  - `singee-project`: 20 unit + 1 `schema_contract`
- Command: `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test --package-path native/apple`
- Result: **PASS** (**47/47** tests, 0 warnings; includes 6 new `MusicUnderstandingAnalyzerTests` covering all 17 `KeyResult.Tonic` cases, `KeyResult.Mode`, `CMTimeRange`/loudness sanitization, missing file, and live `MusicUnderstandingSession` analysis on a synthesized 4-second C-Major progression WAV).

### 3. XCFramework & Xcode Multi-Target Builds (`PASS`)
- Command: `bash ops/build-xcframework.sh` -> **PASS** (`aarch64-apple-darwin`, `aarch64-apple-ios`, `aarch64-apple-ios-sim`).
- Command: `xcodegen generate --spec apps/Singee/project.yml` -> **PASS** (registers `NoteTuningSheet.swift` in gitignored `Singee.xcodeproj`).
- Commands (all with `CODE_SIGNING_ALLOWED=NO`, `-derivedDataPath .runtime/DerivedData`):
  - `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeMac -configuration Release -destination 'platform=macOS' build` -> **PASS** (`0` compiler warnings)
  - `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -destination 'generic/platform=iOS Simulator' build` -> **PASS** (`0` compiler warnings)
  - `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -destination 'generic/platform=iOS' build` -> **PASS** (`0` compiler warnings)
- Ad-hoc signing: `codesign --force --deep --sign - .runtime/DerivedData/Build/Products/Release/Singee.app && codesign --verify --deep --strict .runtime/DerivedData/Build/Products/Release/Singee.app` -> **PASS**.

### 4. Real-Apple-ML (`MusicUnderstanding`) & Real-Take Pre-Render Benchmarks (`PASS`)
Executed with a temporary Release Swift helper (removed via `trap`) linking `contracts/gen/swift/singee_bridge.swift`, `native/apple/Sources/SingeeAppleML/MusicUnderstandingAnalyzer.swift`, and `.runtime/build/SingeeCoreFFI.xcframework/macos-arm64/libsingee_bridge.a` against local `.singee` bundles:

| Bundle / Run | Preset (`amount / speed`) | Detected Key | BGM LUFS | Settled Pitch Center (`before -> after`) | Notes (`chromaticGuard`) | Source | F0 Cache | Render Time | Saved Gains (`vocal / bgm`) | Output WAV (`ch`, `rate`, `frames`, `nan`, `max\|L-R\|`, `peak`) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `take-20261218-220716` (temp copy) | `PopKtv` (`0.65 / 0.45`) | `G Major` | `-39.47` | `33.25¢ -> 12.54¢` | `152` (`3`) | `clean` | miss | `1708 ms` | unchanged | `2ch`, `48000 Hz`, `4,474,496`, `0`, `0.00735`, `0.12318` |
| `take-20261218-220716` (temp copy) | `Natural` (`0.45 / 0.30`) | `G Major` | `-39.47` | `33.03¢ -> 18.90¢` | `152` (`3`) | `clean` | hit | `1029 ms` | unchanged | `2ch`, `48000 Hz`, `4,474,496`, `0`, `0.00655`, `0.12464` |
| `take-20261218-220716` (temp copy) | `Studio` (`0.75 / 0.58`) | `G Major` | `-39.47` | `33.30¢ -> 9.18¢` | `152` (`3`) | `clean` | hit | `1058 ms` | unchanged | `2ch`, `48000 Hz`, `4,474,496`, `0`, `0.00519`, `0.12222` |
| `take-20261218-220716` (temp copy) | `LightElectro` (`0.92 / 0.90`) | `G Major` | `-39.47` | `38.19¢ -> 3.12¢` | `152` (`0`) | `clean` | hit | `1236 ms` | unchanged | `2ch`, `48000 Hz`, `4,474,496`, `0`, `0.00848`, `0.11478` |
| `take-20261218-220716` (saved) | `PopKtv` (`0.65 / 0.45`) | `G Major` | `-39.47` | `33.25¢ -> 12.54¢` | `152` (`3`) | `clean` | hit | `1043 ms` | `+11.5 / +15.0 dB` | `2ch`, `48000 Hz`, `4,474,496`, `0`, `0.00735`, `0.12318` |
| `take-20261218-210702` (saved) | `PopKtv` (`0.65 / 0.45`) | `Bb Major` | `-35.19` | `36.31¢ -> 13.73¢` | `663` (`24`) | `clean` | hit | `4399 ms` | `+14.5 / +14.5 dB` | `2ch`, `48000 Hz`, `14,609,024`, `0`, `0.01156`, `0.27430` |

Notes on latency: single-threaded warm re-render on the `93.22 s` take took `1.03–1.24 s` (F0 cache avoided `~0.66 s` of YIN extraction; remaining time is STFT phase-locked resynthesis + 6-stage stereo vocal chain over `4.47M` samples).

**Raw WAV Immutability (SHA-256 identical before and after):**
- `take-20261218-220716.singee/vocal_raw.wav`: `db2f1d1993d51fe4f94a41615a7d335142eb4b81f45a9c897dfa436c58551c0a`
- `take-20261218-220716.singee/bgm_raw.wav`: `06e157ea6cc2a76c07be93295ba9c7f38735bdb0985804d0e71a8097ed68d6c5`
- `take-20261218-210702.singee/vocal_raw.wav`: `a9c01b7f227dadd854606335f67d5d6441e5374cc57b725f9e39ee098cb2139a`
- `take-20261218-210702.singee/bgm_raw.wav`: `6a4691d1c75bee06eaaec4664b2714a84375fa55246f6faad700ac539d425d3f`

### 5. macOS Accessibility UI Regression (`PASS`)
- Command: `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift ops/check-macos-ui.swift .runtime/DerivedData/Build/Products/Release/Singee.app`
- Result: **21/21 passed, 0 failed** (after one initial launch retry following ad-hoc re-sign of the overwritten app bundle). Includes:
  - `polish-presets-present-and-interactive`: all 6 preset pills, `menu-polish-key`, `btn-ab-dry-compare` toggle, `btn-auto-balance`, and `btn-expand-polish` verified.
  - `note-tuning-sheet-opens-and-closes`: drawer expansion, `NoteTuningSheet` launch, and `btn-close-note-sheet` dismissal verified.
  - All 19 existing checks (including scrubber seek/stay, solo/mute, rename/delete alerts, model pack sheet, and `960x720` waveform fit) remain passing.

### 6. Explicitly `unverified`
- `SINGEE_HARDWARE_ACCEPTANCE=1` live microphone / audio-interface end-to-end recording loop with new Phase 2 UI: **unverified**.
- Physical iOS 27 device execution and runtime `MusicUnderstanding` verification on iOS hardware: **unverified** (only `generic/platform=iOS` and `generic/platform=iOS Simulator` compilation verified).
- Subjective listening evaluation of the rendered `vocal_polished.wav` files and `NoteTuningSheet` modal screenshot capture (`screencapture` returned `could not create image from window` on non-frontmost modal sheets during automated run): **unverified** (awaiting user playback check in `Singee.app`).
