# Real-Time C ABI Contract (v1)

The data plane connects `native/apple/Sources/SingeeRT` (pure C/C++) to `crates/singee-audio` through generated C ABI headers in `contracts/gen/ffi/singee_rt.h` (produced by `cbindgen` using `cbindgen.toml`).

## Principles
- Every function exported in `singee_rt.h` marked RT-safe must be strictly lock-free, wait-free, non-allocating, and `noexcept`/no-panic (catch/avoid unwinding across FFI).
- Lifecycle (`create`/`destroy`) runs only on control threads before audio IO starts and after audio IO stops.
- Audio samples use interleaved or planar `float` (`f32`) at 48 kHz; meter readings use relaxed atomic floats.
