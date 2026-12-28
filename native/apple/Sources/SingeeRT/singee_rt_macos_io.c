// SPDX-License-Identifier: Apache-2.0
// Pure C11 Core Audio AUHAL render/input callbacks for macOS 27.

#include "singee_rt_macos_io.h"

#if TARGET_OS_OSX

#include <mach/mach_time.h>
#include <string.h>

static inline uint64_t singee_rt_macos_resolve_host_time(const AudioTimeStamp *ts) {
    if (ts != NULL && (ts->mFlags & kAudioTimeStampHostTimeValid) != 0u && ts->mHostTime != 0u) {
        return ts->mHostTime;
    }
    return mach_absolute_time();
}

void singee_rt_macos_set_input_unit(SingeeRTContext *ctx, AudioUnit unit) {
    if (!ctx) {
        return;
    }
    atomic_store_explicit(&ctx->input_unit_addr, (uintptr_t)unit, memory_order_release);
}

void singee_rt_macos_set_output_unit(SingeeRTContext *ctx, AudioUnit unit) {
    if (!ctx) {
        return;
    }
    atomic_store_explicit(&ctx->output_unit_addr, (uintptr_t)unit, memory_order_release);
}

void singee_rt_macos_set_tap_unit(SingeeRTContext *ctx, AudioUnit unit) {
    if (!ctx) {
        return;
    }
    atomic_store_explicit(&ctx->tap_unit_addr, (uintptr_t)unit, memory_order_release);
}

OSStatus singee_rt_macos_input_cb(
    void *inRefCon,
    AudioUnitRenderActionFlags *ioActionFlags,
    const AudioTimeStamp *inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList *ioData
) {
    (void)ioData;
    SingeeRTContext *ctx = (SingeeRTContext *)inRefCon;
    if (!ctx || !ioActionFlags || !inTimeStamp || inNumberFrames == 0u) {
        return noErr;
    }

    atomic_fetch_add_explicit(&ctx->input_cb_in_flight, 1u, memory_order_seq_cst);
    AudioUnit unit = (AudioUnit)atomic_load_explicit(&ctx->input_unit_addr, memory_order_acquire);
    if (!unit) {
        atomic_fetch_sub_explicit(&ctx->input_cb_in_flight, 1u, memory_order_release);
        return noErr;
    }

    const UInt32 frames =
        (inNumberFrames <= SINGEE_RT_MAX_FRAMES) ? inNumberFrames : SINGEE_RT_MAX_FRAMES;
    AudioBufferList abl;
    abl.mNumberBuffers = 1u;
    abl.mBuffers[0].mNumberChannels = 1u;
    abl.mBuffers[0].mDataByteSize = frames * (UInt32)sizeof(float);
    abl.mBuffers[0].mData = ctx->mic_scratch;

    const OSStatus status = AudioUnitRender(
        unit,
        ioActionFlags,
        inTimeStamp,
        inBusNumber,
        frames,
        &abl
    );
    if (status == noErr) {
        const UInt32 actual_frames = abl.mBuffers[0].mDataByteSize / (1u * (UInt32)sizeof(float));
        const UInt32 rendered = (actual_frames <= frames) ? actual_frames : frames;
        if (rendered > 0u) {
            const uint64_t host_time = singee_rt_macos_resolve_host_time(inTimeStamp);
            singee_rt_process_input_block(ctx, ctx->mic_scratch, rendered, host_time);
        }
    }

    atomic_fetch_sub_explicit(&ctx->input_cb_in_flight, 1u, memory_order_release);
    return status;
}

OSStatus singee_rt_macos_tap_cb(
    void *inRefCon,
    AudioUnitRenderActionFlags *ioActionFlags,
    const AudioTimeStamp *inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList *ioData
) {
    (void)ioData;
    SingeeRTContext *ctx = (SingeeRTContext *)inRefCon;
    if (!ctx || !ioActionFlags || !inTimeStamp || inNumberFrames == 0u) {
        return noErr;
    }

    atomic_fetch_add_explicit(&ctx->tap_cb_in_flight, 1u, memory_order_seq_cst);
    AudioUnit unit = (AudioUnit)atomic_load_explicit(&ctx->tap_unit_addr, memory_order_acquire);
    if (!unit) {
        atomic_fetch_sub_explicit(&ctx->tap_cb_in_flight, 1u, memory_order_release);
        return noErr;
    }

    const UInt32 frames =
        (inNumberFrames <= SINGEE_RT_MAX_FRAMES) ? inNumberFrames : SINGEE_RT_MAX_FRAMES;
    AudioBufferList abl;
    abl.mNumberBuffers = 1u;
    abl.mBuffers[0].mNumberChannels = 2u;
    abl.mBuffers[0].mDataByteSize = frames * 2u * (UInt32)sizeof(float);
    abl.mBuffers[0].mData = ctx->tap_interleaved_scratch;

    const OSStatus status = AudioUnitRender(
        unit,
        ioActionFlags,
        inTimeStamp,
        inBusNumber,
        frames,
        &abl
    );
    if (status == noErr) {
        const UInt32 actual_frames = abl.mBuffers[0].mDataByteSize / (2u * (UInt32)sizeof(float));
        const UInt32 rendered = (actual_frames <= frames) ? actual_frames : frames;
        if (rendered > 0u) {
            const uint64_t host_time = singee_rt_macos_resolve_host_time(inTimeStamp);
            singee_rt_process_tap_block(ctx, ctx->tap_interleaved_scratch, rendered, host_time);
        }
    }

    atomic_fetch_sub_explicit(&ctx->tap_cb_in_flight, 1u, memory_order_release);
    return status;
}

