# Clean DDD and Contract-First Architecture

Complementing [`AGENTS.md`](../../AGENTS.md) and [`CONTRIBUTING.md`](../../CONTRIBUTING.md), Singee applies a uniform 4-layer Hexagonal Clean DDD structure across all 5 business crates (`singee-audio`, `singee-project`, `singee-pitch`, `singee-mix`, `singee-models`):

```text
crates/singee-bridge ──► adapter/{uniffi,c_abi} ──► app ──► domain ◄── infra/{rt,fs,dsp,apple,http}
```

## Rules

1. **Inward dependencies only**: `domain` depends only on Rust std; `app` depends on Rust std, its own `domain`, and `singee-core-shared`; `adapter` never imports `infra`; `infra` never imports `app` or `adapter`.
2. **No flat legacy files**: A business crate's `src/` holds only `lib.rs`, `{domain,app,adapter,infra}`, and optional `arch_tests.rs`.
3. **Share mechanisms, not data**: `singee-core-shared/src/` is restricted to the 6 mechanism submodules (`errors`, `limits`, `observability`, `ringbuf`, `schema`, `timebase`).
4. **Two distinct contract planes**:
   - **Control plane (`UniFFI`)**: Exported from `singee-bridge` into `contracts/gen/swift/` (`singee_bridge.swift`, `singee_bridgeFFI.h`, `module.modulemap`). Used for commands, queries, and throttled telemetry snapshots.
   - **Data plane (`cbindgen`)**: Exported from Rust RT FFI symbols into `contracts/gen/ffi/singee_rt.h`. Used by `SingeeRT` (pure C/C++) for zero-allocation PCM and atomic meter transfer.
   - **Serialized schemas (`contracts/schema/*.json`)**: Validated in `ops/codegen.sh --check` and CI.
