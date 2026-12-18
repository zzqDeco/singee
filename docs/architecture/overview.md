# Architecture Overview

Singee keeps real-time vocal recording, monitoring, and non-destructive project storage strictly independent from AI inference and optional model packs. With zero model packs installed, Singee remains a complete low-latency monitor, recorder, mixer, and exporter.

## Module Ownership

| Module | Owns |
| :--- | :--- |
| `apps/Singee` | SwiftUI presentation for macOS 27 and iOS 27; consumes `UniFFI` control snapshots and renders only capabilities declared by `PlatformCapabilities` |
| `crates/singee-bridge` | Composition root wiring `infra -> app -> adapter` and exporting the `UniFFI` surface |
| `crates/singee-audio` | Independent pillar: monitor routing state machine, macOS dual accompaniment modes, delay compensation, device health checks, and RT ring-buffer transport |
| `crates/singee-project` | `.singee` bundle layout, atomic `project.json` writes, forward-only schema migrations, undo log, and segmented render cache |
| `crates/singee-pitch` | F0 contour decomposition, key-aware correction curve generation, note segmentation, and hybrid local resynthesis scheduling |
| `crates/singee-mix` | Real-time vocal chain (HPF/EQ/de-esser/compressor/reverb), loudness balancing, true-peak limiter, and offline export |
| `crates/singee-models` | Model pack manifest validation, SHA-256 checks, license-acceptance gating, download state machine (never stores weights) |
| `crates/singee-core-shared` | Strictly 6 shared technical mechanisms: `errors`, `limits`, `observability`, `ringbuf`, `schema`, `timebase` |
| `native/apple` | Thin Apple 27 adapter package: `SingeeRT` (pure C/C++), `SingeeAudioMac`, `SingeeAudioIOS`, `SingeeAppleML`, `SingeeAssets` |

## Core Guarantees

1. **Split-track capture**: `vocal_raw.wav` and `bgm_raw.wav` are captured separately (48 kHz / 32-bit float) and never overwritten after recording stops.
2. **Real-time isolation**: High-frequency PCM stays strictly inside C/C++ and Rust lock-free SPSC ring buffers (`rtrb`). Neither SwiftUI nor `UniFFI` touches raw audio callbacks.
3. **Apple 27 baseline with cross-platform core**: Apple 27 frameworks (`CoreAI`, `MusicUnderstanding`, `BNNSGraph`, `BackgroundAssets`, `Speech`, `FoundationModels`) plug into Rust outbound ports; future Windows/Android clients reuse every crate under `crates/`.
