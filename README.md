<div align="center">

<img src="docs/site/assets/img/app-icon-256.webp" alt="Singee App Icon" width="112" height="112" />

<h1>Singee</h1>

<p><strong>Record dry vocals alongside any backing track—tune, mix, and export completely offline.</strong></p>

<p>An open-source, local-first vocal studio for <strong>macOS 27</strong>, <strong>iOS 27</strong>, and <strong>Android</strong>.</p>

<p>
  <a href="https://github.com/zzqDeco/singee/releases/latest">
    <img src="https://img.shields.io/github/v/release/zzqDeco/singee?label=Release&color=6366f1&style=flat-square" alt="Latest Release" />
  </a>
  <img src="https://img.shields.io/badge/Platforms-macOS%2027%20%C2%B7%20iOS%2027%20%C2%B7%20Android-111827?style=flat-square" alt="Supported Platforms" />
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-Apache--2.0-10b981?style=flat-square" alt="Apache-2.0 License" />
  </a>
  <img src="https://img.shields.io/badge/Privacy-100%25%20On--Device-0ea5e9?style=flat-square" alt="100% On-Device" />
  <img src="https://img.shields.io/badge/Languages-7%20Locales-8b5cf6?style=flat-square" alt="7 UI Locales" />
</p>

<p>
  <a href="https://zzqdeco.github.io/singee/">Website</a> &nbsp;&middot;&nbsp;
  <a href="#download--install">Download</a> &nbsp;&middot;&nbsp;
  <a href="#product-tour">Product Tour</a> &nbsp;&middot;&nbsp;
  <a href="#optional-offline-ai-packs">Offline AI Packs</a> &nbsp;&middot;&nbsp;
  <a href="#privacy-by-design">Privacy</a> &nbsp;&middot;&nbsp;
  <a href="#architecture--contributing">Architecture</a>
</p>

<br />

<img src="docs/site/assets/img/macos-studio-en.webp" alt="Singee macOS Studio Workspace" width="100%" />

<p><em>Non-destructive split-track recording, vocal presets, note-level tuning, and export—running natively on your device.</em></p>

</div>

---

## Why Singee?

Recording a vocal cover or demo usually forces an uncomfortable trade-off:

- **Consumer karaoke apps** bake heavy effects permanently into compressed audio, require accounts or subscriptions, upload your voice to remote servers, and lock you into their built-in catalog.
- **Traditional desktop DAWs** demand virtual loopback drivers, complex routing buses, expensive plugins, and a steep learning curve just to sing over a song.

**Singee sits in the sweet spot.** It gives singers an approachable, native studio that keeps every take clean, private, and editable—from the first headphone monitor check to the final exported master or vinyl video.

| Capability | Typical Karaoke Apps | Traditional DAWs | **Singee** |
| :--- | :---: | :---: | :---: |
| **Zero-setup backing capture from any player (macOS)** | Locked catalog | Manual loopback routing | **Built-in Process Tap** |
| **Non-destructive dry vocal & backing split tracks** | Baked / lossy | Manual track setup | **Automatic by default** |
| **Real-time low-latency headphone monitoring** | Limited | Hardware-dependent | **Native RT audio engine** |
| **Optional offline AI denoise, pitch & auto-mix** | Cloud-only | Paid third-party plugins | **Verifiable local packs** |
| **Accounts, subscriptions, or cloud media uploads** | Required | Varies | **None — 100% local** |
| **Open-source core (`Apache-2.0`)** | No | Rarely | **Yes** |

### Highlights

