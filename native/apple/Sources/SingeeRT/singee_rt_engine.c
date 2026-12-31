// SPDX-License-Identifier: Apache-2.0
// Pure C11 wait-free, zero-allocation real-time audio engine implementation.

#include "singee_rt_engine.h"
#include "singee_apple_rt.h"

#include <math.h>
#include <stdalign.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static const uint32_t kCombLengthsL[SINGEE_RT_NUM_COMBS] = { 1217u, 1361u, 1493u, 1609u };
static const uint32_t kCombLengthsR[SINGEE_RT_NUM_COMBS] = { 1249u, 1381u, 1511u, 1637u };
static const uint32_t kAllpassLengthsL[SINGEE_RT_NUM_ALLPASS] = { 241u, 557u };
static const uint32_t kAllpassLengthsR[SINGEE_RT_NUM_ALLPASS] = { 263u, 577u };

static const float kReverbInputGain = 0.12f;
static const float kReverbFeedback = 0.80f;
static const float kReverbDamp = 0.35f;
static const float kReverbAllpassFeedback = 0.50f;
static const float kVocalClipThreshold = 0.99f;

static _Atomic uint64_t g_active_tap_pair = 0u;

static inline uint32_t singee_rt_float_to_bits(float value) {
    uint32_t bits = 0u;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

static inline float singee_rt_bits_to_float(uint32_t bits) {
    float value = 0.0f;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

static inline float singee_rt_sanitize_clamp(float value, float min_val, float max_val) {
    if (!isfinite(value)) {
        return 0.0f;
    }
    if (value < min_val) {
        return min_val;
    }
    if (value > max_val) {
        return max_val;
    }
    return value;
}

static inline float singee_rt_undenormal(float sample) {
    if (fabsf(sample) < 1e-20f) {
        return 0.0f;
    }
    return isfinite(sample) ? sample : 0.0f;
}

static inline void singee_rt_atomic_update_max_float(_Atomic uint32_t *slot, float candidate) {
    if (!isfinite(candidate) || candidate <= 0.0f) {
        return;
    }
    const uint32_t desired_bits = singee_rt_float_to_bits(candidate);
    uint32_t expected_bits = atomic_load_explicit(slot, memory_order_relaxed);
    for (uint32_t attempt = 0u; attempt < 4u; ++attempt) {
        const float expected_val = singee_rt_bits_to_float(expected_bits);
        if (candidate <= expected_val) {
            return;
        }
        if (atomic_compare_exchange_weak_explicit(
                slot,
                &expected_bits,
                desired_bits,
                memory_order_relaxed,
                memory_order_relaxed)) {
            return;
        }
    }
}

static inline void singee_rt_record_first_host_time(_Atomic uint64_t *slot, uint64_t host_time) {
    if (host_time == 0u) {
        return;
    }
    uint64_t expected = 0u;
    (void)atomic_compare_exchange_strong_explicit(
        slot,
        &expected,
        host_time,
        memory_order_release,
        memory_order_relaxed
    );
}

static void singee_rt_biquad_init_hpf(SingeeRTBiquad *biquad, double sample_rate, double cutoff_hz) {
    const double fs = (sample_rate > 1000.0 && isfinite(sample_rate)) ? sample_rate : 48000.0;
    const double w0 = 2.0 * M_PI * cutoff_hz / fs;
    const double cos_w0 = cos(w0);
    const double sin_w0 = sin(w0);
    const double inv_sqrt2 = 0.70710678118654752440;
    const double alpha = sin_w0 * 0.5 / inv_sqrt2;
    const double a0 = 1.0 + alpha;
    const double one_plus_cos = 1.0 + cos_w0;

    biquad->b0 = (one_plus_cos * 0.5) / a0;
    biquad->b1 = (-one_plus_cos) / a0;
    biquad->b2 = biquad->b0;
    biquad->a1 = (-2.0 * cos_w0) / a0;
    biquad->a2 = (1.0 - alpha) / a0;
    biquad->z1 = 0.0;
    biquad->z2 = 0.0;
}

static inline float singee_rt_biquad_process(SingeeRTBiquad *biquad, float input) {
    const double x = isfinite(input) ? (double)input : 0.0;
    const double y = biquad->b0 * x + biquad->z1;
    biquad->z1 = biquad->b1 * x - biquad->a1 * y + biquad->z2;
    biquad->z2 = biquad->b2 * x - biquad->a2 * y;
    return singee_rt_undenormal((float)y);
}

static inline float singee_rt_comb_process(SingeeRTComb *comb, float input) {
    const uint32_t idx = comb->index;
    const float output = comb->buf[idx];
    const float damp_inv = 1.0f - kReverbDamp;
    comb->filter_store = singee_rt_undenormal(output * damp_inv + comb->filter_store * kReverbDamp);
    comb->buf[idx] = singee_rt_undenormal(input + comb->filter_store * kReverbFeedback);
    uint32_t next_idx = idx + 1u;
    if (next_idx >= comb->length) {
        next_idx = 0u;
    }
    comb->index = next_idx;
    return output;
}

static inline float singee_rt_allpass_process(SingeeRTAllpass *ap, float input) {
    const uint32_t idx = ap->index;
    const float bufout = ap->buf[idx];
    const float output = bufout - input;
    ap->buf[idx] = singee_rt_undenormal(input + bufout * kReverbAllpassFeedback);
    uint32_t next_idx = idx + 1u;
    if (next_idx >= ap->length) {
        next_idx = 0u;
    }
    ap->index = next_idx;
    return output;
}

static void singee_rt_dsp_init_buffers(SingeeRTMonitorDsp *dsp, float sample_rate) {
    memset(dsp, 0, sizeof(*dsp));
    singee_rt_biquad_init_hpf(&dsp->vocal_hpf, (double)sample_rate, 80.0);
    for (uint32_t i = 0u; i < SINGEE_RT_NUM_COMBS; ++i) {
        dsp->combs_l[i].length = kCombLengthsL[i];
        dsp->combs_r[i].length = kCombLengthsR[i];
    }
    for (uint32_t i = 0u; i < SINGEE_RT_NUM_ALLPASS; ++i) {
        dsp->allpass_l[i].length = kAllpassLengthsL[i];
        dsp->allpass_r[i].length = kAllpassLengthsR[i];
    }
    dsp->current_fade_gain = 1.0f;
}

// --- Size & alignment helpers ---

size_t singee_rt_ring_size(void) {
    return sizeof(SingeeRTSpscRing);
}

size_t singee_rt_context_size(void) {
    return sizeof(SingeeRTContext);
}

size_t singee_rt_context_alignment(void) {
    return alignof(SingeeRTContext);
}

// --- SPSC ring buffer ---

bool singee_rt_ring_init(
    SingeeRTSpscRing *ring,
    float *storage,
    uint32_t capacity_pow2
) {
    if (!ring || !storage || capacity_pow2 == 0u) {
        return false;
    }
    if ((capacity_pow2 & (capacity_pow2 - 1u)) != 0u) {
        return false;
    }
    ring->storage = storage;
    ring->mask = capacity_pow2 - 1u;
    atomic_init(&ring->head, 0u);
    atomic_init(&ring->tail, 0u);
    atomic_init(&ring->dropped_samples, 0u);
    return true;
}

void singee_rt_ring_reset(SingeeRTSpscRing *ring) {
    if (!ring) {
        return;
    }
    atomic_store_explicit(&ring->head, 0u, memory_order_relaxed);
    atomic_store_explicit(&ring->tail, 0u, memory_order_relaxed);
    atomic_store_explicit(&ring->dropped_samples, 0u, memory_order_relaxed);
}

uint32_t singee_rt_ring_push(
    SingeeRTSpscRing *ring,
    const float *src,
    uint32_t count
) {
    if (!ring || !ring->storage || !src || count == 0u) {
        return 0u;
    }
    const uint32_t capacity = ring->mask + 1u;
    const uint32_t head = atomic_load_explicit(&ring->head, memory_order_relaxed);
    const uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_acquire);
    const uint32_t used = head - tail;
    const uint32_t writable = (used <= capacity) ? (capacity - used) : 0u;
    const uint32_t to_write = (count < writable) ? count : writable;

    if (to_write > 0u) {
        const uint32_t index = head & ring->mask;
        const uint32_t first = capacity - index;
        if (to_write <= first) {
            memcpy(ring->storage + index, src, (size_t)to_write * sizeof(float));
        } else {
            memcpy(ring->storage + index, src, (size_t)first * sizeof(float));
            memcpy(ring->storage, src + first, (size_t)(to_write - first) * sizeof(float));
        }
        atomic_store_explicit(&ring->head, head + to_write, memory_order_release);
    }

    if (to_write < count) {
        atomic_fetch_add_explicit(
            &ring->dropped_samples,
            (uint64_t)(count - to_write),
            memory_order_relaxed
        );
    }
    return to_write;
}

uint32_t singee_rt_ring_pop(
    SingeeRTSpscRing *ring,
    float *dst,
    uint32_t count
) {
    if (!ring || !ring->storage || !dst || count == 0u) {
        return 0u;
    }
    const uint32_t capacity = ring->mask + 1u;
    const uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_relaxed);
    const uint32_t head = atomic_load_explicit(&ring->head, memory_order_acquire);
    const uint32_t available = head - tail;
    const uint32_t to_read = (count < available) ? count : available;

    if (to_read > 0u) {
        const uint32_t index = tail & ring->mask;
        const uint32_t first = capacity - index;
        if (to_read <= first) {
            memcpy(dst, ring->storage + index, (size_t)to_read * sizeof(float));
        } else {
            memcpy(dst, ring->storage + index, (size_t)first * sizeof(float));
            memcpy(dst + first, ring->storage, (size_t)(to_read - first) * sizeof(float));
        }
        atomic_store_explicit(&ring->tail, tail + to_read, memory_order_release);
    }
    return to_read;
}

