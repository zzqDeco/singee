# Singee

**Singee** is an open-source, local-first vocal recording, monitoring, and non-destructive post-production application for **macOS 27**, **iOS 27**, and **Android**, built around a shared **Rust** core and real-time native audio engines.

[Product Website](https://zzqdeco.github.io/singee/) · [Architecture Overview](docs/architecture/overview.md) · [Cross-Language Contracts](docs/architecture/ddd-contracts.md) · [Contributing Guide](CONTRIBUTING.md) · [Model Pack Licenses](MODEL_LICENSES.md)

---

## Overview

Singee captures dry vocals and accompaniment onto isolated tracks in real time, preserving original recordings throughout monitoring, pitch refinement, and mixing. All signal processing and optional neural inference execute entirely on the user's device—without cloud uploads, accounts, or telemetry containing user media.

With zero optional model packs installed, Singee functions as a complete low-latency vocal monitor, split-track recorder, mixer, and exporter.

## Key Capabilities

- **Low-Latency Real-Time Vocal Monitoring** — Native audio backends (`AUHAL` on macOS, `RemoteIO` on iOS, and low-latency native audio via JNI on Android) driven by allocation-free C/C++ callbacks and lock-free single-producer/single-consumer (`SPSC`) ring buffers.
- **macOS Accompaniment Capture Modes** — Supports both **System Passthrough** (`CATapMuteBehavior.unmuted`, zero added playback latency) and **Managed Live Mix** (`CATapMuteBehavior.mutedWhenTapped`, unified monitor balance with process-object self-exclusion and pre-fader accompaniment capture). Platform capabilities are surfaced dynamically per OS without rendering unsupported controls on mobile targets.
- **Non-Destructive Split-Track Projects (`.singee`)** — Captured `vocal_raw.wav` and `bgm_raw.wav` assets remain immutable on disk. Monitor reverb, listening gain, pitch correction, note-level adjustments, and vocal-chain processing are evaluated non-destructively until final bounce/export, with atomic forward-only schema migrations.
- **Optional On-Device Neural Processing** — Pluggable, SHA-256-verified model packs for pitch estimation, accompaniment-aware pitch curve control, full-band noise suppression, stem separation, and automated vocal-accompaniment mixing, accelerated natively via Apple 27 frameworks (`CoreAI`, `MusicUnderstanding`, `BNNSGraph`, `BackgroundAssets`) and cross-platform inference backends.
- **Privacy-Preserving Observability** — Structured JSON diagnostics run strictly off real-time threads and record only opaque identifiers, integer nanosecond timings, numeric audio metrics, and typed error codes—never raw audio, file paths, song titles, lyrics, or third-party application names.

## System Architecture

Singee enforces strict separation between real-time audio data paths, domain logic, and platform UI shells:

1. **4-Layer Hexagonal Clean DDD (`crates/`)** — Every business crate (`singee-audio`, `singee-project`, `singee-pitch`, `singee-mix`, `singee-models`) is organized into inward-pointing `domain`, `app`, `adapter`, and `infra` layers. Core recording crates (`singee-core-shared`, `singee-audio`, `singee-project`) are architecturally isolated from ML runtimes and model weights.
2. **Contract-First Cross-Language Boundaries (`contracts/`)** — Control-plane commands and downsampled UI snapshots cross `UniFFI`, while real-time PCM streams cross a `cbindgen`-generated C ABI. Serialized schemas (`project.json`, `model-manifest.json`, `release-manifest.json`) and generated bindings under `contracts/gen/` are verified in CI.
3. **Real-Time Thread Safety (`SingeeRT` & Rust RT)** — Audio render/capture callbacks prohibit heap allocation, mutex/rwlock acquisition, filesystem or network I/O, logging, Objective-C messaging, and `UniFFI` calls.

| Platform | UI Layer | Native Audio / ML Integration |
| :--- | :--- | :--- |
| **macOS 27** | SwiftUI (`apps/Singee`) | `Core Audio` (`AUHAL` + Process Tap), `SingeeRT`, `CoreAI`, `MusicUnderstanding`, `BNNSGraph`, `BackgroundAssets` |
| **iOS 27** | SwiftUI (`apps/Singee`) | `Core Audio` (`RemoteIO`), `SingeeRT`, `CoreAI`, `MusicUnderstanding`, `BNNSGraph`, `BackgroundAssets` |
| **Android** | Jetpack Compose / Material 3 (`apps/SingeeAndroid`) | Native C/C++ audio & DSP (`native/dsp-cpp`), JNI bridge, cross-platform Rust core & ONNX Runtime packs |

## Repository Structure

```text
apps/
  Singee/          SwiftUI client for macOS 27 and iOS 27 (XcodeGen spec: project.yml)
  SingeeAndroid/   Jetpack Compose client for Android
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

## Build and Verification

Refer to [`CONTRIBUTING.md`](CONTRIBUTING.md) for complete toolchain prerequisites and [`AGENTS.md`](AGENTS.md) for mandatory engineering invariants.

```sh
# 1. Verify contract sync, architectural boundaries, design-system rules, and ops unit tests
make check

# 2. Run Rust workspace unit/RT tests, lints, and license compliance checks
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

> **Verification Scope:** Contract checks, architecture gates, unit tests, and offline synthetic acceptance do not substitute for physical audio hardware or Apple 27 on-device ML validation. Real-hardware acceptance (`SINGEE_HARDWARE_ACCEPTANCE=1 python3 ops/acceptance-hardware.py`) and Apple ML acceptance (`SINGEE_APPLE_ML_ACCEPTANCE=1 python3 ops/acceptance-apple-ml.py`) are executed and reported separately.

## License

The Singee core repository is licensed under the [Apache License, Version 2.0](LICENSE).

Third-party dependency notices are documented in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md). Optional downloadable model packs are distributed outside this repository and remain governed by their respective upstream licenses—including non-commercial weight licenses such as `CC BY-NC-SA 4.0`—as detailed in [`MODEL_LICENSES.md`](MODEL_LICENSES.md).
