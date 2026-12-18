# Real-Time C ABI Contract (v1)

The data plane connects `native/apple/Sources/SingeeRT` (pure C/C++) to `crates/singee-audio` through generated C ABI headers in `contracts/gen/ffi/singee_rt.h` (produced by `cbindgen` using `cbindgen.toml`).

## Principles
- Every function exported in `singee_rt.h` marked RT-safe must be strictly lock-free, wait-free, non-allocating, and `noexcept`/no-panic (catch/avoid unwinding across FFI).
- Lifecycle (`create`/`destroy`) runs only on control threads before audio IO starts and after audio IO stops.
- Audio samples use interleaved or planar `float` (`f32`) at 48 kHz; meter readings use relaxed atomic floats.

## Exported Symbols (ABI v1)
- `uint32_t singee_rt_abi_version(void)` — returns the C ABI contract version (`1`). RT-safe.
- `float singee_rt_clamp_sample(float sample)` — maps non-finite values (`NaN`, `±Inf`) to `0.0f` and clamps finite samples to the default monitor safety limiter ceiling (`[-0.94406086, 0.94406086]`, `-0.5 dBFS`). RT-safe.
- `float singee_rt_soft_limit_export(float sample)` — maps non-finite values (`NaN`, `±Inf`) to `0.0f` and applies a C1-continuous soft-knee limiter (unity below 75% of ceiling) clamped strictly to the export true-peak ceiling (`[-0.8912509, 0.8912509]`, `-1.0 dBTP`). RT-safe.