uint32_t singee_rt_ring_discard(SingeeRTSpscRing *ring, uint32_t count) {
    if (!ring || count == 0u) {
        return 0u;
    }
    const uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_relaxed);
    const uint32_t head = atomic_load_explicit(&ring->head, memory_order_acquire);
    const uint32_t available = head - tail;
    const uint32_t to_drop = (count < available) ? count : available;
    if (to_drop > 0u) {
        atomic_store_explicit(&ring->tail, tail + to_drop, memory_order_release);
    }
    return to_drop;
}

uint32_t singee_rt_ring_available_read(SingeeRTSpscRing *ring) {
    if (!ring) {
        return 0u;
    }
    const uint32_t head = atomic_load_explicit(&ring->head, memory_order_acquire);
    const uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_acquire);
    return head - tail;
}

uint64_t singee_rt_ring_dropped(SingeeRTSpscRing *ring) {
    if (!ring) {
        return 0u;
    }
    return atomic_load_explicit(&ring->dropped_samples, memory_order_relaxed);
}

static inline uint32_t singee_rt_ring_writable(SingeeRTSpscRing *ring) {
    const uint32_t capacity = ring->mask + 1u;
    const uint32_t head = atomic_load_explicit(&ring->head, memory_order_relaxed);
    const uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_acquire);
    const uint32_t used = head - tail;
    return (used <= capacity) ? (capacity - used) : 0u;
}

// --- SPSC chunk metadata ring buffer ---

bool singee_rt_meta_ring_init(
    SingeeRTChunkMetaRing *ring,
    SingeeRTChunkMeta *storage,
    uint32_t capacity_pow2
) {
    if (!ring || !storage || capacity_pow2 == 0u) {
        return false;
    }
    if ((capacity_pow2 & (capacity_pow2 - 1u)) != 0u) {
        return false;
    }
    ring->storage = storage;
    ring->mask = capacity_pow2 - 1u;
    atomic_init(&ring->head, 0u);
    atomic_init(&ring->tail, 0u);
    atomic_init(&ring->dropped_chunks, 0u);
    return true;
}

void singee_rt_meta_ring_reset(SingeeRTChunkMetaRing *ring) {
    if (!ring) {
        return;
    }
    atomic_store_explicit(&ring->head, 0u, memory_order_relaxed);
    atomic_store_explicit(&ring->tail, 0u, memory_order_relaxed);
    atomic_store_explicit(&ring->dropped_chunks, 0u, memory_order_relaxed);
}

static inline bool singee_rt_meta_ring_has_space(SingeeRTChunkMetaRing *ring) {
    if (!ring || !ring->storage) {
        return false;
    }
    const uint32_t capacity = ring->mask + 1u;
    const uint32_t head = atomic_load_explicit(&ring->head, memory_order_relaxed);
    const uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_acquire);
    return (head - tail) < capacity;
}

bool singee_rt_meta_ring_push(SingeeRTChunkMetaRing *ring, SingeeRTChunkMeta meta) {
    if (!ring || !ring->storage) {
        return false;
    }
    const uint32_t capacity = ring->mask + 1u;
    const uint32_t head = atomic_load_explicit(&ring->head, memory_order_relaxed);
    const uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_acquire);
    if ((head - tail) >= capacity) {
        atomic_fetch_add_explicit(&ring->dropped_chunks, 1u, memory_order_relaxed);
        return false;
    }
    ring->storage[head & ring->mask] = meta;
    atomic_store_explicit(&ring->head, head + 1u, memory_order_release);
    return true;
}

bool singee_rt_meta_ring_pop(SingeeRTChunkMetaRing *ring, SingeeRTChunkMeta *out_meta) {
    if (!ring || !ring->storage || !out_meta) {
        return false;
    }
    const uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_relaxed);
    const uint32_t head = atomic_load_explicit(&ring->head, memory_order_acquire);
    if (head == tail) {
        return false;
    }
    *out_meta = ring->storage[tail & ring->mask];
    atomic_store_explicit(&ring->tail, tail + 1u, memory_order_release);
    return true;
}

// Producer-only helper keeping PCM and metadata rings strictly in lockstep
// and ensuring interleaved multi-channel frames are never split mid-frame.
static uint32_t singee_rt_push_capture_chunk(
    SingeeRTSpscRing *pcm_ring,
    SingeeRTChunkMetaRing *meta_ring,
    const float *src,
    uint32_t num_frames,
    uint32_t channels,
    uint64_t host_time
) {
    if (num_frames == 0u || channels == 0u || !pcm_ring || !pcm_ring->storage || !src) {
        return 0u;
    }
    const uint32_t requested_samples = num_frames * channels;
    const bool track_meta = (meta_ring != NULL && meta_ring->storage != NULL);
    if (track_meta && !singee_rt_meta_ring_has_space(meta_ring)) {
        atomic_fetch_add_explicit(&meta_ring->dropped_chunks, 1u, memory_order_relaxed);
        atomic_fetch_add_explicit(
            &pcm_ring->dropped_samples,
            (uint64_t)requested_samples,
            memory_order_relaxed
        );
        return 0u;
    }

    uint32_t samples_to_push = requested_samples;
    if (channels > 1u) {
        const uint32_t writable = singee_rt_ring_writable(pcm_ring);
        const uint32_t aligned_writable = (writable / channels) * channels;
        if (samples_to_push > aligned_writable) {
            atomic_fetch_add_explicit(
                &pcm_ring->dropped_samples,
                (uint64_t)(samples_to_push - aligned_writable),
                memory_order_relaxed
            );
            samples_to_push = aligned_writable;
        }
    }
    if (samples_to_push == 0u) {
        return 0u;
    }

    const uint32_t written_samples = singee_rt_ring_push(pcm_ring, src, samples_to_push);
    const uint32_t written_frames = written_samples / channels;
    if (track_meta && written_frames > 0u) {
        const SingeeRTChunkMeta meta = {
            .host_time = host_time,
            .frames = written_frames,
            .reserved = 0u,
        };
        (void)singee_rt_meta_ring_push(meta_ring, meta);
    }
    return written_frames;
}

