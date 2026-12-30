# Singee

Free, open-source singing recorder and automatic pitch-correction app built for **macOS 27** and **iOS 27**, with a cross-platform **Rust** core.

## Highlights

- **Ultra-low-latency vocal monitoring** via Core Audio (`AUHAL` on macOS, `RemoteIO` on iOS) with pure C/C++ real-time callbacks and lock-free SPSC ring buffers.
- **Dual macOS accompaniment modes**:
  - **System passthrough** (`CATapMuteBehavior.unmuted`) for zero added accompaniment latency.
  - **Managed live mix** (`CATapMuteBehavior.mutedWhenTapped`) to balance heard accompaniment and vocal monitor directly inside Singee, with three-layer self-exclusion protection and pre-fader recording.
- **Split-track, non-destructive `.singee` projects**: `vocal_raw.wav` and `bgm_raw.wav` are never overwritten.
- **Apple 27 native on-device ML**: `MusicUnderstanding` (time-varying key, LUFS, structure, vocal activity), `CoreAI` (`.aimodel` / `.aimodelc`), `BNNSGraph` (real-time-safe CPU graphs), `BackgroundAssets` (Apple-hosted model packs), and future `Speech` / `FoundationModels` integrations behind cross-platform Rust ports.
- **Simple, foolproof tuning & mixing**: presets, plain-language sliders, A/B dry comparison, and a 3-gesture simplified piano roll (Phase 2).

## Repository Layout

- `apps/Singee/` — SwiftUI app for macOS 27 and iOS 27 (generated via `XcodeGen` from `project.yml`)
- `crates/` — Shared Rust workspace following 4-layer Hexagonal Clean DDD (`singee-audio`, `singee-project`, `singee-pitch`, `singee-mix`, `singee-models`, `singee-core-shared`, `singee-bridge`)
- `native/apple/` — Thin Swift 6.4 / C / C++ Apple 27 adapter package (`SingeeRT`, `SingeeAudioMac`, `SingeeAudioIOS`, `SingeeAppleML`, `SingeeAssets`)
- `contracts/` — JSON Schemas and tool-generated `UniFFI` / `cbindgen` bindings (`contracts/gen/`, never edited by hand)
- `docs/` — Architecture, contracts, design system (`docs/design/`), phased product specs, integration guides, and PR verification reports
- `ops/` — Codegen, architecture gates, manifest generator/tests, offline acceptance, and real-hardware acceptance harnesses
- `tools/` — Model conversion pipeline and synthetic fixture generators

## Quick Start

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for toolchain setup and the full verification matrix, and [`AGENTS.md`](AGENTS.md) for non-negotiable engineering invariants.

## License

Core repository: [Apache-2.0](LICENSE). See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) and [`MODEL_LICENSES.md`](MODEL_LICENSES.md) for third-party dependencies and optional downloadable model packs.