- **Sing Over Any Player on macOS** — Play backing tracks in Apple Music, Spotify, YouTube, or any local player. Singee captures your dry voice and the accompaniment onto separate lossless tracks in real time using either **System Passthrough** (zero added playback latency) or **Managed Live Mix** (unified headphone mix balance with automatic self-exclusion).
- **Non-Destructive by Design** — Original dry vocals (`vocal_raw.wav`) and accompaniment (`bgm_raw.wav`) are never overwritten after capture. Revisit a project weeks later to switch vocal styles, refine individual notes, or rebalance the mix without losing raw audio.
- **Low-Latency Monitoring & Feedback Guard** — Native real-time audio backends provide clean headphone monitoring with optional monitor reverb, and automatically lock monitoring off on built-in speakers to prevent acoustic feedback howling.
- **Optional On-Device AI Polish** — Core recording works out of the box with zero model downloads. Add optional, SHA-256-verified offline packs whenever you want room noise suppression, instrumental/vocal separation, accompaniment-aware pitch refinement ([VoxTune](https://github.com/zzqDeco/voxtune)), or one-click vocal-to-backing mixing ([VoxGlue](https://github.com/zzqDeco/voxglue)).
- **Audio & Spinning Vinyl Video Export** — Bounce lossless WAV, share-ready M4A/AAC, or a 1080×1080 spinning vinyl MP4 video directly from your studio workspace.
- **7 Built-in Languages** — Native localization for English, 简体中文, 繁體中文, 日本語, 한국어, Français, and Deutsch.

---

## Download & Install

Prebuilt binaries and release checksums (`SHA256SUMS.txt`) are published on [GitHub Releases](https://github.com/zzqDeco/singee/releases/latest).

| Platform | Requirements | Distribution | Download |
| :--- | :--- | :--- | :--- |
| **macOS** | macOS 27+ (Apple Silicon) | Signed `.dmg` (`4.78 MB`) · *Mac App Store in review* | [Singee-v0.8.0-macos-arm64.dmg](https://github.com/zzqDeco/singee/releases/download/v0.8.0/Singee-v0.8.0-macos-arm64.dmg) |
| **Android** | Android ARM64 | Direct `.apk` (`121.5 MB`) | [Singee-v0.8.0-android-arm64.apk](https://github.com/zzqDeco/singee/releases/download/v0.8.0/Singee-v0.8.0-android-arm64.apk) |
| **iOS** | iOS 27+ (iPhone / iPad) | TestFlight Beta *(external review pending)* · *App Store in review* | [TestFlight Link](https://testflight.apple.com/join/WBp1tfGx) · [Build via Xcode 27](#build--verify-from-source) |

> **Platform Capability Note:** Singee exposes only the capabilities natively supported by each operating system. Live system-audio capture from third-party apps (`Core Audio Process Tap`) is available on **macOS 27**; **iOS 27** and **Android** focus on importing local backing tracks, split-track recording, monitoring, mixing, and export without rendering unsupported system-capture controls.

---

## Product Tour

### 1. Live Split-Track Recording (macOS)

Choose your microphone and accompaniment mode, monitor with low latency, and capture isolated dry vocal and backing tracks in one click.

<p align="center">
  <img src="docs/site/assets/img/macos-record-en.webp" alt="Singee macOS Live Recording Interface" width="100%" />
</p>

### 2. Modular Offline AI & Spinning Vinyl Export (macOS)

Install only the offline AI capabilities you need—each pack displays its exact license and size—and turn finished takes into shareable 1080×1080 spinning vinyl MP4 videos.

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/site/assets/img/macos-ai-en.webp" alt="Singee macOS Offline AI Pack Manager" width="100%" />
      <p align="center"><em>On-device AI Pack Manager with explicit license review and SHA-256 verification.</em></p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/site/assets/img/macos-vinyl-en.webp" alt="Singee macOS Vinyl Video Exporter" width="100%" />
      <p align="center"><em>Export lossless WAV, M4A, or a 1080&times;1080 spinning vinyl MP4 video.</em></p>
    </td>
  </tr>
</table>

### 3. Native Mobile Studio (iOS 27 & Android)

Designed natively for touch on **iOS 27** (SwiftUI) and **Android** (Jetpack Compose / Material 3)—preserving the same local-first `.singee` project format and offline AI packs.

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/site/assets/img/ios-studio-en.webp" alt="Singee iOS 27 Studio View" width="100%" />
      <p align="center"><em>iOS 27 studio workspace for non-destructive mixing, pitch refinement, and export.</em></p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/site/assets/img/ios-ai-en.webp" alt="Singee iOS 27 Offline AI Manager" width="100%" />
      <p align="center"><em>Manage and verify optional Apple 27 CoreAI model packs directly on iPhone.</em></p>
    </td>
  </tr>
</table>

---

## Optional Offline AI Packs

> **Zero-Pack Independence:** With **zero** model packs installed, Singee remains a complete low-latency monitor, split-track recorder, mixer, and exporter. Core recording modules (`singee-audio`, `singee-project`, `singee-core-shared`) have zero ML runtime or weight dependencies, and disabling or removing any pack never hides or corrupts existing `.singee` projects.

Model weights are never bundled in Git or baked into core app binaries. Every pack is downloaded on demand, verified against SHA-256 checksums in `model-manifest.json`, and activated only after explicit user license review.

| Capability | Pack ID(s) | Purpose | Weights License |
| :--- | :--- | :--- | :--- |
| **Pitch Tracking** | `pitch-fcpe`, `pitch-swiftf0` | Fast on-device monophonic vocal F0 estimation | `MIT` |
| **Expressive Pitch Correction** | `pitch-voxtune` | Accompaniment-aware 100 Hz neural pitch-curve controller ([VoxTune](https://github.com/zzqDeco/voxtune)) | `CC BY-NC-SA 4.0` *(non-commercial)* |
| **Vocal Noise Suppression** | `denoise-dfnet3` | Full-band room, fan, and ambient denoising (DeepFilterNet3) | `MIT OR Apache-2.0` |
| **Instrumental Separation** | `stem-mdx-inst-hq-3` | Offline vocal/accompaniment separation from full songs | Upstream UVR / KUIELab *(non-commercial)* |
| **Automated Vocal Mixing** | `mix-voxglue-v4`, `mix-voxglue-dfnet3-v4` | Differentiable console auto-mixing for studio and denoised vocals ([VoxGlue](https://github.com/zzqDeco/voxglue)) | `CC BY-NC-SA 4.0` *(non-commercial)* |
| **Pro Analysis & Resynthesis** | `pro-rmvpe`, `pro-midi-game`, `pro-vocoder-pc-nsf-hifigan` | High-precision offline F0, note MIDI transcription, and vocoding | `Apache-2.0` / `CC BY-NC-SA 4.0` |

See [`MODEL_LICENSES.md`](MODEL_LICENSES.md) for full upstream attributions and license terms.

---

## Privacy by Design

- **No Accounts or Subscriptions** — Launch and record immediately with zero sign-in walls.
- **100% On-Device Audio** — Recordings, edits, AI inference, and exports run entirely on local hardware. Your voice is never uploaded to a server.
- **Zero-PII Diagnostics** — Structured JSON diagnostics execute strictly off real-time audio threads and record only opaque session/project IDs, integer nanosecond timings, numeric audio metrics, and safe error codes—never raw audio, filesystem paths, song titles, lyrics, or running third-party app names.
- Read the full [Privacy Policy](https://zzqdeco.github.io/singee/privacy.html).

---

## Open-Source Audio Ecosystem

Singee is developed alongside two standalone, glass-box neural audio controller repositories that output bounded DSP control trajectories rather than black-box synthesized waveforms:

| Repository | Role | License (Code / Weights) |
| :--- | :--- | :--- |
| **[Singee](https://github.com/zzqDeco/singee)** *(this repo)* | Cross-platform local-first vocal recording, monitoring, mixing, and export application | `Apache-2.0` / Optional packs |
| **[VoxTune](https://github.com/zzqDeco/voxtune)** | Accompaniment- and reference-aware 100 Hz neural pitch correction & note segmentation controller | `Apache-2.0` / `CC BY-NC-SA 4.0` |
| **[VoxGlue](https://github.com/zzqDeco/voxglue)** | Differentiable 50 Hz neural automatic mixing controller driving a physical console | `Apache-2.0` / `CC BY-NC-SA 4.0` |

---

## Architecture & Contributing

Singee enforces strict separation between platform UI shells, Rust domain logic, real-time C/C++ audio callbacks, and optional ML accelerators:

```mermaid
flowchart LR
  subgraph UI["Platform UI Shells"]
    SwiftUI["SwiftUI App (macOS 27 / iOS 27)"]
    Compose["Jetpack Compose App (Android)"]
  end

  subgraph Core["Shared Rust Core (4-Layer Clean DDD)"]
    Bridge["singee-bridge (UniFFI + cbindgen C ABI)"]
    Audio["singee-audio & singee-project (Zero ML Deps)"]
    DSP["singee-pitch, singee-mix, singee-models"]
  end

  subgraph RT["Allocation-Free Real-Time Audio"]
    AppleRT["SingeeRT (C/C++ AUHAL / Process Tap / RemoteIO)"]
    AndroidRT["Android JNI & native/dsp-cpp"]
  end

  subgraph ML["Optional On-Device ML Backends"]
    CoreAI["Apple 27 CoreAI / BNNSGraph / BackgroundAssets"]
    ONNX["ONNX Runtime (Cross-Platform Packs)"]
  end

  SwiftUI <-->|"UniFFI commands & snapshots"| Bridge
  Compose <-->|"JNI / UniFFI"| Bridge
  Bridge --> Audio
  Bridge --> DSP
  Audio <-->|"Lock-free SPSC rtrb PCM"| AppleRT
  Audio <-->|"Lock-free SPSC rtrb PCM"| AndroidRT
  DSP -.->|"Optional verified packs"| CoreAI
  DSP -.->|"Optional verified packs"| ONNX
```

### Core Engineering Invariants

1. **4-Layer Hexagonal Clean DDD (`crates/`)** — Every business crate (`singee-audio`, `singee-project`, `singee-pitch`, `singee-mix`, `singee-models`) separates `domain`, `app`, `adapter`, and `infra` with inward-pointing dependencies.
2. **Real-Time Audio Thread Safety (`SingeeRT` & Rust RT)** — Audio callbacks prohibit heap allocation (`malloc`/`new`/ARC), mutex/rwlock acquisition, file or network I/O, logging, Objective-C messaging, and `UniFFI` crossings. Raw PCM moves exclusively over lock-free `rtrb` SPSC ring buffers.
3. **Safe macOS Accompaniment Capture** — `system_managed_mix` (`CATapMuteBehavior.mutedWhenTapped`) activates only after resolving our own process `AudioObjectID` via `kAudioHardwarePropertyTranslatePIDToProcessObject` and excluding it from the tap; Singee never falls back silently to an unfiltered global tap and locks capture mode switching while actively recording.
4. **Atomic, Forward-Only `.singee` Storage** — `project.json` schema migrations are forward-only and written atomically (`.tmp` → `fsync` → `rename`) without touching immutable raw WAV recordings.
5. **Contract-First Cross-Language Boundaries** — JSON Schemas (`contracts/`) and tool-generated `UniFFI` / `cbindgen` bindings (`contracts/gen/`) are never edited by hand and are verified in CI.

### Platform Stack

| Platform | UI Layer | Native Audio & Optional ML Integration |
| :--- | :--- | :--- |
| **macOS 27** | SwiftUI (`apps/Singee`) | `Core Audio` (`AUHAL` + Process Tap), `SingeeRT`, `CoreAI`, `MusicUnderstanding`, `BNNSGraph`, `BackgroundAssets` |
| **iOS 27** | SwiftUI (`apps/Singee`) | `Core Audio` (`RemoteIO`), `SingeeRT`, `CoreAI`, `MusicUnderstanding`, `BNNSGraph`, `BackgroundAssets` |
| **Android** | Jetpack Compose / Material 3 (`apps/SingeeAndroid`) | Native C/C++ audio & DSP (`native/dsp-cpp`), JNI bridge, shared Rust core, `ONNX Runtime` |

### Repository Structure

```text
apps/
  Singee/          SwiftUI client for macOS 27 and iOS 27 (XcodeGen spec: project.yml)
  SingeeAndroid/   Jetpack Compose / Material 3 client for Android
crates/            Shared Rust workspace (singee-core-shared, singee-audio, singee-project,
                   singee-pitch, singee-mix, singee-models, singee-bridge)
native/
  apple/           Swift 6.4 / C / C++ Apple 27 adapter package (SingeeRT, SingeeAudioMac,
                   SingeeAudioIOS, SingeeAppleML, SingeeAssets)
  dsp-cpp/         Shared real-time C++ DSP primitives
contracts/         JSON Schemas and tool-generated UniFFI / cbindgen bindings (contracts/gen/)
docs/              Architecture specs, FFI/storage contracts, design system, and product site
ops/               Codegen, architecture/design gates, manifest tooling, and acceptance suites
tools/             Model conversion utilities and synthetic audio fixture generators
```

### Build & Verify from Source

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for toolchain prerequisites and [`AGENTS.md`](AGENTS.md) for mandatory contributor invariants. Before changing cross-language boundaries, read [`bridge-v1.md`](docs/contracts/bridge-v1.md), [`rt-ffi-v1.md`](docs/contracts/rt-ffi-v1.md), and [`project-format-v1.md`](docs/contracts/project-format-v1.md).

```sh
# 1. Verify contract sync, architectural boundaries, design-system rules, and ops tests
make check

# 2. Run Rust workspace unit/RT tests, strict clippy lints, and license compliance
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings
cargo deny check licenses

# 3. Build the macOS XCFramework, test the Apple native package, and generate the Xcode project
bash ops/build-xcframework.sh --macos-only
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test --package-path native/apple
make xcodeproj

# 4. Run offline synthetic end-to-end acceptance (no physical audio hardware required)
bash ops/ci-acceptance.sh
```

> **Verification Scope:** Contract checks, architecture gates, unit/RT tests, and offline synthetic acceptance do not substitute for physical audio hardware or Apple 27 on-device ML validation. Real-hardware acceptance (`SINGEE_HARDWARE_ACCEPTANCE=1 python3 ops/acceptance-hardware.py`) and Apple ML acceptance (`SINGEE_APPLE_ML_ACCEPTANCE=1 python3 ops/acceptance-apple-ml.py`) are executed and reported separately.

### Further Reading

- [Architecture Overview](docs/architecture/overview.md) · [Cross-Language DDD Contracts](docs/architecture/ddd-contracts.md)
- [UniFFI Bridge Contract (`bridge-v1.md`)](docs/contracts/bridge-v1.md) · [Real-Time C ABI (`rt-ffi-v1.md`)](docs/contracts/rt-ffi-v1.md) · [Project Format (`project-format-v1.md`)](docs/contracts/project-format-v1.md)
- [Contributing Guide](CONTRIBUTING.md) · [Engineering Invariants (`AGENTS.md`)](AGENTS.md)

---

## License

The Singee core repository is licensed under the **[Apache License, Version 2.0](LICENSE)** (App Store compatible; GPL/AGPL dependencies are disallowed in core binaries and enforced via `deny.toml`).

Third-party notices are listed in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md). Optional downloadable model packs live outside this repository and remain governed by their upstream licenses—including non-commercial weight licenses such as `CC BY-NC-SA 4.0`—as documented in [`MODEL_LICENSES.md`](MODEL_LICENSES.md).