static uint32_t singee_rt_push_capture_frames(
    SingeeRTSpscRing *pcm_ring,
    SingeeRTChunkMetaRing *meta_ring,
    const float *src,
    uint32_t num_frames,
    uint32_t channels,
    uint64_t host_time
) {
    uint32_t total_written = 0u;
    uint32_t offset = 0u;
    while (offset < num_frames) {
        const uint32_t rem = num_frames - offset;
        const uint32_t chunk = (rem <= SINGEE_RT_MAX_FRAMES) ? rem : SINGEE_RT_MAX_FRAMES;
        const uint32_t written = singee_rt_push_capture_chunk(
            pcm_ring,
            meta_ring,
            src + ((size_t)offset * (size_t)channels),
            chunk,
            channels,
            (offset == 0u) ? host_time : 0u
        );
        total_written += written;
        if (written < chunk) {
            const uint32_t tail_frames = num_frames - (offset + chunk);
            if (tail_frames > 0u) {
                atomic_fetch_add_explicit(
                    &pcm_ring->dropped_samples,
                    (uint64_t)tail_frames * (uint64_t)channels,
                    memory_order_relaxed
                );
            }
            break;
        }
        offset += chunk;
    }
    return total_written;
}

// --- Context lifecycle & control ---

bool singee_rt_ctx_init(
    SingeeRTContext *ctx,
    float sample_rate,
    float *vocal_capture_storage,
    uint32_t vocal_capture_capacity_pow2,
    float *bgm_capture_storage,
    uint32_t bgm_capture_capacity_pow2,
    float *bgm_monitor_storage,
    uint32_t bgm_monitor_capacity_pow2,
    float *mic_to_out_storage,
    uint32_t mic_to_out_capacity_pow2
) {
    if (!ctx) {
        return false;
    }
    // Stereo rings must have capacity >= 2 so interleaved frame boundaries stay aligned.
    if (bgm_capture_capacity_pow2 < 2u || bgm_monitor_capacity_pow2 < 2u) {
        return false;
    }
    memset(ctx, 0, sizeof(*ctx));

    if (!singee_rt_ring_init(&ctx->vocal_capture, vocal_capture_storage, vocal_capture_capacity_pow2) ||
        !singee_rt_ring_init(&ctx->bgm_capture, bgm_capture_storage, bgm_capture_capacity_pow2) ||
        !singee_rt_ring_init(&ctx->bgm_monitor, bgm_monitor_storage, bgm_monitor_capacity_pow2) ||
        !singee_rt_ring_init(&ctx->mic_to_out, mic_to_out_storage, mic_to_out_capacity_pow2)) {
        return false;
    }

    singee_rt_dsp_init_buffers(&ctx->dsp, sample_rate);

    atomic_init(&ctx->vocal_meta.head, 0u);
    atomic_init(&ctx->vocal_meta.tail, 0u);
    atomic_init(&ctx->vocal_meta.dropped_chunks, 0u);
    atomic_init(&ctx->bgm_meta.head, 0u);
    atomic_init(&ctx->bgm_meta.tail, 0u);
    atomic_init(&ctx->bgm_meta.dropped_chunks, 0u);

    atomic_init(&ctx->file_bgm_samples_addr, 0u);
    atomic_init(&ctx->file_bgm_total_frames, 0u);
    atomic_init(&ctx->file_bgm_cursor_frame, 0u);
    atomic_init(&ctx->file_playback_active, 0u);

#if TARGET_OS_OSX
    atomic_init(&ctx->input_unit_addr, 0u);
    atomic_init(&ctx->output_unit_addr, 0u);
    atomic_init(&ctx->tap_unit_addr, 0u);
#elif TARGET_OS_IOS
    atomic_init(&ctx->remote_io_unit_addr, 0u);
#endif

    atomic_init(&ctx->monitor_enabled, 0u);
    atomic_init(&ctx->reverb_enabled, 0u);
    atomic_init(&ctx->managed_mix_active, 0u);
    atomic_init(&ctx->recording_active, 0u);
    atomic_init(&ctx->transport_flags, 0u);
    atomic_init(&ctx->emergency_muted, 0u);
    atomic_init(&ctx->fade_gain_target_bits, singee_rt_float_to_bits(1.0f));
    atomic_init(&ctx->vocal_monitor_gain_bits, singee_rt_float_to_bits(1.0f));
    atomic_init(&ctx->bgm_monitor_gain_bits, singee_rt_float_to_bits(1.0f));
    atomic_init(&ctx->reverb_wet_bits, singee_rt_float_to_bits(0.2f));

    atomic_init(&ctx->vocal_peak_bits, 0u);
    atomic_init(&ctx->vocal_rms_bits, 0u);
    atomic_init(&ctx->vocal_clipped, 0u);
    atomic_init(&ctx->bgm_peak_bits, 0u);
    atomic_init(&ctx->bgm_rms_bits, 0u);
    atomic_init(&ctx->feedback_trip_count, 0u);
    atomic_init(&ctx->bgm_silent_frames_consecutive, 0u);

    atomic_init(&ctx->first_vocal_host_time, 0u);
    atomic_init(&ctx->first_bgm_host_time, 0u);
    atomic_init(&ctx->recorded_vocal_frames, 0u);
    atomic_init(&ctx->recorded_bgm_frames, 0u);

    atomic_init(&ctx->input_cb_in_flight, 0u);
    atomic_init(&ctx->tap_cb_in_flight, 0u);
    atomic_init(&ctx->output_cb_in_flight, 0u);
    return true;
}

bool singee_rt_ctx_attach_meta_rings(
    SingeeRTContext *ctx,
    SingeeRTChunkMeta *vocal_meta_storage,
    SingeeRTChunkMeta *bgm_meta_storage,
    uint32_t capacity_pow2
) {
    if (!ctx || !vocal_meta_storage || !bgm_meta_storage || capacity_pow2 == 0u ||
        (capacity_pow2 & (capacity_pow2 - 1u)) != 0u) {
        return false;
    }
    (void)singee_rt_meta_ring_init(&ctx->vocal_meta, vocal_meta_storage, capacity_pow2);
    (void)singee_rt_meta_ring_init(&ctx->bgm_meta, bgm_meta_storage, capacity_pow2);
    return true;
}

void singee_rt_ctx_reset_dsp(SingeeRTContext *ctx) {
    if (!ctx) {
        return;
    }
    const SingeeRTBiquad saved_hpf = ctx->dsp.vocal_hpf;
    memset(&ctx->dsp, 0, sizeof(ctx->dsp));
    ctx->dsp.vocal_hpf = saved_hpf;
    ctx->dsp.vocal_hpf.z1 = 0.0;
    ctx->dsp.vocal_hpf.z2 = 0.0;
    for (uint32_t i = 0u; i < SINGEE_RT_NUM_COMBS; ++i) {
        ctx->dsp.combs_l[i].length = kCombLengthsL[i];
        ctx->dsp.combs_r[i].length = kCombLengthsR[i];
    }
    for (uint32_t i = 0u; i < SINGEE_RT_NUM_ALLPASS; ++i) {
        ctx->dsp.allpass_l[i].length = kAllpassLengthsL[i];
        ctx->dsp.allpass_r[i].length = kAllpassLengthsR[i];
    }
    ctx->dsp.current_fade_gain = singee_rt_bits_to_float(
        atomic_load_explicit(&ctx->fade_gain_target_bits, memory_order_relaxed)
    );
}

