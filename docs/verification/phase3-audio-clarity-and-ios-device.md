# Phase 3 Verification Report: Audio Clarity, Instrumental Noise-Floor Elimination, and Native iOS 27 App

## Scope

1. **Pure accompaniment (`bgm_inst.wav`) hiss elimination** (`native/apple/Sources/SingeeAppleML/CoreAIStemSeparator.swift`):
   - Added unity-restored operating-level normalization (`preGain = min(32.0, 0.707 / peak)` for quiet inputs `1e-4 <= peak < 0.707`, restored by `invPreGain` immediately prior to stem selection) so quiet captures run inside `UVR-MDX-NET-Inst_HQ_3`'s `-3 dBFS` FP16 Neural Engine operating envelope.
   - Added zero-allocation per-bin STFT magnitude envelope clamping (`clampPredictedInstrumentalSpectrum`) against a 3-frame input envelope (`ceilingScale = 1.03 / max(compensate, 1.0)`, `silenceFloor = 1e-5`), preserving predicted phase while eliminating non-zero Conv/BN bias hiss on silence and ultrasonic bands.
2. **Vocal clarity & un-muffling** (`crates/singee-mix/src/infra/vocal_chain/mod.rs`, `native/apple/Sources/SingeeAppleML/OfflineEchoCanceller.swift`):
   - Added cascaded-bandpass active spectral-tilt deficit measurement (`measure_active_tilt_deficit_db`, guarded against narrowband pure tones) and baseline-preserving adaptive 6-band studio vocal EQ in `StudioVocalChainProcessor` (`hpf -> mud -> body -> focus -> presence -> optional air`) to compensate off-axis built-in microphone `-38..-44 dB` high-frequency rolloff without raising inter-phrase pause noise.
   - Added `2.5–10 kHz` high-frequency consonant/sibilant scoring (`hfVocalScore`) linked within `±6` frames of voiced syllables, widened `±3`-frame hold, and a `0.35` `>= 2 kHz` harmonic transition floor in `OfflineEchoCanceller.applyNeuralStageFriendlyPostFilter`.
   - Re-processed existing local takes non-destructively with `usePolishedVocal = true` persisted in `project.json`.
3. **Native iOS 27 Audio Engine & SwiftUI Studio App** (`native/apple/Sources/SingeeRT/`, `native/apple/Sources/SingeeAudioIOS/`, `apps/Singee/Sources/Shared/iOS/`):
   - Pure C11 wait-free, zero-allocation RemoteIO callbacks (`singee_rt_ios_io.h`, `singee_rt_ios_io.c`) feeding `SingeeRTContext` (`singee_rt_process_input_block`, `singee_rt_process_output_block_with_host_time`).
   - Independent ML-free `SingeeAudioIOS` (`IOSAudioEngine`, `IOSMixPlayer`, `IOSAudioExporter`) with `AVAudioSession` 48 kHz / 4 ms `.playAndRecord`, route/Bluetooth/speaker feedback safety, security-scoped audio/video accompaniment decoding, split-track capture drain, `-1 dBFS` peak-limited playback, and atomic `.m4a` export.
   - Touch-first iOS 27 SwiftUI app (`IOSSessionStore`, `IOSMainView`, `IOSRecordView`, `IOSProjectsView`) strictly governed by `PlatformCapabilities(platform: .ios)` (`file_playback` and `external_mix_vocal_only` only — zero macOS system-tap placeholders), with CoreAI 3-stage clean-vocal / stem-removal / Rust auto-tune polish / touch note editor / explicit model-pack license acceptance / native `ShareLink` export.

---

## Verification Matrix

