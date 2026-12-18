# Control-Plane Bridge Contract (v1)

The control plane crosses between SwiftUI (`apps/Singee`) and the Rust composition root (`crates/singee-bridge`) via `UniFFI`. Generated Swift bindings live in `contracts/gen/swift/` and must never be edited by hand.

## Principles
- Control-plane calls carry only commands, queries, configuration records, and throttled telemetry snapshots (meters, playhead, peaks). Never pass raw PCM buffers through `UniFFI`.
- Errors use coded `SingeeError` variants without exposing untrusted filesystem paths or raw OS text.
- `PlatformCapabilities` returned by `SingeeCore::capabilities` is authoritative for UI rendering.

## Phase 0 Surface
- `core_version() -> String`
- `platform_capabilities(platform: TargetPlatform) -> PlatformCapabilities`