void singee_rt_ctx_reset_recording_state(SingeeRTContext *ctx) {
    if (!ctx) {
        return;
    }
    singee_rt_ring_reset(&ctx->vocal_capture);
    singee_rt_ring_reset(&ctx->bgm_capture);
    singee_rt_meta_ring_reset(&ctx->vocal_meta);
    singee_rt_meta_ring_reset(&ctx->bgm_meta);
    atomic_store_explicit(&ctx->first_vocal_host_time, 0u, memory_order_relaxed);
    atomic_store_explicit(&ctx->first_bgm_host_time, 0u, memory_order_relaxed);
    atomic_store_explicit(&ctx->recorded_vocal_frames, 0u, memory_order_relaxed);
    atomic_store_explicit(&ctx->recorded_bgm_frames, 0u, memory_order_relaxed);
}

void singee_rt_ctx_reset_monitor_rings(SingeeRTContext *ctx) {
    if (!ctx) {
        return;
    }
    singee_rt_ring_reset(&ctx->mic_to_out);
    singee_rt_ring_reset(&ctx->bgm_monitor);
    atomic_store_explicit(&ctx->bgm_silent_frames_consecutive, 0u, memory_order_relaxed);
}

void singee_rt_ctx_reset_tap_state(SingeeRTContext *ctx) {
    if (!ctx) {
        return;
    }
    singee_rt_ring_reset(&ctx->bgm_monitor);
    atomic_store_explicit(&ctx->bgm_silent_frames_consecutive, 0u, memory_order_relaxed);
    atomic_store_explicit(&ctx->bgm_peak_bits, 0u, memory_order_relaxed);
    atomic_store_explicit(&ctx->bgm_rms_bits, 0u, memory_order_relaxed);
}

void singee_rt_ctx_snap_gains(SingeeRTContext *ctx) {
    if (!ctx) {
        return;
    }
    const bool mon_on = atomic_load_explicit(&ctx->monitor_enabled, memory_order_relaxed) != 0u;
    const bool rev_on = atomic_load_explicit(&ctx->reverb_enabled, memory_order_relaxed) != 0u;
    const uint32_t tflags = atomic_load_explicit(&ctx->transport_flags, memory_order_relaxed);
    const bool bgm_on =
        atomic_load_explicit(&ctx->managed_mix_active, memory_order_relaxed) != 0u ||
        (tflags & SINGEE_RT_TRANSPORT_FILE_PLAYBACK) != 0u;

    ctx->dsp.current_vocal_gain = mon_on
        ? singee_rt_bits_to_float(atomic_load_explicit(&ctx->vocal_monitor_gain_bits, memory_order_relaxed))
        : 0.0f;
    ctx->dsp.current_reverb_wet = rev_on
        ? singee_rt_bits_to_float(atomic_load_explicit(&ctx->reverb_wet_bits, memory_order_relaxed))
        : 0.0f;
    ctx->dsp.current_bgm_gain = bgm_on
        ? singee_rt_bits_to_float(atomic_load_explicit(&ctx->bgm_monitor_gain_bits, memory_order_relaxed))
        : 0.0f;
    ctx->dsp.current_fade_gain = singee_rt_bits_to_float(
        atomic_load_explicit(&ctx->fade_gain_target_bits, memory_order_relaxed)
    );
}

void singee_rt_ctx_set_monitor_enabled(SingeeRTContext *ctx, bool enabled) {
    if (!ctx) {
        return;
    }
    atomic_store_explicit(&ctx->monitor_enabled, enabled ? 1u : 0u, memory_order_release);
}

void singee_rt_ctx_set_reverb_enabled(SingeeRTContext *ctx, bool enabled) {
    if (!ctx) {
        return;
    }
    atomic_store_explicit(&ctx->reverb_enabled, enabled ? 1u : 0u, memory_order_release);
}

void singee_rt_ctx_set_managed_mix_active(SingeeRTContext *ctx, bool active) {
    if (!ctx) {
        return;
    }
    atomic_store_explicit(&ctx->managed_mix_active, active ? 1u : 0u, memory_order_release);
}

void singee_rt_ctx_set_recording_active(SingeeRTContext *ctx, bool active) {
    if (!ctx) {
        return;
    }
    if (active) {
        atomic_store_explicit(&ctx->recording_active, 1u, memory_order_relaxed);
        (void)atomic_fetch_or_explicit(
            &ctx->transport_flags,
            SINGEE_RT_TRANSPORT_RECORDING,
            memory_order_release
        );
    } else {
        (void)atomic_fetch_and_explicit(
            &ctx->transport_flags,
            ~SINGEE_RT_TRANSPORT_RECORDING,
            memory_order_seq_cst
        );
        atomic_store_explicit(&ctx->recording_active, 0u, memory_order_relaxed);
    }
}

void singee_rt_ctx_set_emergency_muted(SingeeRTContext *ctx, bool muted) {
    if (!ctx) {
        return;
    }
    atomic_store_explicit(&ctx->emergency_muted, muted ? 1u : 0u, memory_order_release);
}

bool singee_rt_ctx_is_emergency_muted(SingeeRTContext *ctx) {
    if (!ctx) {
        return false;
    }
    return atomic_load_explicit(&ctx->emergency_muted, memory_order_acquire) != 0u;
}

void singee_rt_ctx_set_fade_gain_target(SingeeRTContext *ctx, float gain) {
    if (!ctx) {
        return;
    }
    const float clamped = singee_rt_sanitize_clamp(gain, 0.0f, 1.0f);
    atomic_store_explicit(&ctx->fade_gain_target_bits, singee_rt_float_to_bits(clamped), memory_order_release);
}

void singee_rt_ctx_set_vocal_monitor_gain(SingeeRTContext *ctx, float gain) {
    if (!ctx) {
        return;
    }
    const float clamped = singee_rt_sanitize_clamp(gain, 0.0f, 4.0f);
    atomic_store_explicit(&ctx->vocal_monitor_gain_bits, singee_rt_float_to_bits(clamped), memory_order_release);
}

void singee_rt_ctx_set_bgm_monitor_gain(SingeeRTContext *ctx, float gain) {
    if (!ctx) {
        return;
    }
    const float clamped = singee_rt_sanitize_clamp(gain, 0.0f, 4.0f);
    atomic_store_explicit(&ctx->bgm_monitor_gain_bits, singee_rt_float_to_bits(clamped), memory_order_release);
}

void singee_rt_ctx_set_reverb_wet(SingeeRTContext *ctx, float wet) {
    if (!ctx) {
        return;
    }
    const float clamped = singee_rt_sanitize_clamp(wet, 0.0f, 1.0f);
    atomic_store_explicit(&ctx->reverb_wet_bits, singee_rt_float_to_bits(clamped), memory_order_release);
}

void singee_rt_ctx_set_file_bgm(
    SingeeRTContext *ctx,
    const float *samples,
    uint64_t total_frames
) {
    if (!ctx) {
        return;
    }
    atomic_store_explicit(&ctx->file_bgm_samples_addr, (uintptr_t)samples, memory_order_release);
    atomic_store_explicit(&ctx->file_bgm_cursor_frame, 0u, memory_order_relaxed);
    atomic_store_explicit(&ctx->file_bgm_total_frames, (samples != NULL) ? total_frames : 0u, memory_order_release);
}

