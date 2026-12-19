// SPDX-License-Identifier: Apache-2.0
// Pure C11 Core Audio RemoteIO render/input callbacks for iOS 27.
// Invoked directly on real-time audio threads without crossing Swift or Objective-C.

#ifndef SINGEE_RT_IOS_IO_H
#define SINGEE_RT_IOS_IO_H

#include <TargetConditionals.h>

#if TARGET_OS_IOS

#include <AudioToolbox/AudioToolbox.h>
#include "singee_rt_engine.h"

#ifdef __cplusplus
extern "C" {
#endif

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

#endif // SINGEE_RT_IOS_IO_DECLARED

#ifdef __cplusplus
}
#endif

#endif // TARGET_OS_IOS

#endif // SINGEE_RT_IOS_IO_H