OSStatus singee_rt_macos_output_cb(
    void *inRefCon,
    AudioUnitRenderActionFlags *ioActionFlags,
    const AudioTimeStamp *inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList *ioData
) {
    (void)ioActionFlags;
    (void)inBusNumber;
    SingeeRTContext *ctx = (SingeeRTContext *)inRefCon;
    if (!ctx || !ioData || ioData->mNumberBuffers == 0u || inNumberFrames == 0u) {
        return noErr;
    }

    atomic_fetch_add_explicit(&ctx->output_cb_in_flight, 1u, memory_order_seq_cst);

    const uint64_t host_time = singee_rt_macos_resolve_host_time(inTimeStamp);

    if (ioData->mNumberBuffers == 1u) {
        float *out = (float *)ioData->mBuffers[0].mData;
        const UInt32 channels = ioData->mBuffers[0].mNumberChannels;
        if (out != NULL && channels > 0u) {
            if (channels == 1u) {
                const uint32_t cap_frames =
                    ioData->mBuffers[0].mDataByteSize / (uint32_t)sizeof(float);
                const uint32_t total = (inNumberFrames <= cap_frames) ? inNumberFrames : cap_frames;
                uint32_t offset = 0u;
                while (offset < total) {
                    const uint32_t rem = total - offset;
                    const uint32_t chunk = (rem <= SINGEE_RT_MAX_FRAMES) ? rem : SINGEE_RT_MAX_FRAMES;
                    singee_rt_process_output_block_with_host_time(
                        ctx,
                        ctx->out_interleaved_scratch,
                        chunk,
                        (offset == 0u) ? host_time : 0u
                    );
                    for (uint32_t i = 0u; i < chunk; ++i) {
                        const float l = ctx->out_interleaved_scratch[i * 2u];
                        const float r = ctx->out_interleaved_scratch[i * 2u + 1u];
                        out[offset + i] = 0.5f * (l + r);
                    }
                    offset += chunk;
                }
            } else if (channels == 2u) {
                const uint32_t cap_frames =
                    ioData->mBuffers[0].mDataByteSize / (2u * (uint32_t)sizeof(float));
                const uint32_t frames = (inNumberFrames <= cap_frames) ? inNumberFrames : cap_frames;
                singee_rt_process_output_block_with_host_time(ctx, out, frames, host_time);
            } else {
                const size_t frame_bytes = (size_t)channels * sizeof(float);
                const uint32_t cap_frames =
                    (uint32_t)((size_t)ioData->mBuffers[0].mDataByteSize / frame_bytes);
                const uint32_t total = (inNumberFrames <= cap_frames) ? inNumberFrames : cap_frames;
                uint32_t offset = 0u;
                while (offset < total) {
                    const uint32_t rem = total - offset;
                    const uint32_t chunk = (rem <= SINGEE_RT_MAX_FRAMES) ? rem : SINGEE_RT_MAX_FRAMES;
                    singee_rt_process_output_block_with_host_time(
                        ctx,
                        ctx->out_interleaved_scratch,
                        chunk,
                        (offset == 0u) ? host_time : 0u
                    );
                    for (uint32_t i = 0u; i < chunk; ++i) {
                        float *frame_out = out + ((size_t)(offset + i) * (size_t)channels);
                        frame_out[0] = ctx->out_interleaved_scratch[i * 2u];
                        frame_out[1] = ctx->out_interleaved_scratch[i * 2u + 1u];
                        for (UInt32 ch = 2u; ch < channels; ++ch) {
                            frame_out[ch] = 0.0f;
                        }
                    }
                    offset += chunk;
                }
            }
        }
    } else if (ioData->mNumberBuffers >= 2u) {
        float *out_l = (float *)ioData->mBuffers[0].mData;
        float *out_r = (float *)ioData->mBuffers[1].mData;
        if (out_l != NULL && out_r != NULL) {
            const uint32_t cap_l = ioData->mBuffers[0].mDataByteSize / (uint32_t)sizeof(float);
            const uint32_t cap_r = ioData->mBuffers[1].mDataByteSize / (uint32_t)sizeof(float);
            const uint32_t cap = (cap_l < cap_r) ? cap_l : cap_r;
            const uint32_t total = (inNumberFrames <= cap) ? inNumberFrames : cap;
            uint32_t offset = 0u;
            while (offset < total) {
                const uint32_t rem = total - offset;
                const uint32_t chunk = (rem <= SINGEE_RT_MAX_FRAMES) ? rem : SINGEE_RT_MAX_FRAMES;
                singee_rt_process_output_block_with_host_time(
                    ctx,
                    ctx->out_interleaved_scratch,
                    chunk,
                    (offset == 0u) ? host_time : 0u
                );
                for (uint32_t i = 0u; i < chunk; ++i) {
                    out_l[offset + i] = ctx->out_interleaved_scratch[i * 2u];
                    out_r[offset + i] = ctx->out_interleaved_scratch[i * 2u + 1u];
                }
                offset += chunk;
            }
        }
        for (UInt32 b = 2u; b < ioData->mNumberBuffers; ++b) {
            if (ioData->mBuffers[b].mData != NULL && ioData->mBuffers[b].mDataByteSize > 0u) {
                memset(ioData->mBuffers[b].mData, 0, ioData->mBuffers[b].mDataByteSize);
            }
        }
    }

    atomic_fetch_sub_explicit(&ctx->output_cb_in_flight, 1u, memory_order_release);
    return noErr;
}

#else

typedef int singee_rt_macos_io_empty_translation_unit_t;

#endif // TARGET_OS_OSX