void singee_rt_ctx_set_file_playback_active(
    SingeeRTContext *ctx,
    bool active,
    uint64_t start_frame
) {
    if (!ctx) {
        return;
    }
    if (active) {
        const uint64_t total = atomic_load_explicit(&ctx->file_bgm_total_frames, memory_order_acquire);
        const uintptr_t samples_addr = atomic_load_explicit(&ctx->file_bgm_samples_addr, memory_order_acquire);
        const uint64_t clamped_start = (start_frame < total) ? start_frame : total;
        atomic_store_explicit(&ctx->file_bgm_cursor_frame, clamped_start, memory_order_relaxed);
        const bool can_play = (total > 0u && samples_addr != 0u);
        atomic_store_explicit(&ctx->file_playback_active, can_play ? 1u : 0u, memory_order_relaxed);
        if (can_play) {
            (void)atomic_fetch_or_explicit(
                &ctx->transport_flags,
                SINGEE_RT_TRANSPORT_FILE_PLAYBACK,
                memory_order_release
            );
        } else {
            (void)atomic_fetch_and_explicit(
                &ctx->transport_flags,
                ~SINGEE_RT_TRANSPORT_FILE_PLAYBACK,
                memory_order_release
            );
        }
    } else {
        (void)atomic_fetch_and_explicit(
            &ctx->transport_flags,
            ~SINGEE_RT_TRANSPORT_FILE_PLAYBACK,
            memory_order_seq_cst
        );
        atomic_store_explicit(&ctx->file_playback_active, 0u, memory_order_relaxed);
    }
}

void singee_rt_ctx_begin_recording(
    SingeeRTContext *ctx,
    bool start_file_playback,
    uint64_t file_start_frame
) {
    if (!ctx) {
        return;
    }
    uint32_t enable_mask = SINGEE_RT_TRANSPORT_RECORDING;
    if (start_file_playback) {
        const uint64_t total = atomic_load_explicit(&ctx->file_bgm_total_frames, memory_order_acquire);
        const uintptr_t samples_addr = atomic_load_explicit(&ctx->file_bgm_samples_addr, memory_order_acquire);
        const uint64_t clamped_start = (file_start_frame < total) ? file_start_frame : total;
        atomic_store_explicit(&ctx->file_bgm_cursor_frame, clamped_start, memory_order_relaxed);
        if (total > 0u && samples_addr != 0u) {
            enable_mask |= SINGEE_RT_TRANSPORT_FILE_PLAYBACK;
            atomic_store_explicit(&ctx->file_playback_active, 1u, memory_order_relaxed);
        }
    }
    atomic_store_explicit(&ctx->recording_active, 1u, memory_order_relaxed);
    (void)atomic_fetch_or_explicit(&ctx->transport_flags, enable_mask, memory_order_release);
}

void singee_rt_ctx_end_recording(
    SingeeRTContext *ctx,
    bool stop_file_playback
) {
    if (!ctx) {
        return;
    }
    const uint32_t clear_mask =
        SINGEE_RT_TRANSPORT_RECORDING | (stop_file_playback ? SINGEE_RT_TRANSPORT_FILE_PLAYBACK : 0u);
    (void)atomic_fetch_and_explicit(&ctx->transport_flags, ~clear_mask, memory_order_seq_cst);
    atomic_store_explicit(&ctx->recording_active, 0u, memory_order_relaxed);
    if (stop_file_playback) {
        atomic_store_explicit(&ctx->file_playback_active, 0u, memory_order_relaxed);
    }
}

void singee_rt_ctx_read_and_reset_meters(
    SingeeRTContext *ctx,
    SingeeRTMeterSnapshot *out_snapshot
) {
    if (!out_snapshot) {
        return;
    }
    memset(out_snapshot, 0, sizeof(*out_snapshot));
    if (!ctx) {
        return;
    }
    const uint32_t v_peak_bits = atomic_exchange_explicit(&ctx->vocal_peak_bits, 0u, memory_order_relaxed);
    const uint32_t v_rms_bits = atomic_load_explicit(&ctx->vocal_rms_bits, memory_order_relaxed);
    const uint32_t b_peak_bits = atomic_exchange_explicit(&ctx->bgm_peak_bits, 0u, memory_order_relaxed);
    const uint32_t b_rms_bits = atomic_load_explicit(&ctx->bgm_rms_bits, memory_order_relaxed);

    out_snapshot->vocal_peak = singee_rt_bits_to_float(v_peak_bits);
    out_snapshot->vocal_rms = singee_rt_bits_to_float(v_rms_bits);
    out_snapshot->bgm_peak = singee_rt_bits_to_float(b_peak_bits);
    out_snapshot->bgm_rms = singee_rt_bits_to_float(b_rms_bits);
    out_snapshot->vocal_clipped = atomic_exchange_explicit(&ctx->vocal_clipped, 0u, memory_order_relaxed);
    out_snapshot->feedback_trip_count = atomic_load_explicit(&ctx->feedback_trip_count, memory_order_relaxed);
    out_snapshot->emergency_muted = atomic_load_explicit(&ctx->emergency_muted, memory_order_acquire);
    out_snapshot->bgm_silent_frames_consecutive = atomic_load_explicit(&ctx->bgm_silent_frames_consecutive, memory_order_relaxed);
    out_snapshot->vocal_dropped_samples = singee_rt_ring_dropped(&ctx->vocal_capture);
    out_snapshot->bgm_dropped_samples = singee_rt_ring_dropped(&ctx->bgm_capture);
    out_snapshot->recorded_vocal_frames = atomic_load_explicit(&ctx->recorded_vocal_frames, memory_order_relaxed);
    out_snapshot->recorded_bgm_frames = atomic_load_explicit(&ctx->recorded_bgm_frames, memory_order_relaxed);
}

uint64_t singee_rt_ctx_first_vocal_host_time(SingeeRTContext *ctx) {
    return ctx ? atomic_load_explicit(&ctx->first_vocal_host_time, memory_order_acquire) : 0u;
}

uint64_t singee_rt_ctx_first_bgm_host_time(SingeeRTContext *ctx) {
    return ctx ? atomic_load_explicit(&ctx->first_bgm_host_time, memory_order_acquire) : 0u;
}

uint64_t singee_rt_ctx_recorded_vocal_frames(SingeeRTContext *ctx) {
    return ctx ? atomic_load_explicit(&ctx->recorded_vocal_frames, memory_order_acquire) : 0u;
}

uint64_t singee_rt_ctx_recorded_bgm_frames(SingeeRTContext *ctx) {
    return ctx ? atomic_load_explicit(&ctx->recorded_bgm_frames, memory_order_acquire) : 0u;
}

bool singee_rt_ctx_any_capture_cb_in_flight(SingeeRTContext *ctx) {
    if (!ctx) {
        return false;
    }
    atomic_thread_fence(memory_order_seq_cst);
    return atomic_load_explicit(&ctx->input_cb_in_flight, memory_order_acquire) != 0u ||
        atomic_load_explicit(&ctx->tap_cb_in_flight, memory_order_acquire) != 0u ||
        atomic_load_explicit(&ctx->output_cb_in_flight, memory_order_acquire) != 0u;
}

bool singee_rt_ctx_output_cb_in_flight(SingeeRTContext *ctx) {
    if (!ctx) {
        return false;
    }
    atomic_thread_fence(memory_order_seq_cst);
    return atomic_load_explicit(&ctx->output_cb_in_flight, memory_order_acquire) != 0u;
}

uint32_t singee_rt_ctx_pop_vocal_capture(SingeeRTContext *ctx, float *dst, uint32_t count) {
    return ctx ? singee_rt_ring_pop(&ctx->vocal_capture, dst, count) : 0u;
}

uint32_t singee_rt_ctx_pop_bgm_capture(SingeeRTContext *ctx, float *dst, uint32_t count) {
    return ctx ? singee_rt_ring_pop(&ctx->bgm_capture, dst, count) : 0u;
}

