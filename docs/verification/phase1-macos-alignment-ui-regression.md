# Phase 1 macOS Alignment & UI Regression Report

- **Date**: 2026-12-18
- **Environment**: Apple Silicon MacBook Pro, macOS 27.2, Xcode 27.0 (`MacOSX27.0.sdk`, `iPhoneOS27.0.sdk`, `iPhoneSimulator27.0.sdk`), Swift 6.4, Rust 1.100.1, `xcodegen 2.45.3`, `but 0.23.0`
- **Scope**: Fix vocal/accompaniment alignment drift/truncation and macOS 27 SwiftUI usability regressions observed during initial real-device testing. Original user recordings (`vocal_raw.wav`, `bgm_raw.wav`) were not modified or overwritten.

## 1. Root Causes Identified

### Alignment & Audio Playback
1. **Unanchored Core Audio Process Tap capture (up to multi-second offset)**: In `take-20261218-194307` (`system_passthrough`), `vocal_raw.wav` was 228.02 s (10,944,768 frames) while `bgm_raw.wav` was 223.45 s (10,725,376 frames) — a 4.57 s (219,392-frame) deficit with zero exact-zero 1 s buckets. Core Audio Process Tap only invokes callbacks while system audio is actively playing, and the previous recorder appended raw PCM contiguously without inserting host-time-anchored leading/gap silence.
2. **`±1000 ms` alignment clamp**: `alignmentOffsetMs` for `take-20261218-194307` (approximately `-4750 ms` including Bluetooth round-trip latency) was clamped to `-1000.0 ms`, discarding ~3.57 s of sync compensation.
3. **Missing stream latency query**: `MacAudioHardware` summed device latency, safety offset, and buffer frame size without querying `kAudioStreamPropertyLatency`.
4. **Bluetooth round-trip latency**: In `take-20261218-194022` (`system_managed_mix`, duration delta 2.7 ms), live AirPods Pro latency measured ~170.7 ms output and ~30.0 ms input, yielding an expected ~`-180.7 ms` initial offset.
5. **Dual independent `AVAudioPlayer` preview**: `MacMixPlayer` previously started two separate `AVAudioPlayer` instances without a shared `hostTime` clock, lacked `seek(to:)`, and capped preview gain normalization.
6. **Stale monitoring after capture / tab switch**: `MacAudioEngine` monitoring could remain active after `stopRecording()` or when entering `作品与导出` / preview playback.

### macOS 27 SwiftUI Usability
1. **Broken sidebar navigation**: `List(selection:)` paired with `ForEach(..., id: \.rawValue)` and `.tag(tab)` failed to register selection changes on macOS 27 (`AXOutline` `selectedRows: 0`, pressing row 1 left selection unchanged).
2. **Same risk in project list & pickers**: `MixExportView` used `List(selection:)` and several `Picker`s used `id: \.rawValue`.
3. **Clipped waveform**: At `980×700`, `DualWaveformView` was cut off beneath the transport bar.
4. **Duplicate raw English warnings & misleading monitor default**: Raw English `health.warnings` rendered alongside the Chinese banner and claimed monitoring was disabled while the toggle remained ON on Bluetooth output.
5. **Noisy macOS 27 slider ticks & unstable controls**: `Slider(..., step:)` rendered dense tick dots; `reverbWet` slider range (`0...1`) mismatched the engine (`0...0.6`); `MixExportView` mutated the alignment slider's bounds mid-drag and used a non-interactive `ProgressView` instead of a seek slider.
6. **Window reopening & legacy recovery**: Closing the main window could leave `Singee` without a visible reopened window; segmented mode picker had uneven layout; legacy takes with large duration gaps had no one-click estimate; projects could not be deleted from the UI.

## 2. Changes Summary

- **Contracts & Rust core** (`contracts/schema/project.schema.json`, `docs/contracts/bridge-v1.md`, `crates/singee-core-shared`, `crates/singee-audio`, `crates/singee-project`):
  - Widened `alignmentOffsetMs` bounds to `[-10000, 10000]` ms and added unit/integration coverage for `-4750.0` ms and `±10000.1` ms rejection.
