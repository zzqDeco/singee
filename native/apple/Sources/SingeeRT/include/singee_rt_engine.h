// SPDX-License-Identifier: Apache-2.0
// Pure C11 wait-free, zero-allocation real-time audio engine primitives for Singee.
// All structs and backing sample buffers are owned and allocated by the caller on a
// control thread. Routines here perform zero heap allocation, zero locks, zero I/O,
// zero logging, and zero Objective-C or Swift runtime dispatch.

#ifndef SINGEE_RT_ENGINE_H
#define SINGEE_RT_ENGINE_H

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <TargetConditionals.h>

#if TARGET_OS_OSX || TARGET_OS_IOS
#include <AudioToolbox/AudioToolbox.h>
#endif

#if defined(__clang__) && __has_feature(nullability)
#define SINGEE_RT_NONNULL _Nonnull
#define SINGEE_RT_NULLABLE _Nullable
#else
#define SINGEE_RT_NONNULL
#define SINGEE_RT_NULLABLE
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define SINGEE_RT_SAMPLE_RATE 48000u
#define SINGEE_RT_MAX_FRAMES 4096u
#define SINGEE_RT_FEEDBACK_THRESHOLD 0.94f
#define SINGEE_RT_FEEDBACK_CONSECUTIVE_LIMIT 960u
#define SINGEE_RT_FEEDBACK_CLIP_STEP 4u
#define SINGEE_RT_FEEDBACK_DECAY_STEP 1u
#define SINGEE_RT_FEEDBACK_SCORE_LIMIT (SINGEE_RT_FEEDBACK_CONSECUTIVE_LIMIT * SINGEE_RT_FEEDBACK_CLIP_STEP)
#define SINGEE_RT_SILENT_THRESHOLD 1e-6f
#define SINGEE_RT_SILENT_WARNING_FRAMES (48000u * 2u)
#define SINGEE_RT_GAIN_SMOOTH_COEFF 0.0026f
#define SINGEE_RT_FADE_SMOOTH_COEFF 0.00104f
#define SINGEE_RT_MIC_MAX_QUEUE_FRAMES 1024u
#define SINGEE_RT_BGM_MAX_QUEUE_FRAMES 2048u

#define SINGEE_RT_NUM_COMBS 4u
#define SINGEE_RT_NUM_ALLPASS 2u
#define SINGEE_RT_COMB_MAX_LEN 1664u
#define SINGEE_RT_ALLPASS_MAX_LEN 592u

// Bitmask flags for atomic transport_flags (single-load block-boundary visibility).
#define SINGEE_RT_TRANSPORT_RECORDING (1u << 0)
#define SINGEE_RT_TRANSPORT_FILE_PLAYBACK (1u << 1)

// Lock-free, wait-free single-producer / single-consumer float ring buffer.
typedef struct SingeeRTSpscRing {
    float * SINGEE_RT_NULLABLE storage;
    uint32_t mask;
    _Atomic uint32_t head;
    _Atomic uint32_t tail;
    _Atomic uint64_t dropped_samples;
} SingeeRTSpscRing;

typedef struct SingeeRTChunkMeta {
    uint64_t host_time;
    uint32_t frames;
    uint32_t reserved;
} SingeeRTChunkMeta;

// Lock-free, wait-free single-producer / single-consumer chunk metadata ring buffer.
typedef struct SingeeRTChunkMetaRing {
    SingeeRTChunkMeta * SINGEE_RT_NULLABLE storage;
    uint32_t mask;
    _Atomic uint32_t head;
    _Atomic uint32_t tail;
    _Atomic uint64_t dropped_chunks;
} SingeeRTChunkMetaRing;

typedef struct SingeeRTBiquad {
    double b0;
    double b1;
    double b2;
    double a1;
    double a2;
    double z1;
    double z2;
} SingeeRTBiquad;

typedef struct SingeeRTComb {
    float buf[SINGEE_RT_COMB_MAX_LEN];
    uint32_t length;
    uint32_t index;
    float filter_store;
} SingeeRTComb;

typedef struct SingeeRTAllpass {
    float buf[SINGEE_RT_ALLPASS_MAX_LEN];
    uint32_t length;
    uint32_t index;
} SingeeRTAllpass;

// Inline-buffered monitor DSP state (zero heap allocation).
// Output-thread owned while IO is running; initialized/reset on control thread.
typedef struct SingeeRTMonitorDsp {
    SingeeRTBiquad vocal_hpf;
    SingeeRTComb combs_l[SINGEE_RT_NUM_COMBS];
    SingeeRTComb combs_r[SINGEE_RT_NUM_COMBS];
    SingeeRTAllpass allpass_l[SINGEE_RT_NUM_ALLPASS];
    SingeeRTAllpass allpass_r[SINGEE_RT_NUM_ALLPASS];
    float current_vocal_gain;
    float current_bgm_gain;
    float current_reverb_wet;
    float current_fade_gain;
    uint32_t consecutive_clip_frames;
} SingeeRTMonitorDsp;