static uint32_t singee_rt_pop_capture_chunk(
    SingeeRTSpscRing *pcm_ring,
    SingeeRTChunkMetaRing *meta_ring,
    float *dst,
    uint32_t max_frames,
    uint32_t channels,
    uint64_t *out_host_time
) {
    if (out_host_time) {
        *out_host_time = 0u;
    }
    if (!pcm_ring || !meta_ring || !dst || max_frames == 0u || channels == 0u) {
        return 0u;
    }
    SingeeRTChunkMeta meta = { 0u, 0u, 0u };
    if (!singee_rt_meta_ring_pop(meta_ring, &meta)) {
        return 0u;
    }
    if (meta.frames > max_frames) {
        const uint32_t samples_to_read = max_frames * channels;
        const uint32_t samples_read = singee_rt_ring_pop(pcm_ring, dst, samples_to_read);
        const uint32_t excess_samples = (meta.frames - max_frames) * channels;
        const uint32_t discarded = singee_rt_ring_discard(pcm_ring, excess_samples);
        if (discarded > 0u) {
            atomic_fetch_add_explicit(
                &pcm_ring->dropped_samples,
                (uint64_t)discarded,
                memory_order_relaxed
            );
        }
        if (out_host_time) {
            *out_host_time = meta.host_time;
        }
        return samples_read / channels;
    }
    const uint32_t samples_needed = meta.frames * channels;
    const uint32_t samples_read = singee_rt_ring_pop(pcm_ring, dst, samples_needed);
    if (out_host_time) {
        *out_host_time = meta.host_time;
    }
    return samples_read / channels;
}

uint32_t singee_rt_ctx_pop_vocal_chunk(
    SingeeRTContext *ctx,
    float *dst_mono,
    uint32_t max_frames,
    uint64_t *out_host_time
) {
    if (!ctx) {
        if (out_host_time) {
            *out_host_time = 0u;
        }
        return 0u;
    }
    return singee_rt_pop_capture_chunk(
        &ctx->vocal_capture,
        &ctx->vocal_meta,
        dst_mono,
        max_frames,
        1u,
        out_host_time
    );
}

uint32_t singee_rt_ctx_pop_bgm_chunk(
    SingeeRTContext *ctx,
    float *dst_interleaved,
    uint32_t max_frames,
    uint64_t *out_host_time
) {
    if (!ctx) {
        if (out_host_time) {
            *out_host_time = 0u;
        }
        return 0u;
    }
    return singee_rt_pop_capture_chunk(
        &ctx->bgm_capture,
        &ctx->bgm_meta,
        dst_interleaved,
        max_frames,
        2u,
        out_host_time
    );
}

uint32_t singee_rt_ctx_push_mic_to_out(SingeeRTContext *ctx, const float *src, uint32_t count) {
    return ctx ? singee_rt_ring_push(&ctx->mic_to_out, src, count) : 0u;
}

uint32_t singee_rt_ctx_push_bgm_monitor(SingeeRTContext *ctx, const float *src, uint32_t count) {
    return ctx ? singee_rt_ring_push(&ctx->bgm_monitor, src, count) : 0u;
}

// --- Pure RT processing blocks ---

void singee_rt_process_input_block(
    SingeeRTContext *ctx,
    const float *mono_in,
    uint32_t num_frames,
    uint64_t host_time
) {
    if (!ctx || !mono_in || num_frames == 0u) {
        return;
    }
    // Always route raw dry mono vocal to monitor ring and capture ring (never HPF/reverb!).
    (void)singee_rt_ring_push(&ctx->mic_to_out, mono_in, num_frames);

    const uint32_t tflags = atomic_load_explicit(&ctx->transport_flags, memory_order_acquire);
    if ((tflags & SINGEE_RT_TRANSPORT_RECORDING) != 0u) {
        const uint32_t written_frames = singee_rt_push_capture_frames(
            &ctx->vocal_capture,
            &ctx->vocal_meta,
            mono_in,
            num_frames,
            1u,
            host_time
        );
        if (written_frames > 0u) {
            singee_rt_record_first_host_time(&ctx->first_vocal_host_time, host_time);
            atomic_fetch_add_explicit(
                &ctx->recorded_vocal_frames,
                (uint64_t)written_frames,
                memory_order_relaxed
            );
        }
    }

    float peak = 0.0f;
    double sum_sq = 0.0;
    for (uint32_t i = 0u; i < num_frames; ++i) {
        const float s = mono_in[i];
        const float a = isfinite(s) ? fabsf(s) : 0.0f;
        if (a > peak) {
            peak = a;
        }
        sum_sq += (double)a * (double)a;
    }
    const float rms = (float)sqrt(sum_sq / (double)num_frames);
    singee_rt_atomic_update_max_float(&ctx->vocal_peak_bits, peak);
    atomic_store_explicit(&ctx->vocal_rms_bits, singee_rt_float_to_bits(rms), memory_order_relaxed);
    if (peak >= kVocalClipThreshold) {
        atomic_store_explicit(&ctx->vocal_clipped, 1u, memory_order_relaxed);
    }
}

void singee_rt_process_tap_block(
    SingeeRTContext *ctx,
    const float *interleaved_in,
    uint32_t num_frames,
    uint64_t host_time
) {
    if (!ctx || !interleaved_in || num_frames == 0u) {
        return;
    }
    const uint32_t total_samples = num_frames * 2u;

    const uint32_t tflags = atomic_load_explicit(&ctx->transport_flags, memory_order_acquire);
    if ((tflags & SINGEE_RT_TRANSPORT_RECORDING) != 0u) {
        const uint32_t written_frames = singee_rt_push_capture_frames(
            &ctx->bgm_capture,
            &ctx->bgm_meta,
            interleaved_in,
            num_frames,
            2u,
            host_time
        );
        if (written_frames > 0u) {
            singee_rt_record_first_host_time(&ctx->first_bgm_host_time, host_time);
            atomic_fetch_add_explicit(
                &ctx->recorded_bgm_frames,
                (uint64_t)written_frames,
                memory_order_relaxed
            );
        }
    }

    if (atomic_load_explicit(&ctx->managed_mix_active, memory_order_acquire) != 0u) {
        (void)singee_rt_ring_push(&ctx->bgm_monitor, interleaved_in, total_samples);
    }

    float peak = 0.0f;
    double sum_sq = 0.0;
    uint64_t silent_run = atomic_load_explicit(&ctx->bgm_silent_frames_consecutive, memory_order_relaxed);
    for (uint32_t i = 0u; i < num_frames; ++i) {
        const float l_raw = interleaved_in[i * 2u];
        const float r_raw = interleaved_in[i * 2u + 1u];
        const float l = isfinite(l_raw) ? fabsf(l_raw) : 0.0f;
        const float r = isfinite(r_raw) ? fabsf(r_raw) : 0.0f;
        const float frame_max = (l > r) ? l : r;
        if (frame_max > peak) {
            peak = frame_max;
        }
        sum_sq += (double)l * (double)l + (double)r * (double)r;
        if (frame_max < SINGEE_RT_SILENT_THRESHOLD) {
            if (silent_run < UINT64_MAX) {
                ++silent_run;
            }
        } else {
            silent_run = 0u;
        }
    }
    const float rms = (float)sqrt(sum_sq / (double)total_samples);
    singee_rt_atomic_update_max_float(&ctx->bgm_peak_bits, peak);
    atomic_store_explicit(&ctx->bgm_rms_bits, singee_rt_float_to_bits(rms), memory_order_relaxed);
    atomic_store_explicit(&ctx->bgm_silent_frames_consecutive, silent_run, memory_order_relaxed);
}

