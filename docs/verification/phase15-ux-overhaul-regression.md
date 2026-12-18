# Phase 1.5 UX Overhaul & Concurrency Verification Report

- **Date**: 2026-12-18
- **Environment**: Apple Silicon MacBook Pro, macOS 27.2, Xcode 27.0 (`MacOSX27.0.sdk`, `iPhoneOS27.0.sdk`, `iPhoneSimulator27.0.sdk`), Swift 6.4, Rust 1.100.1, `xcodegen 2.45.3`, `but 0.23.0`
- **Scope**: Address user-reported usability regressions across `录音` and `作品与导出`, fix macOS 27 progress-bar scrubbing snap-back, add independent track Mute/Solo auditioning, enable concurrent & one-click AI processing, add project rename (`displayName`) and per-project-scoped delete, and ship `-configuration Release` (`-O`) for `Singee.app` (5–10× faster offline AI/AEC than unoptimized `Debug`). Note: an active in-progress `take-20261218-210702` Stage 2 AI job running in the prior `Debug` instance was allowed to complete (`bgm_inst.wav` + `vocal_clean.wav` persisted) before launching the new `Release` build.

## 1. Root Causes & Fixes

1. **Progress bar snapped back on click**: `MixExportView` used SwiftUI `Slider` with `onEditingChanged(true) { seekDraftTime = store.playbackTime }`; on macOS 27 clicking the track updated the binding before `onEditingChanged(true)` fired, overwriting the clicked timestamp back to `00:00`.
   - **Fix**: Added `apps/Singee/Sources/Shared/Mac/PlaybackScrubberBar.swift` backed by `GeometryReader` + `.highPriorityGesture(DragGesture(minimumDistance: 0))` (22 pt hit target, hover/drag thumb scaling, native `Slider` `.accessibilityRepresentation`) plus a 100 ms `lastSeekAt` grace window in `SingeeSessionStore.startPlaybackLoop()`.
2. **Two AI tasks blocked each other & lacked one-click batching**: `requestSeparateSelectedProjectBgm()` and `extractCleanVocalForSelectedProject()` both checked the global `isBusyProcessingAudio` lock.
   - **Fix**: Replaced global busy lock with per-project job tracking (`separatingProjectID`, `isSeparatingLoadedFile`, `echoProjectID`, `exportingProjectID`), added a FIFO cancellation-safe `actor CoreAIInferenceGate` so CPU `OfflineEchoCanceller` runs truly in parallel with `CoreAIStemSeparator` while overlapping CoreAI neural passes queue cleanly, added `requestProcessAllAIForSelectedProject()` (`一键全部处理`) and `cancelAllAIForSelectedProject()`, and fixed concurrent auto-save races by reloading `ProjectSummary` before writing.
3. **Slow AI/AEC runtime (~3–6 min for a 5-min song)**: Prior launched bundle was built with `-configuration Debug` (`-Onone`).
   - **Fix**: Built and signed `SingeeMac` with `-configuration Release` (`-O`).
4. **Delete blocked across unrelated projects & no rename**: `deleteProject` checked global `isBusyProcessingAudio`, used `.confirmationDialog`, and existed only in the detail header; `ProjectSummary` had no `displayName`.
   - **Fix**: Added optional backwards-compatible `displayName` (`1..=120` UTF-8 chars, no control chars) to `project.schema.json`, `singee-project`, `singee-bridge` (`rename_project`, never logging title or path, never renaming `.singee` bundles or modifying raw WAVs), and `ops/ci-acceptance.sh`. Added native `.alert` dialogs for rename (with `TextField`) and delete (move to Trash), accessible via left-list right-click `.contextMenu`, hover/selection `…` `Menu`, and detail header (plus double-click title rename). Scoped delete lock to `isProcessing(projectID: id)` so unrelated takes remain deletable while another take processes.
5. **No independent track listening**: Only a buried `包含伴奏` checkbox existed in `导出作品`.
   - **Fix**: Added audition-only `SoloTrack` (`独奏`) and `静音` buttons directly on both `我的人声` and `伴奏` rows (with a `独奏中（仅影响试听）` pill when active; export faithfully applies mute/volume while ignoring solo).
6. **Scattered controls & exposed complexity**:
   - **`RecordView.swift`**: Consolidated into 1 slim output bar (output device + refresh + `latency-badge`), conditional concise alert strip, and 2 side-by-side track cards (`我的人声` with mic picker right inside the header + collapsed `耳返音量与混响` `DisclosureGroup`; `伴奏` with header segmented `直通 | 调音 | 本地` + inline source/file controls + live meter), above `waveform-dual` and the transport bar.
   - **`MixExportView.swift`**: Consolidated into compact header, single-row transport + `PlaybackScrubberBar`, 1-line `智能处理` bar, unified `轨道` card (pixel-aligned 104 pt source-switch slots, `原始 | 提取` & `纯伴奏 | 原曲` pills, `静音`/`独奏`, sliders, and collapsed `更多` drawers housing `人声对齐`, `外放人声提取`, `AI 去原唱`, and `原唱音量`), and slim bottom export bar.

## 2. Automated Checks Run