typedef struct SingeeRTMeterSnapshot {
    float vocal_peak;
    float vocal_rms;
    float bgm_peak;
    float bgm_rms;
    uint32_t vocal_clipped;
    uint32_t feedback_trip_count;
    uint32_t emergency_muted;
    uint64_t bgm_silent_frames_consecutive;
    uint64_t vocal_dropped_samples;
    uint64_t bgm_dropped_samples;
    uint64_t recorded_vocal_frames;
    uint64_t recorded_bgm_frames;
} SingeeRTMeterSnapshot;

typedef struct SingeeRTContext {
    SingeeRTSpscRing vocal_capture;
    SingeeRTSpscRing bgm_capture;
    SingeeRTSpscRing bgm_monitor;
    SingeeRTSpscRing mic_to_out;
    SingeeRTChunkMetaRing vocal_meta;
    SingeeRTChunkMetaRing bgm_meta;

    SingeeRTMonitorDsp dsp;

    // Immutable interleaved stereo 48 kHz buffer for local file playback.
    // Published only while file_playback_active == 0 and output_cb_in_flight == 0.
    // Stored as uintptr_t so Swift's Clang importer keeps SingeeRTContext complete.
    _Atomic uintptr_t file_bgm_samples_addr;
    _Atomic uint64_t file_bgm_total_frames;
    _Atomic uint64_t file_bgm_cursor_frame;
    _Atomic uint32_t file_playback_active;

    // Dedicated per-thread scratch buffers (never shared across concurrent callbacks).
    float mic_scratch[SINGEE_RT_MAX_FRAMES];
    float tap_interleaved_scratch[SINGEE_RT_MAX_FRAMES * 2u];
    float out_vocal_scratch[SINGEE_RT_MAX_FRAMES];
    float out_bgm_scratch[SINGEE_RT_MAX_FRAMES * 2u];
    float out_interleaved_scratch[SINGEE_RT_MAX_FRAMES * 2u];

#if TARGET_OS_OSX
    _Atomic uintptr_t input_unit_addr;
    _Atomic uintptr_t output_unit_addr;
    _Atomic uintptr_t tap_unit_addr;
#elif TARGET_OS_IOS
    _Atomic uintptr_t remote_io_unit_addr;
#endif

    // Atomic control-plane parameters.
    _Atomic uint32_t monitor_enabled;
    _Atomic uint32_t reverb_enabled;
    _Atomic uint32_t managed_mix_active;
    _Atomic uint32_t recording_active;
    _Atomic uint32_t transport_flags;
    _Atomic uint32_t emergency_muted;
    _Atomic uint32_t fade_gain_target_bits;
    _Atomic uint32_t vocal_monitor_gain_bits;
    _Atomic uint32_t bgm_monitor_gain_bits;
    _Atomic uint32_t reverb_wet_bits;

    // Atomic meter & safety telemetry.
    _Atomic uint32_t vocal_peak_bits;
    _Atomic uint32_t vocal_rms_bits;
    _Atomic uint32_t vocal_clipped;
    _Atomic uint32_t bgm_peak_bits;
    _Atomic uint32_t bgm_rms_bits;
    _Atomic uint32_t feedback_trip_count;
    _Atomic uint64_t bgm_silent_frames_consecutive;

    // Atomic stream timing & capture counters.
    _Atomic uint64_t first_vocal_host_time;
    _Atomic uint64_t first_bgm_host_time;
    _Atomic uint64_t recorded_vocal_frames;
    _Atomic uint64_t recorded_bgm_frames;

    // In-flight callback counters for wait-free RT drain/swap quiescence.
    _Atomic uint32_t input_cb_in_flight;
    _Atomic uint32_t tap_cb_in_flight;
    _Atomic uint32_t output_cb_in_flight;
} SingeeRTContext;

// --- Size & alignment helpers ---

size_t singee_rt_ring_size(void);
size_t singee_rt_context_size(void);
size_t singee_rt_context_alignment(void);

// --- SPSC ring buffer ---