static void singee_rt_process_output_chunk(
    SingeeRTContext *ctx,
    float *out_interleaved_stereo,
    uint32_t num_frames,
    uint64_t host_time
) {
    const uint32_t stereo_samples = num_frames * 2u;

    // Trim excess mic queue lag on the consumer thread to keep monitor latency bounded.
    const uint32_t mic_max_keep =
        (num_frames > SINGEE_RT_MIC_MAX_QUEUE_FRAMES) ? num_frames : SINGEE_RT_MIC_MAX_QUEUE_FRAMES;
    const uint32_t mic_avail = singee_rt_ring_available_read(&ctx->mic_to_out);
    if (mic_avail > mic_max_keep) {
        (void)singee_rt_ring_discard(&ctx->mic_to_out, mic_avail - mic_max_keep);
    }
    const uint32_t mic_read = singee_rt_ring_pop(&ctx->mic_to_out, ctx->out_vocal_scratch, num_frames);
    if (mic_read < num_frames) {
        memset(ctx->out_vocal_scratch + mic_read, 0, (size_t)(num_frames - mic_read) * sizeof(float));
    }

    const uint32_t tflags = atomic_load_explicit(&ctx->transport_flags, memory_order_acquire);
    const bool file_active = (tflags & SINGEE_RT_TRANSPORT_FILE_PLAYBACK) != 0u;
    const bool managed_active = atomic_load_explicit(&ctx->managed_mix_active, memory_order_acquire) != 0u;
    const bool recording_active = (tflags & SINGEE_RT_TRANSPORT_RECORDING) != 0u;
    bool bgm_enabled = false;

    if (file_active) {
        bgm_enabled = true;
        const float *samples =
            (const float *)atomic_load_explicit(&ctx->file_bgm_samples_addr, memory_order_acquire);
        const uint64_t total = atomic_load_explicit(&ctx->file_bgm_total_frames, memory_order_acquire);
        const uint64_t cursor = atomic_load_explicit(&ctx->file_bgm_cursor_frame, memory_order_relaxed);
        uint32_t copy_frames = 0u;
        if (samples != NULL && cursor < total) {
            const uint64_t remaining = total - cursor;
            copy_frames = (remaining < (uint64_t)num_frames) ? (uint32_t)remaining : num_frames;
            memcpy(
                ctx->out_bgm_scratch,
                samples + (cursor * 2u),
                (size_t)copy_frames * 2u * sizeof(float)
            );
            const uint64_t updated_cursor = cursor + (uint64_t)copy_frames;
            atomic_store_explicit(&ctx->file_bgm_cursor_frame, updated_cursor, memory_order_relaxed);
            if (updated_cursor >= total) {
                (void)atomic_fetch_and_explicit(
                    &ctx->transport_flags,
                    ~SINGEE_RT_TRANSPORT_FILE_PLAYBACK,
                    memory_order_release
                );
                atomic_store_explicit(&ctx->file_playback_active, 0u, memory_order_relaxed);
            }
        } else {
            (void)atomic_fetch_and_explicit(
                &ctx->transport_flags,
                ~SINGEE_RT_TRANSPORT_FILE_PLAYBACK,
                memory_order_release
            );
            atomic_store_explicit(&ctx->file_playback_active, 0u, memory_order_relaxed);
        }
        if (copy_frames < num_frames) {
            memset(
                ctx->out_bgm_scratch + (copy_frames * 2u),
                0,
                (size_t)(num_frames - copy_frames) * 2u * sizeof(float)
            );
        }
        if (recording_active && copy_frames > 0u) {
            const uint32_t written_frames = singee_rt_push_capture_frames(
                &ctx->bgm_capture,
                &ctx->bgm_meta,
                ctx->out_bgm_scratch,
                copy_frames,
                2u,
                host_time
            );
            if (written_frames > 0u) {
                singee_rt_record_first_host_time(&ctx->first_bgm_host_time, host_time);
                atomic_fetch_add_explicit(
                    &ctx->recorded_bgm_frames,
                    (uint64_t)written_frames,
                    memory_order_relaxed
                );
            }
        }
        float b_peak = 0.0f;
        double b_sum_sq = 0.0;
        for (uint32_t i = 0u; i < stereo_samples; ++i) {
            const float s = ctx->out_bgm_scratch[i];
            const float a = isfinite(s) ? fabsf(s) : 0.0f;
            if (a > b_peak) {
                b_peak = a;
            }
            b_sum_sq += (double)a * (double)a;
        }
        const float b_rms = (float)sqrt(b_sum_sq / (double)stereo_samples);
        singee_rt_atomic_update_max_float(&ctx->bgm_peak_bits, b_peak);
        atomic_store_explicit(&ctx->bgm_rms_bits, singee_rt_float_to_bits(b_rms), memory_order_relaxed);
        atomic_store_explicit(&ctx->bgm_silent_frames_consecutive, 0u, memory_order_relaxed);
    } else if (managed_active) {
        bgm_enabled = true;
        // Trim excess tap monitor queue lag on consumer thread (always even sample count for stereo).
        const uint32_t bgm_max_keep_frames =
            (num_frames > SINGEE_RT_BGM_MAX_QUEUE_FRAMES) ? num_frames : SINGEE_RT_BGM_MAX_QUEUE_FRAMES;
        const uint32_t bgm_max_keep_samples = bgm_max_keep_frames * 2u;
        const uint32_t bgm_avail = singee_rt_ring_available_read(&ctx->bgm_monitor);
        if (bgm_avail > bgm_max_keep_samples) {
            const uint32_t excess = (bgm_avail - bgm_max_keep_samples) & ~1u;
            if (excess > 0u) {
                (void)singee_rt_ring_discard(&ctx->bgm_monitor, excess);
            }
        }
        const uint32_t bgm_read =
            singee_rt_ring_pop(&ctx->bgm_monitor, ctx->out_bgm_scratch, stereo_samples);
        const uint32_t aligned_read = bgm_read & ~1u;
        if (aligned_read < stereo_samples) {
            memset(
                ctx->out_bgm_scratch + aligned_read,
                0,
                (size_t)(stereo_samples - aligned_read) * sizeof(float)
            );
        }
    } else {
        memset(ctx->out_bgm_scratch, 0, (size_t)stereo_samples * sizeof(float));
    }

    const bool monitor_enabled = atomic_load_explicit(&ctx->monitor_enabled, memory_order_acquire) != 0u;
    const bool reverb_enabled = atomic_load_explicit(&ctx->reverb_enabled, memory_order_acquire) != 0u;
    bool emergency_muted = atomic_load_explicit(&ctx->emergency_muted, memory_order_acquire) != 0u;

    const float target_vocal_gain = (monitor_enabled && !emergency_muted)
        ? singee_rt_bits_to_float(atomic_load_explicit(&ctx->vocal_monitor_gain_bits, memory_order_acquire))
        : 0.0f;
    const float target_bgm_gain = bgm_enabled
        ? singee_rt_bits_to_float(atomic_load_explicit(&ctx->bgm_monitor_gain_bits, memory_order_acquire))
        : 0.0f;
    const float target_reverb_wet = reverb_enabled
        ? singee_rt_bits_to_float(atomic_load_explicit(&ctx->reverb_wet_bits, memory_order_acquire))
        : 0.0f;
    const float target_fade = singee_rt_bits_to_float(
        atomic_load_explicit(&ctx->fade_gain_target_bits, memory_order_acquire)
    );

    SingeeRTMonitorDsp *dsp = &ctx->dsp;
    float v_gain = dsp->current_vocal_gain;
    float b_gain = dsp->current_bgm_gain;
    float r_wet = dsp->current_reverb_wet;
    float fade = dsp->current_fade_gain;

    if (!monitor_enabled) {
        dsp->consecutive_clip_frames = 0u;
    }

    const bool vocal_silent =
        (!monitor_enabled || emergency_muted) &&
        (v_gain <= 1e-7f) &&
        (target_vocal_gain <= 1e-7f);
    const bool reverb_silent =
        (!reverb_enabled) &&
        (r_wet <= 1e-7f) &&
        (target_reverb_wet <= 1e-7f);

    if (vocal_silent) {
        v_gain = 0.0f;
        r_wet = 0.0f;
        const bool bgm_silent =
            emergency_muted ||
            (!bgm_enabled && (b_gain <= 1e-7f) && (target_bgm_gain <= 1e-7f));
        if (bgm_silent) {
            memset(out_interleaved_stereo, 0, (size_t)stereo_samples * sizeof(float));
            if (!bgm_enabled && (b_gain <= 1e-7f) && (target_bgm_gain <= 1e-7f)) {
                b_gain = 0.0f;
            } else if (fabsf(b_gain - target_bgm_gain) > 1e-7f) {
                for (uint32_t i = 0u; i < num_frames; ++i) {
                    b_gain = singee_apple_rt_smooth_gain(b_gain, target_bgm_gain, SINGEE_RT_GAIN_SMOOTH_COEFF);
                }
            } else {
                b_gain = target_bgm_gain;
            }
            if (fabsf(fade - target_fade) > 1e-7f) {
                for (uint32_t i = 0u; i < num_frames; ++i) {
                    fade = singee_apple_rt_smooth_gain(fade, target_fade, SINGEE_RT_FADE_SMOOTH_COEFF);
                }
            } else {
                fade = target_fade;
            }
        } else {
            for (uint32_t i = 0u; i < num_frames; ++i) {
                b_gain = singee_apple_rt_smooth_gain(b_gain, target_bgm_gain, SINGEE_RT_GAIN_SMOOTH_COEFF);
                fade = singee_apple_rt_smooth_gain(fade, target_fade, SINGEE_RT_FADE_SMOOTH_COEFF);
                const float gain = b_gain * fade;
                out_interleaved_stereo[i * 2u] =
                    singee_apple_rt_clamp_sample(ctx->out_bgm_scratch[i * 2u] * gain);
                out_interleaved_stereo[i * 2u + 1u] =
                    singee_apple_rt_clamp_sample(ctx->out_bgm_scratch[i * 2u + 1u] * gain);
            }
        }

        dsp->current_vocal_gain = v_gain;
        dsp->current_bgm_gain = b_gain;
        dsp->current_reverb_wet = r_wet;
        dsp->current_fade_gain = fade;
        return;
    }

    if (reverb_silent) {
        r_wet = 0.0f;
    }

    for (uint32_t i = 0u; i < num_frames; ++i) {
        v_gain = singee_apple_rt_smooth_gain(v_gain, emergency_muted ? 0.0f : target_vocal_gain, SINGEE_RT_GAIN_SMOOTH_COEFF);
        b_gain = singee_apple_rt_smooth_gain(b_gain, target_bgm_gain, SINGEE_RT_GAIN_SMOOTH_COEFF);
        fade = singee_apple_rt_smooth_gain(fade, target_fade, SINGEE_RT_FADE_SMOOTH_COEFF);

        const float dry_raw = ctx->out_vocal_scratch[i];
        const float hpf_vocal = singee_rt_biquad_process(&dsp->vocal_hpf, dry_raw);

        float wet_l = 0.0f;
        float wet_r = 0.0f;
        if (!reverb_silent) {
            r_wet = singee_apple_rt_smooth_gain(r_wet, target_reverb_wet, SINGEE_RT_GAIN_SMOOTH_COEFF);
            // Constant-time stereo Schroeder/Freeverb-style reverb (zero lookahead).
            const float rev_in = (reverb_enabled && monitor_enabled && !emergency_muted)
                ? (hpf_vocal * kReverbInputGain)
                : 0.0f;
            for (uint32_t c = 0u; c < SINGEE_RT_NUM_COMBS; ++c) {
                wet_l += singee_rt_comb_process(&dsp->combs_l[c], rev_in);
                wet_r += singee_rt_comb_process(&dsp->combs_r[c], rev_in);
            }
            for (uint32_t a = 0u; a < SINGEE_RT_NUM_ALLPASS; ++a) {
                wet_l = singee_rt_allpass_process(&dsp->allpass_l[a], wet_l);
                wet_r = singee_rt_allpass_process(&dsp->allpass_r[a], wet_r);
            }
        }

        if (emergency_muted) {
            out_interleaved_stereo[i * 2u] = 0.0f;
            out_interleaved_stereo[i * 2u + 1u] = 0.0f;
            continue;
        }

        const float vocal_l = reverb_silent
            ? (hpf_vocal * v_gain)
            : ((hpf_vocal * (1.0f - r_wet) + wet_l * r_wet) * v_gain);
        const float vocal_r = reverb_silent
            ? vocal_l
            : ((hpf_vocal * (1.0f - r_wet) + wet_r * r_wet) * v_gain);
        const float bgm_l = ctx->out_bgm_scratch[i * 2u] * b_gain;
        const float bgm_r = ctx->out_bgm_scratch[i * 2u + 1u] * b_gain;

        float out_l = singee_apple_rt_clamp_sample((vocal_l + bgm_l) * fade);
        float out_r = singee_apple_rt_clamp_sample((vocal_r + bgm_r) * fade);

        if (monitor_enabled) {
            if (fabsf(out_l) >= SINGEE_RT_FEEDBACK_THRESHOLD ||
                fabsf(out_r) >= SINGEE_RT_FEEDBACK_THRESHOLD) {
                dsp->consecutive_clip_frames += SINGEE_RT_FEEDBACK_CLIP_STEP;
                if (dsp->consecutive_clip_frames >= SINGEE_RT_FEEDBACK_SCORE_LIMIT) {
                    dsp->consecutive_clip_frames = 0u;
                    emergency_muted = true;
                    atomic_fetch_add_explicit(&ctx->feedback_trip_count, 1u, memory_order_relaxed);
                    atomic_store_explicit(&ctx->emergency_muted, 1u, memory_order_release);
                    out_l = 0.0f;
                    out_r = 0.0f;
                }
            } else if (dsp->consecutive_clip_frames > SINGEE_RT_FEEDBACK_DECAY_STEP) {
                dsp->consecutive_clip_frames -= SINGEE_RT_FEEDBACK_DECAY_STEP;
            } else {
                dsp->consecutive_clip_frames = 0u;
            }
        }

        out_interleaved_stereo[i * 2u] = out_l;
        out_interleaved_stereo[i * 2u + 1u] = out_r;
    }

    dsp->current_vocal_gain = v_gain;
    dsp->current_bgm_gain = b_gain;
    dsp->current_reverb_wet = r_wet;
    dsp->current_fade_gain = fade;
}