- **Native Apple RT & audio engine** (`native/apple/`):
  - Added lock-free C11 `SingeeRTChunkMetaRing` (`{host_time, frames}`) paired atomically with `vocal_capture` and `bgm_capture` (even stereo frame boundary preservation, peek-before-pop, overflow rejection without PCM/meta desync).
  - Checked `AudioUnitRender` returned `mDataByteSize` (`actual_frames`) and fell back to `mach_absolute_time()` when `kAudioTimeStampHostTimeValid` is unset or zero.
  - Added `HostTimeTimelineAligner` in `MacAudioEngine` (25 ms / 1,200-frame jitter tolerance, leading silence and mid-stream gap padding up to 10 min, residual `streamStartDeltaMs` without double-counting).
  - Queried `kAudioStreamPropertyLatency` in `MacAudioHardware`, added localized `"耳机"` built-in-speaker fallback exclusion, and localized Bluetooth health warnings.
  - Rewrote `MacMixPlayer` onto a single `AVAudioEngine` + two `AVAudioPlayerNode`s sharing `AVAudioTime(hostTime:)` with 35 ms lead-in, `kAudioUnitSubType_PeakLimiter` (`-1.0 dBFS` ceiling), `seek(to:)`, and `0.0...16.0` linear gain (`+24 dB`).
  - Added 4 regression test suites in `SingeeAudioEngineTests.swift` covering meta-ring wrap/overflow, stereo odd-capacity guard, `HostTimeTimelineAligner` (reproducing 4.57 s late start + 2.0 s pause + jitter + pre-anchor), and `MacMixPlayer` seek/offset/boost.
- **SwiftUI macOS app** (`apps/Singee/`):
  - Switched macOS scene to single-instance `Window("Singee", id: "main")` (`1080×780` default, `960×720` min content size) with `SingeeMacAppDelegate.applicationShouldHandleReopen` delegating to `openWindow(id: "main")`.
  - Replaced sidebar and project-list `List(selection:)` with full-width native `Button` controls (`Cmd+1`/`Cmd+2`, `.isSelected` trait) and removed `id: \.rawValue` from `Picker`s.
  - Tightened `RecordView` and `DualWaveformView` spacing so both waveform lanes remain visible above the transport bar; added `.accessibilityElement(children: .contain)` on `DualWaveformView`; left-aligned the segmented mode picker.
  - Removed duplicate raw English warnings; added single-language Chinese alerts with one-click `改用内置/有线麦克风`; auto-disabled `monitorEnabled` on Bluetooth output at startup and on transition without overriding subsequent manual toggles.
  - Stopped background monitoring after `stopRecording()`, when switching to `作品与导出`, and before `togglePlayback()`.
  - Added interactive seek slider + `-5s`/`+5s` skip buttons, debounced (60 ms) alignment dragging, `-100/-10/-1/+1/+10/+100` stepper buttons, fixed slider bounds (with `大范围 ±10s` toggle), `-60...18 dB` gain sliders (`-∞ dB` at `-60`), removed `step:` from all sliders, fixed `reverbWet` to `0...0.6`, added amber legacy duration-mismatch hint with `按尾端估算对齐`, and added move-to-Trash deletion with confirmation.
- **Automated macOS UI regression harness** (`ops/check-macos-ui.swift`):
  - Reusable `AXUIElement` + `screencapture` harness verifying 14 live checks and capturing screenshots to `.runtime/regression/`.

## 3. Automated Checks Run

| Check | Exact Command | Result |
| --- | --- | --- |
| Offline synthetic acceptance & Rust tests (32 tests) | `CI=true bash ops/ci-acceptance.sh` | **PASS** (exit 0; 10+1 `singee-audio`, 5 `singee-bridge`, 5 `singee-core-shared`, 10+1 `singee-project`, manifest & schema checks) |
| Rust lint | `cargo clippy --workspace --all-targets -- -D warnings` | **PASS** (exit 0, 0 warnings) |
| XCFramework build (3 targets) | `bash ops/build-xcframework.sh` | **PASS** (exit 0; `aarch64-apple-darwin`, `aarch64-apple-ios`, `aarch64-apple-ios-sim`) |
| Architecture gates (7/7) | `CI=true bash ops/check-architecture.sh` | **PASS** (exit 0; `failures=0 unverified=0`) |
| Ops Python tests | `python3 -m unittest discover -s ops -p 'test_*.py'` | **PASS** (exit 0; 16/16) |
| Swift/C package tests (macOS) | `SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test --package-path native/apple` | **PASS** (exit 0; 32/32, 0 warnings) |
| Strict C11 syntax (macOS + iOS sim) | `xcrun clang -std=c11 -fsyntax-only -Wall -Wextra -Wpedantic -Werror -Wno-nullability-extension ...` on `Sources/SingeeRT/*.c` | **PASS** (exit 0) |
| iOS 27 Swift 6 typecheck (`SingeeAudioMac`) | `xcrun swiftc -typecheck -swift-version 6 -warnings-as-errors -parse-as-library -target arm64-apple-ios27.0-simulator ...` | **PASS** (exit 0) |
| Xcode project generation | `rm -rf .runtime/DerivedData && make xcodeproj` | **PASS** (exit 0) |
| `SingeeMac` Debug build | `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeMac -configuration Debug -sdk macosx -destination 'platform=macOS,arch=arm64' -derivedDataPath .runtime/DerivedData CODE_SIGNING_ALLOWED=NO build` | **PASS** (exit 0; 0 Swift/C compiler warnings) |
| `SingeeIOS` Simulator build | `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath .runtime/DerivedData CODE_SIGNING_ALLOWED=NO build` | **PASS** (exit 0; 0 Swift/C compiler warnings) |
| `SingeeIOS` Device build | `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeIOS -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath .runtime/DerivedData CODE_SIGNING_ALLOWED=NO build` | **PASS** (exit 0; 0 Swift/C compiler warnings) |

