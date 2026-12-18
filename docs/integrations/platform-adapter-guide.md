# Platform Adapter Guide

To add a new platform (e.g., Windows or Android) without duplicating core logic:

1. Reuse all crates in `crates/` unchanged.
2. Add a native directory under `native/<platform>/` implementing:
   - Lock-free RT audio I/O speaking `contracts/gen/ffi/singee_rt.h`.
   - Outbound ML/analysis ports (e.g., `ONNX Runtime` + pure-Rust fallbacks).
   - Model pack storage/download speaking `singee-models` port traits.
   - Authoritative `PlatformCapabilities` for the platform.
3. Generate control-plane bindings via `UniFFI` (Kotlin for Android, C++/C#/Python as needed for Windows) from `crates/singee-bridge`.
4. Add a platform acceptance checklist and record real-device evidence under `docs/verification/`.
