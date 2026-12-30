# Contributing to Singee

Before changing behavior or contracts, read:
- [`AGENTS.md`](AGENTS.md) — non-negotiable engineering and product invariants
- [`docs/architecture/overview.md`](docs/architecture/overview.md) — topology, Apple 27 baseline, and core guarantees
- [`docs/architecture/ddd-contracts.md`](docs/architecture/ddd-contracts.md) — 4-layer Hexagonal Clean DDD and contract-first generation
- [`docs/contracts/bridge-v1.md`](docs/contracts/bridge-v1.md), [`docs/contracts/rt-ffi-v1.md`](docs/contracts/rt-ffi-v1.md), and [`docs/contracts/project-format-v1.md`](docs/contracts/project-format-v1.md)

---

## 1. Module Ownership & Core Independence

- **Recording Independence**: `crates/singee-core-shared`, `crates/singee-audio`, and `crates/singee-project` must never depend on `singee-models`, `singee-pitch`, `CoreAI`, `ONNX Runtime`, or any ML inference runtime/weights.
- **Shared Mechanisms, Not State**: `crates/singee-core-shared` owns strictly 6 technical submodules: `errors`, `limits`, `observability`, `ringbuf`, `schema`, and `timebase`. Domain state and storage schemas stay inside their owning crate.
- **Composition Root**: `crates/singee-bridge` is the sole crate wiring `infra -> app -> adapter` and exporting the `UniFFI` surface to SwiftUI.

---

## 2. 4-Layer Hexagonal Clean DDD Rules

Every business crate under `crates/` (`singee-audio`, `singee-project`, `singee-pitch`, `singee-mix`, `singee-models`) follows the exact same 4-layer inward dependency rule:

```text
singee-bridge ──► adapter/{uniffi,c_abi,cli} ──► app ──► domain ◄── infra/{rt,fs,dsp,apple,http}
```

| Layer | Responsibility | Allowed Dependencies |
| :--- | :--- | :--- |
| `domain/` | Entities, value objects, invariants, coded `DomainError`, outbound port traits | Rust std only (no OS, filesystem, network, AI, FFI, or generated wire DTOs) |
| `app/` | Use-case orchestration, state machines, transaction/atomicity coordination | Rust std + own `domain` + `singee-core-shared` |
| `adapter/` | Inbound driving adapters translating DTOs and mapping errors | `app`, `domain`, `singee-core-shared`, `contracts/gen` (**never imports `infra`**) |
| `infra/` | Outbound driven port implementations (C ABI RT bridge, atomic FS, DSP, HTTP) | `domain`, `singee-core-shared`, external SDKs (**never imports `app` or `adapter`**) |

- **No Flat Legacy Files**: A business crate's `src/` may contain only `lib.rs` and `{domain,app,adapter,infra}` (plus optional `arch_tests.rs`).
- **Architecture Gate**: `make check-arch` (`ops/check-architecture.sh`) fails CI if any boundary, license, RT-safety, or generated-code invariant is violated.

---

## 3. Contract-First Code Generation

All cross-language contracts and serialized schemas live in `contracts/`:
- `contracts/schema/project.schema.json` — `.singee/project.json` schema
- `contracts/schema/model-manifest.schema.json` — downloadable model pack manifest schema
- `contracts/schema/release-manifest.schema.json` — immutable release manifest schema
- `contracts/gen/` — generated `UniFFI` Swift bindings and `cbindgen` C ABI headers/modulemap (**never edit by hand**)

Whenever you modify exported `UniFFI` items, C ABI RT signatures, or `contracts/schema/*`:

```sh
# Regenerate UniFFI Swift bindings, C ABI headers, and verify schemas
make gen

# Verify generated artifacts are in sync without modifying them
bash ops/codegen.sh --check

# Regenerate the Xcode project (apps/Singee/Singee.xcodeproj, gitignored)
make xcodeproj
```

Compiled binary artifacts (`SingeeCoreFFI.xcframework`) are written to `.runtime/build/` by `ops/build-xcframework.sh` and are never committed to Git. Commit source contract changes, `contracts/gen/` text bindings, and implementation updates in the same PR.

---

## 4. Real-Time Safety, Privacy & Model Packs

- **RT Threads**: `native/apple/Sources/SingeeRT/` (pure C/C++) and Rust RT modules must be wait-free/lock-free and allocation-free. Verify Rust RT helpers with `assert_no_alloc`.
- **Structured Logging**: Emit JSON lines only from control/background threads via `singee-core-shared::observability`. Never log audio samples, filesystem paths, song titles, lyrics, or other running app names.
- **Model Packs**: Core weights are never stored in Git. Optional packs are verified by SHA-256 against `model-manifest.json` and gated on explicit license acceptance (`MODEL_LICENSES.md`).

---

## 5. Local Verification Matrix

Report every check explicitly; do not conflate build success with hardware verification.

```sh
# 1. Toolchain bootstrap (first time on macOS)
# rustup target add aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim
# cargo install --locked cbindgen@0.29.0 cargo-deny
# brew install xcodegen shellcheck actionlint

# 2. Contract sync, architecture gates, strict design-system gate, ops tests, and static checks
make check
make check-design-strict

# 3. Rust workspace tests, clippy, and license audit
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings
cargo deny check licenses

# 4. Build Apple XCFramework & verify Swift package / Xcode targets
bash ops/build-xcframework.sh --macos-only
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" swift test --package-path native/apple
make xcodeproj

# 5. Offline synthetic acceptance & optional visual screenshot matrix (no audio hardware required)
bash ops/ci-acceptance.sh
bash ops/screenshot-matrix.sh   # generates human-review PNGs under .runtime/screenshots/ (no pixel assertions)

# 6. Explicit real-hardware / real-Apple-ML acceptance (operator action)
SINGEE_HARDWARE_ACCEPTANCE=1 python3 ops/acceptance-hardware.py
SINGEE_APPLE_ML_ACCEPTANCE=1 python3 ops/acceptance-apple-ml.py
```

---

## 6. Branching, Pull Requests & Immutable Releases

1. **Trunk-Based Development**: `main` is the only ongoing development branch.
2. **Pull Requests**: Work in focused `feat/*`, `fix/*`, or `refactor/*` branches and open a PR targeting `main`. Use GitButler (`but`) locally when managing stacks/commits.
3. **Immutable Releases**: Cut releases from the exact verified `main` commit by pushing `release/vMAJOR.MINOR.PATCH` (`release.yml` validates branch creation, SemVer, exact `main` SHA, and non-existent tag before running CI, building artifacts, generating `release-manifest.json`, and tagging `vMAJOR.MINOR.PATCH`). Never delete, force-push, or append commits to a published `release/v*` branch or tag.

---

## 7. License

Singee's core repository is licensed under the [Apache License, Version 2.0](LICENSE) (Copyright 2026 Ziqian Zhao). Optional downloadable model packs remain subject to their own upstream licenses listed in [`MODEL_LICENSES.md`](MODEL_LICENSES.md).