*Note*: `xcodebuild` printed the benign `appintentsmetadataprocessor` notice (`Metadata extraction skipped, no AppIntents.framework dependency found`); zero Swift or C compiler warnings occurred across all three targets.

## 4. Live macOS 27 UI Regression (`ops/check-macos-ui.swift`)

- **Audio route during harness run**: MacBook Pro built-in microphone + built-in speaker (measured latency badge `70.2 ms · 延迟偏高`, speaker feedback lock active).
- **Command**:
  ```sh
  codesign --force --deep --sign - --entitlements apps/Singee/Resources/macOS/Singee.entitlements .runtime/DerivedData/Build/Products/Debug/Singee.app
  SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift ops/check-macos-ui.swift
  ```
- **Result**: **14/14 PASS, 0 FAIL** (exit 0):
  - `default-window-size` (`1080x780`)
  - `initial-tab-record` (`title=录音`)
  - `no-duplicate-english-warnings` (Chinese only)
  - `waveform-fits-above-transport` (`wave=613..726`, `h=113`, `transportMinY=844`, `winMaxY=898`)
  - `monitor-toggle-present` (`toggleValue=0`, non-BT speaker lock)
  - `capture-record-screenshot` (`.runtime/regression/record.png` — visually verified)
  - `switch-to-projects-tab` (`title=作品与导出`, `rows=3`)
  - `select-multiple-project-rows` (`offset0=-6 ms`, `offset1=-1000 ms`)
  - `projects-controls-present` (`seekW=291`, `alignW=589`)
  - `alignment-stepper-updates` (`-6 ms` -> `+4 ms` -> `-6 ms`)
  - `capture-projects-screenshot` (`.runtime/regression/projects.png` — visually verified, plus `projects_row2.png` showing the amber 4.6 s duration-mismatch hint and `按尾端估算对齐` button)
  - `switch-back-to-record-tab` (`title=录音`)
  - `waveform-fits-at-960x720` (`win=960x772`, `waveMaxY=726`, `transportMinY=836`)
  - `reopen-single-window-after-close` (`reopened=true`, `apps=1`, `wins=1`)

## 5. Explicitly Unverified Items

- `SINGEE_HARDWARE_ACCEPTANCE=1` full hardware acceptance suite: **unverified**.
- Fresh live recording & subjective listening alignment after the fix (both `system_passthrough` with late-started/paused music and `system_managed_mix`), on AirPods Pro and wired headphones: **unverified** (requires live human recording and listening).
- Live Bluetooth auto-disable toggle check on AirPods Pro connection/switch: **unverified** (covered by logic review and earlier speaker-lock harness run; host output was switched to built-in speakers during the final 14/14 run).
- Wired headphone round-trip latency `< 12 ms`: **unverified**.
- Live `system_managed_mix` audio restoration after unexpected process crash/exit and zero self-bleed into `bgm_raw.wav`: **unverified**.
- `MacMixPlayer` real audio audition of `seek(to:)`, `setAlignmentOffsetMs(_:)`, and `> 0 dB` boost through `PeakLimiter`: **unverified** (unit-tested for scheduling/state/gain APIs only).
- Physical iOS 27 device execution and launch: **unverified** (compile-only verification for `SingeeIOS`).