| Check | Exact Command | Result |
| --- | --- | --- |
| Contract codegen & sync | `bash ops/codegen.sh` | **PASS** (exit 0; 3 schemas valid, `contracts/gen` updated) |
| Offline synthetic acceptance & Rust tests (38 tests) | `CI=true bash ops/ci-acceptance.sh` | **PASS** (exit 0; `singee-audio` 10+1, `singee-bridge` 5, `singee-core-shared` 5, `singee-project` 16+1) |
| Rust lint | `cargo clippy --workspace --all-targets -- -D warnings` | **PASS** (exit 0, 0 warnings) |
| XCFramework build (3 targets) | `bash ops/build-xcframework.sh` | **PASS** (exit 0; macOS / iOS / iOS Simulator) |
| Shell syntax & lint | `bash -n ops/ci-acceptance.sh && shellcheck -x ops/ci-acceptance.sh` | **PASS** (exit 0) |
| Architecture gates (7/7) | `CI=true bash ops/check-architecture.sh` | **PASS** (exit 0; `failures=0 unverified=0`) |
| Ops Python tests | `python3 -m unittest discover -s ops -p 'test_*.py'` | **PASS** (exit 0; 16/16) |
| Swift/C package tests (`native/apple`) | Unchanged since prior Phase 1.5 run (`39/39` PASS) | **PASS** (no edits under `native/apple/`) |
| `SingeeMac` Release build | `xcodebuild -project apps/Singee/Singee.xcodeproj -scheme SingeeMac -configuration Release -sdk macosx -destination 'platform=macOS,arch=arm64' -derivedDataPath .runtime/DerivedData CODE_SIGNING_ALLOWED=NO build` | **PASS** (exit 0; 0 Swift/C warnings) |
| `SingeeIOS` Simulator build | `xcodebuild ... -scheme SingeeIOS -configuration Debug -sdk iphonesimulator ... build` | **PASS** (exit 0; 0 Swift/C warnings) |
| `SingeeIOS` Device build | `xcodebuild ... -scheme SingeeIOS -configuration Debug -sdk iphoneos ... build` | **PASS** (exit 0; 0 Swift/C warnings) |

## 3. Live macOS 27 Desktop UI Regression (`Release/Singee.app`)

1. **Full 19-check AXUIElement + `CGEvent` harness** (`ops/check-macos-ui.swift .runtime/DerivedData/Build/Products/Release/Singee.app`):
   - **Result**: **19/19 PASS, 0 FAIL** (exit 0):
     - `default-window-size` (`1080x780`), `initial-tab-record` (`录音`), `no-duplicate-english-warnings` (Chinese only)
     - `waveform-fits-above-transport` (`h=113`), `waveform-fits-at-960x720`
     - `switch-to-projects-tab` (`rows=4`), `select-multiple-project-rows` (`take-20261218-210702` ↔ `take-20261218-195448`)
     - `scrubber-click-seeks-and-stays` (`frontmost=true`, `before=00:00 / 05:04`, `cgClick=02:32 / 05:04`, `cgHold=02:32 / 05:04`, `axHalf=02:32 / 05:04`, `axHold=02:32 / 05:04`, `axQuarter=01:16 / 05:04`)
     - `solo-and-mute-buttons-present` (`pillOn=true pillOff=true`)
     - `projects-controls-present`, `alignment-stepper-updates` (`-58 ms` → `-48 ms` → `-58 ms`)
     - `one-click-ai-and-drawers` (`aiAll=true extract=true separate=true origSlider=true`)
     - `rename-and-delete-alerts-work` (`rename(open=true field=true cancel=true) delete(open=true trash=true cancel=true)`)
     - `model-pack-sheet-opens-and-closes` (`opened=true foundClose=true closed=true`)
     - `switch-back-to-record-tab`, `reopen-single-window-after-close` (`apps=1 wins=1`)
   - Screenshots visually verified: `.runtime/regression/record.png`, `.runtime/regression/projects.png`, `.runtime/regression/projects_expanded.png`.
2. **Isolated end-to-end live Rename + Delete test** (`SINGEE_PROJECTS_DIR=.runtime/test-projects`, never touching real user projects):
   - Created synthetic `smoke-take.singee` (0.2 s 48 kHz mono float32 WAV + `project.json`).
   - Clicked `btn-rename-project`, focused `AXTextField`, set `"晴天（测试）"`, clicked `保存` → `label-project-title` updated to `"晴天（测试）"`.
   - Clicked `btn-delete-project`, clicked `移至废纸篓` → verified `smoke-take.singee` was removed from `.runtime/test-projects`.

## 4. Explicitly Unverified Items

- Subjective human listening check of `独奏`/`静音` auditioning, `PlaybackScrubberBar` dragging *while actively playing audio*, and `Release` export: **unverified**.
- Interactive end-to-end `一键全部处理` concurrent AI run inside `Release/Singee.app` (both `CoreAI` and `OfflineEchoCanceller` were verified individually on real audio in Phase 1.5; live simultaneous UI progress + wall-clock timing on a 5-min take in `Release` mode not yet re-timed): **unverified**.
- Chinese IME composition inside the rename `.alert` `TextField` (AX UTF-8 insertion `"晴天（测试）"` passed): **unverified**.
- `SINGEE_HARDWARE_ACCEPTANCE=1`, wired `< 12 ms` RTL, Bluetooth auto-disable on live AirPods switch, Mode B crash/exit recovery, and physical iOS 27 device execution: **unverified**.
