// SPDX-License-Identifier: Apache-2.0
// Pure C99 audio-thread helpers for Singee Apple adapters.
// All routines execute in bounded time with zero heap allocation, no locks,
// no I/O, no logging, and no runtime dispatch.

#ifndef SINGEE_APPLE_RT_H
#define SINGEE_APPLE_RT_H

#ifdef __cplusplus
extern "C" {
#endif

// Default monitor safety limiter ceiling (-0.5 dBFS), matching
// DEFAULT_MONITOR_LIMITER_LINEAR in singee-core-shared.
#define SINGEE_APPLE_RT_LIMITER_CEILING 0.94406086f

// Clamps a sample to [-SINGEE_APPLE_RT_LIMITER_CEILING, +SINGEE_APPLE_RT_LIMITER_CEILING].
// Non-finite inputs (NaN or +/-Inf) map to 0.0f.
float singee_apple_rt_clamp_sample(float sample);

// Sums weighted vocal and accompaniment samples and clamps the result via
// singee_apple_rt_clamp_sample. Non-finite sample or gain inputs contribute 0.0f.
float singee_apple_rt_mix_frame(
    float vocal,
    float vocal_gain,
    float bgm,
    float bgm_gain
);

// One-pole gain smoother advancing current toward target by coeff in [0.0f, 1.0f].
// Non-finite target maps to 0.0f; non-finite current snaps to target;
// non-finite coeff retains current.
float singee_apple_rt_smooth_gain(float current, float target, float coeff);

#ifdef __cplusplus
}
#endif

#endif // SINGEE_APPLE_RT_H