| Claim | Command | Result |
| --- | --- | --- |
| Rust FFI XCFramework build (macOS arm64, iOS arm64, iOS Simulator arm64) | `bash ops/build-xcframework.sh` | **PASS** |
| Architecture gates (7/7 incl. Gate 3 ML independence & Gate 5 RT safety on 9 RT files) | `CI=true bash ops/check-architecture.sh` | **7/7 PASS** (`failures=0 unverified=0`) |
| Rust workspace & offline synthetic acceptance | `CI=true bash ops/ci-acceptance.sh` | **PASS** (`63/63` Rust tests, `singee-mix` `10/10`, schema + manifest OK) |
| Rust clippy & formatting (`singee-mix`) | `cargo fmt --check -p singee-mix && cargo clippy -p singee-mix --all-targets -- -D warnings` | **PASS** (`0` warnings) |
| Apple SwiftPM unit, RT, ML, and real CoreAI DFNet3 tests | `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test --package-path native/apple` | **56/56 PASS** (`0` warnings) |
| Xcode project generation | `xcodegen generate --spec apps/Singee/project.yml` | **PASS** |
| macOS 27 Release build + strict ad-hoc codesign | `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeMac -configuration Release -destination "platform=macOS,arch=arm64" -derivedDataPath .runtime/DerivedData build CODE_SIGNING_ALLOWED=NO` | **PASS** |
| macOS UI automated regression | `swift ops/check-macos-ui.swift .runtime/DerivedData/Build/Products/Release/Singee.app` | **22/22 PASS** |
| iOS 27 Simulator Debug build | `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -configuration Debug -destination "generic/platform=iOS Simulator" -derivedDataPath .runtime/DerivedDataIOSSim build CODE_SIGNING_ALLOWED=NO` | **PASS** (`0` Swift warnings) |
| iOS 27 Physical Device Release build (signed via Keychain automatic team) | `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -configuration Release -destination "platform=iOS,id=<device>" -derivedDataPath .runtime/DerivedDataIOSDevice -allowProvisioningUpdates DEVELOPMENT_TEAM="<redacted>" CODE_SIGN_STYLE=Automatic PRODUCT_BUNDLE_IDENTIFIER="dev.singee.ios" build` | **PASS** (`0` Swift warnings) |
| Physical iPhone installation, model-pack staging, live launch & startup auto-import | `xcrun devicectl device install app` + `devicectl device copy to` (`Documents/Models/`) + `devicectl device process launch` + `devicectl device info processes` / `files` | **PASS** (`dev.singee.ios` installed, running live, both `stem-mdx-inst-hq-3` `31.9 MB` and `denoise-dfnet3` `9.4 MB` imported into `Library/Application Support/Singee/Models/` awaiting explicit user license acceptance) |
| Live interactive human singing & ear-return acoustic capture on physical iPhone (`SINGEE_HARDWARE_ACCEPTANCE=1` iOS interactive) | Physical mic/headphone singing session on iPhone | **UNVERIFIED** (requires live interactive singing & audio routing by user on device) |

---

## Quantitative Audio Measurements

### 1. Synthetic Unit Verification (`crates/singee-mix`)
- Test `adaptive_tilt_eq_unmuffles_dark_laptop_mic_vocal_without_raising_pause_floor` (`.pop_ktv`: `clarity=0.60, preset_warmth=0.25, denoise=0.45, reverb=0.28`):
  - Input `2–6 kHz / 160–480 Hz` energy ratio (`1.1–2.3 s`): `-35.10 dB`
  - Output mid-channel ratio (`1.1–2.3 s`): `-24.35 dB` (**`+10.75 dB`** improvement)
  - Inter-phrase pause RMS (`0.1–0.8 s`): **`3.006e-6`** (`-110.4 dBFS`)

### 2. Real-Take Non-Destructive Re-Processing (`take-20261219-194806.singee`)
- **Non-destructive immutability across all 3 re-processed takes**: all 6 raw WAV files (`vocal_raw.wav` & `bgm_raw.wav` on `take-20261219-194806`, `take-20261218-220716`, `take-20261218-210702`) verified **6/6 exact SHA-256 match**.
- **Pure Accompaniment (`bgm_inst.wav`) Noise Floor**:
  - Digital silence (`0.0–0.8 s`) RMS: `-71.53 dBFS` -> **`-240.00 dBFS`** (`-168.5 dB` floor drop; exact digital zero).
  - Pure-instrumental intro (`1–14 s`) band excess (`bgm_inst - bgm_raw`):
    - `80–500 Hz`: `-0.20 dB` (bass preserved)
    - `500–2,000 Hz`: `-0.28 dB` (midrange instruments preserved)
    - `6–10 kHz`: `+4.49 dB` -> **`-5.41 dB`** (zero added hiss)
    - `10–16 kHz`: `+12.84 dB` -> **`-6.83 dB`** (zero added hiss)
    - `16–22 kHz`: `+36.87 dB` -> **`-24.42 dB`** (`> 61 dB` ultrasonic hiss elimination)
- **Vocal Clarity & Pause Silence (`vocal_polished.wav`, `.popKtv`, `usePolishedVocal = true`)**:
  - Intro pause (`1–14 s`) RMS: `raw = -54.64 dBFS` -> `clean = -160.36 dBFS` -> **`polished = -183.72 dBFS`**.
  - Chorus (`60–80 s`) octave-band balance relative to `80–250 Hz`:
    - `1–2 kHz`: `clean -17.2 dB` -> **`polished -13.1 dB`** (`+4.1 dB`)
    - `2–4 kHz`: `clean -24.8 dB` -> **`polished -13.7 dB`** (`+11.1 dB`)
    - `4–8 kHz`: `clean -23.7 dB` -> **`polished -13.9 dB`** (`+9.8 dB`)
    - `8–14 kHz`: `clean -26.2 dB` -> **`polished -14.6 dB`** (`+11.6 dB`)
  - Pitch correction summary across 3 real takes:
    - `take-20261219-194806`: median `|cents|` `32.5 -> 13.3` (`renderMs=1625`)
    - `take-20261218-220716`: median `|cents|` `31.1 -> 11.8` (`renderMs=1680`)
    - `take-20261218-210702`: median `|cents|` `35.3 -> 13.4` (`renderMs=6524`)
