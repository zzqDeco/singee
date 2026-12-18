// SPDX-License-Identifier: Apache-2.0
// Pure C99 audio-thread helpers for Singee Apple adapters.
// Bounded-time arithmetic only: zero heap allocation, no locks, no I/O.

#include "singee_apple_rt.h"

#include <math.h>

float singee_apple_rt_clamp_sample(float sample) {
    if (!isfinite(sample)) {
        return 0.0f;
    }
    if (sample > SINGEE_APPLE_RT_LIMITER_CEILING) {
        return SINGEE_APPLE_RT_LIMITER_CEILING;
    }
    if (sample < -SINGEE_APPLE_RT_LIMITER_CEILING) {
        return -SINGEE_APPLE_RT_LIMITER_CEILING;
    }
    return sample;
}

float singee_apple_rt_mix_frame(
    float vocal,
    float vocal_gain,
    float bgm,
    float bgm_gain
) {
    const float vocal_term =
        (isfinite(vocal) && isfinite(vocal_gain)) ? (vocal * vocal_gain) : 0.0f;
    const float bgm_term =
        (isfinite(bgm) && isfinite(bgm_gain)) ? (bgm * bgm_gain) : 0.0f;
    return singee_apple_rt_clamp_sample(vocal_term + bgm_term);
}

float singee_apple_rt_smooth_gain(float current, float target, float coeff) {
    if (!isfinite(target)) {
        return 0.0f;
    }
    if (!isfinite(current)) {
        return target;
    }
    if (!isfinite(coeff)) {
        return current;
    }
    float alpha = coeff;
    if (alpha <= 0.0f) {
        return current;
    }
    if (alpha >= 1.0f) {
        return target;
    }
    const float stepped = current + (target - current) * alpha;
    return isfinite(stepped) ? stepped : target;
}