bool singee_rt_ring_init(
    SingeeRTSpscRing * SINGEE_RT_NULLABLE ring,
    float * SINGEE_RT_NULLABLE storage,
    uint32_t capacity_pow2
);
void singee_rt_ring_reset(SingeeRTSpscRing * SINGEE_RT_NULLABLE ring);
uint32_t singee_rt_ring_push(
    SingeeRTSpscRing * SINGEE_RT_NULLABLE ring,
    const float * SINGEE_RT_NULLABLE src,
    uint32_t count
);
uint32_t singee_rt_ring_pop(
    SingeeRTSpscRing * SINGEE_RT_NULLABLE ring,
    float * SINGEE_RT_NULLABLE dst,
    uint32_t count
);
// Consumer-thread-only: drops up to `count` oldest readable samples.
uint32_t singee_rt_ring_discard(
    SingeeRTSpscRing * SINGEE_RT_NULLABLE ring,
    uint32_t count
);
uint32_t singee_rt_ring_available_read(SingeeRTSpscRing * SINGEE_RT_NULLABLE ring);
uint64_t singee_rt_ring_dropped(SingeeRTSpscRing * SINGEE_RT_NULLABLE ring);

// --- SPSC chunk metadata ring buffer ---

bool singee_rt_meta_ring_init(
    SingeeRTChunkMetaRing * SINGEE_RT_NULLABLE ring,
    SingeeRTChunkMeta * SINGEE_RT_NULLABLE storage,
    uint32_t capacity_pow2
);
void singee_rt_meta_ring_reset(SingeeRTChunkMetaRing * SINGEE_RT_NULLABLE ring);
bool singee_rt_meta_ring_push(
    SingeeRTChunkMetaRing * SINGEE_RT_NULLABLE ring,
    SingeeRTChunkMeta meta
);
bool singee_rt_meta_ring_pop(
    SingeeRTChunkMetaRing * SINGEE_RT_NULLABLE ring,
    SingeeRTChunkMeta * SINGEE_RT_NULLABLE out_meta
);

// --- Context lifecycle & control (control thread only unless noted) ---

bool singee_rt_ctx_init(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    float sample_rate,
    float * SINGEE_RT_NULLABLE vocal_capture_storage,
    uint32_t vocal_capture_capacity_pow2,
    float * SINGEE_RT_NULLABLE bgm_capture_storage,
    uint32_t bgm_capture_capacity_pow2,
    float * SINGEE_RT_NULLABLE bgm_monitor_storage,
    uint32_t bgm_monitor_capacity_pow2,
    float * SINGEE_RT_NULLABLE mic_to_out_storage,
    uint32_t mic_to_out_capacity_pow2
);

// Optional chunk metadata rings for host-time alignment (control thread only while idle).
bool singee_rt_ctx_attach_meta_rings(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    SingeeRTChunkMeta * SINGEE_RT_NULLABLE vocal_meta_storage,
    SingeeRTChunkMeta * SINGEE_RT_NULLABLE bgm_meta_storage,
    uint32_t capacity_pow2
);

void singee_rt_ctx_reset_dsp(SingeeRTContext * SINGEE_RT_NULLABLE ctx);
void singee_rt_ctx_reset_recording_state(SingeeRTContext * SINGEE_RT_NULLABLE ctx);
void singee_rt_ctx_reset_monitor_rings(SingeeRTContext * SINGEE_RT_NULLABLE ctx);
void singee_rt_ctx_reset_tap_state(SingeeRTContext * SINGEE_RT_NULLABLE ctx);
// Snaps internal smoothed gains directly to their current targets (call only when IO is stopped).
void singee_rt_ctx_snap_gains(SingeeRTContext * SINGEE_RT_NULLABLE ctx);

// Atomic parameter setters (safe while IO is running).
void singee_rt_ctx_set_monitor_enabled(SingeeRTContext * SINGEE_RT_NULLABLE ctx, bool enabled);
void singee_rt_ctx_set_reverb_enabled(SingeeRTContext * SINGEE_RT_NULLABLE ctx, bool enabled);
void singee_rt_ctx_set_managed_mix_active(SingeeRTContext * SINGEE_RT_NULLABLE ctx, bool active);
void singee_rt_ctx_set_recording_active(SingeeRTContext * SINGEE_RT_NULLABLE ctx, bool active);
void singee_rt_ctx_set_emergency_muted(SingeeRTContext * SINGEE_RT_NULLABLE ctx, bool muted);
bool singee_rt_ctx_is_emergency_muted(SingeeRTContext * SINGEE_RT_NULLABLE ctx);
void singee_rt_ctx_set_fade_gain_target(SingeeRTContext * SINGEE_RT_NULLABLE ctx, float gain);
void singee_rt_ctx_set_vocal_monitor_gain(SingeeRTContext * SINGEE_RT_NULLABLE ctx, float gain);
void singee_rt_ctx_set_bgm_monitor_gain(SingeeRTContext * SINGEE_RT_NULLABLE ctx, float gain);
void singee_rt_ctx_set_reverb_wet(SingeeRTContext * SINGEE_RT_NULLABLE ctx, float wet);