void singee_rt_process_output_block_with_host_time(
    SingeeRTContext *ctx,
    float *out_interleaved_stereo,
    uint32_t num_frames,
    uint64_t host_time
) {
    if (!ctx || !out_interleaved_stereo || num_frames == 0u) {
        return;
    }
    uint32_t offset = 0u;
    while (offset < num_frames) {
        const uint32_t remaining = num_frames - offset;
        const uint32_t chunk = (remaining <= SINGEE_RT_MAX_FRAMES) ? remaining : SINGEE_RT_MAX_FRAMES;
        singee_rt_process_output_chunk(
            ctx,
            out_interleaved_stereo + (offset * 2u),
            chunk,
            (offset == 0u) ? host_time : 0u
        );
        offset += chunk;
    }
}

void singee_rt_process_output_block(
    SingeeRTContext *ctx,
    float *out_interleaved_stereo,
    uint32_t num_frames
) {
    singee_rt_process_output_block_with_host_time(ctx, out_interleaved_stereo, num_frames, 0u);
}

// --- Global atomic cleanup registry ---

void singee_rt_register_active_tap(uint32_t tap_id, uint32_t agg_id) {
    const uint64_t packed = (((uint64_t)tap_id) << 32) | (uint64_t)agg_id;
    atomic_store_explicit(&g_active_tap_pair, packed, memory_order_release);
}

void singee_rt_take_active_tap(uint32_t *out_tap_id, uint32_t *out_agg_id) {
    const uint64_t packed = atomic_exchange_explicit(&g_active_tap_pair, 0u, memory_order_acq_rel);
    if (out_tap_id) {
        *out_tap_id = (uint32_t)(packed >> 32);
    }
    if (out_agg_id) {
        *out_agg_id = (uint32_t)(packed & 0xffffffffu);
    }
}
