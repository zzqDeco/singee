// SPDX-License-Identifier: Apache-2.0
// Pure C11 Core Audio AUHAL render/input callbacks for macOS 27.
// Invoked directly on real-time audio threads without crossing Swift or Objective-C.

#ifndef SINGEE_RT_MACOS_IO_H
#define SINGEE_RT_MACOS_IO_H

#include <TargetConditionals.h>

#if TARGET_OS_OSX

#include <AudioToolbox/AudioToolbox.h>
#include "singee_rt_engine.h"

#ifdef __cplusplus
extern "C" {
#endif

void singee_rt_macos_set_input_unit(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    AudioUnit SINGEE_RT_NULLABLE unit
);
void singee_rt_macos_set_output_unit(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    AudioUnit SINGEE_RT_NULLABLE unit
);
void singee_rt_macos_set_tap_unit(
    SingeeRTContext * SINGEE_RT_NULLABLE ctx,
    AudioUnit SINGEE_RT_NULLABLE unit
);

OSStatus singee_rt_macos_input_cb(
    void * SINGEE_RT_NONNULL inRefCon,
    AudioUnitRenderActionFlags * SINGEE_RT_NONNULL ioActionFlags,
    const AudioTimeStamp * SINGEE_RT_NONNULL inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList * SINGEE_RT_NULLABLE ioData
);

OSStatus singee_rt_macos_tap_cb(
    void * SINGEE_RT_NONNULL inRefCon,
    AudioUnitRenderActionFlags * SINGEE_RT_NONNULL ioActionFlags,
    const AudioTimeStamp * SINGEE_RT_NONNULL inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList * SINGEE_RT_NULLABLE ioData
);

OSStatus singee_rt_macos_output_cb(
    void * SINGEE_RT_NONNULL inRefCon,
    AudioUnitRenderActionFlags * SINGEE_RT_NONNULL ioActionFlags,
    const AudioTimeStamp * SINGEE_RT_NONNULL inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList * SINGEE_RT_NULLABLE ioData
);

#ifdef __cplusplus
}
#endif

#endif // TARGET_OS_OSX

#endif // SINGEE_RT_MACOS_IO_H