// File playback buffer management (call set_file_bgm only when inactive & no output CB in flight).
void singee_rt_ctx_set_file_bgm(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    const float * SINGEE_RT_NULLABLE samples,
    uint64_t total_frames
);
void singee_rt_ctx_set_file_playback_active(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    bool active,
    uint64_t start_frame
);
// Atomically arms recording (and optional file accompaniment playback from `file_start_frame`)
// so playback cursor and capture become active on the exact same output callback block boundary.
void singee_rt_ctx_begin_recording(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    bool start_file_playback,
    uint64_t file_start_frame
);
// Atomically disarms recording (and optionally file accompaniment playback).
void singee_rt_ctx_end_recording(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    bool stop_file_playback
);

// Telemetry & stream timing reads (safe while IO is running).
void singee_rt_ctx_read_and_reset_meters(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    SingeeRTMeterSnapshot * SINGEE_RT_NULLABLE out_snapshot
);
uint64_t singee_rt_ctx_first_vocal_host_time(SingeeRTContext * SINGEE_RT_NULLABLE ctx);
uint64_t singee_rt_ctx_first_bgm_host_time(SingeeRTContext * SINGEE_RT_NULLABLE ctx);
uint64_t singee_rt_ctx_recorded_vocal_frames(SingeeRTContext * SINGEE_RT_NULLABLE ctx);
uint64_t singee_rt_ctx_recorded_bgm_frames(SingeeRTContext * SINGEE_RT_NULLABLE ctx);
bool singee_rt_ctx_any_capture_cb_in_flight(SingeeRTContext * SINGEE_RT_NULLABLE ctx);
bool singee_rt_ctx_output_cb_in_flight(SingeeRTContext * SINGEE_RT_NULLABLE ctx);

// Capture drain & test helpers.
uint32_t singee_rt_ctx_pop_vocal_capture(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    float * SINGEE_RT_NULLABLE dst,
    uint32_t count
);
uint32_t singee_rt_ctx_pop_bgm_capture(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    float * SINGEE_RT_NULLABLE dst,
    uint32_t count
);
uint32_t singee_rt_ctx_pop_vocal_chunk(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    float * SINGEE_RT_NULLABLE dst_mono,
    uint32_t max_frames,
    uint64_t * SINGEE_RT_NULLABLE out_host_time
);
uint32_t singee_rt_ctx_pop_bgm_chunk(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    float * SINGEE_RT_NULLABLE dst_interleaved,
    uint32_t max_frames,
    uint64_t * SINGEE_RT_NULLABLE out_host_time
);
uint32_t singee_rt_ctx_push_mic_to_out(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    const float * SINGEE_RT_NULLABLE src,
    uint32_t count
);
uint32_t singee_rt_ctx_push_bgm_monitor(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    const float * SINGEE_RT_NULLABLE src,
    uint32_t count
);

// --- Pure RT processing blocks (wait-free, zero allocation) ---

void singee_rt_process_input_block(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    const float * SINGEE_RT_NULLABLE mono_in,
    uint32_t num_frames,
    uint64_t host_time
);
void singee_rt_process_tap_block(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    const float * SINGEE_RT_NULLABLE interleaved_in,
    uint32_t num_frames,
    uint64_t host_time
);
void singee_rt_process_output_block(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    float * SINGEE_RT_NULLABLE out_interleaved_stereo,
    uint32_t num_frames
);
void singee_rt_process_output_block_with_host_time(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    float * SINGEE_RT_NULLABLE out_interleaved_stereo,
    uint32_t num_frames,
    uint64_t host_time
);

// --- Global atomic cleanup registry for unexpected exit() ---

void singee_rt_register_active_tap(uint32_t tap_id, uint32_t agg_id);
void singee_rt_take_active_tap(
    uint32_t * SINGEE_RT_NULLABLE out_tap_id,
    uint32_t * SINGEE_RT_NULLABLE out_agg_id
);

#if TARGET_OS_IOS
#ifndef SINGEE_RT_IOS_IO_DECLARED
#define SINGEE_RT_IOS_IO_DECLARED 1
void singee_rt_ios_set_remote_io_unit(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    AudioUnit SINGEE_RT_NULLABLE unit
);

OSStatus singee_rt_ios_input_cb(
    void * SINGEE_RT_NONNULL inRefCon,
    AudioUnitRenderActionFlags * SINGEE_RT_NONNULL ioActionFlags,
    const AudioTimeStamp * SINGEE_RT_NONNULL inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList * SINGEE_RT_NULLABLE ioData
);

OSStatus singee_rt_ios_output_cb(
    void * SINGEE_RT_NONNULL inRefCon,
    AudioUnitRenderActionFlags * SINGEE_RT_NONNULL ioActionFlags,
    const AudioTimeStamp * SINGEE_RT_NONNULL inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList * SINGEE_RT_NULLABLE ioData
);
#endif
#endif

#ifdef __cplusplus
}
#endif

#endif // SINGEE_RT_ENGINE_H
