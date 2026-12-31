// SPDX-License-Identifier: Apache-2.0

import Foundation
import SingeeApple
import SingeeRT
import XCTest

#if os(macOS)
import AVFAudio
import CoreAudio
@testable import SingeeAudioMac
import SingeeAudioShared
#endif

private final class RTTestHarness {
    let ctx: UnsafeMutablePointer<SingeeRTContext>
    let vocalCap: UnsafeMutablePointer<Float>
    let bgmCap: UnsafeMutablePointer<Float>
    let bgmMon: UnsafeMutablePointer<Float>
    let micOut: UnsafeMutablePointer<Float>

    init(
        vocalCapSize: UInt32 = 16384,
        bgmCapSize: UInt32 = 32768,
        bgmMonSize: UInt32 = 16384,
        micOutSize: UInt32 = 8192
    ) {
        ctx = UnsafeMutablePointer<SingeeRTContext>.allocate(capacity: 1)
        vocalCap = UnsafeMutablePointer<Float>.allocate(capacity: Int(vocalCapSize))
        bgmCap = UnsafeMutablePointer<Float>.allocate(capacity: Int(bgmCapSize))
        bgmMon = UnsafeMutablePointer<Float>.allocate(capacity: Int(bgmMonSize))
        micOut = UnsafeMutablePointer<Float>.allocate(capacity: Int(micOutSize))
        let ok = singee_rt_ctx_init(
            ctx,
            Float(SINGEE_RT_SAMPLE_RATE),
            vocalCap,
            vocalCapSize,
            bgmCap,
            bgmCapSize,
            bgmMon,
            bgmMonSize,
            micOut,
            micOutSize
        )
        XCTAssertTrue(ok)
    }

    deinit {
        micOut.deallocate()
        bgmMon.deallocate()
        bgmCap.deallocate()
        vocalCap.deallocate()
        ctx.deallocate()
    }
}

final class SingeeRTEngineTests: XCTestCase {
    func testStructLayoutMatchesCAbi() {
        XCTAssertEqual(MemoryLayout<SingeeRTSpscRing>.size, singee_rt_ring_size())
        XCTAssertEqual(MemoryLayout<SingeeRTContext>.size, singee_rt_context_size())
        XCTAssertEqual(MemoryLayout<SingeeRTContext>.alignment, singee_rt_context_alignment())
    }

    func testSpscRingPowerOfTwoValidation() {
        let ring = UnsafeMutablePointer<SingeeRTSpscRing>.allocate(capacity: 1)
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: 16)
        defer {
            storage.deallocate()
            ring.deallocate()
        }

        XCTAssertFalse(singee_rt_ring_init(nil, storage, 8))
        XCTAssertFalse(singee_rt_ring_init(ring, nil, 8))
        XCTAssertFalse(singee_rt_ring_init(ring, storage, 0))
        XCTAssertFalse(singee_rt_ring_init(ring, storage, 3))
        XCTAssertFalse(singee_rt_ring_init(ring, storage, 6))
        XCTAssertFalse(singee_rt_ring_init(ring, storage, 12))

        XCTAssertTrue(singee_rt_ring_init(ring, storage, 1))
        XCTAssertTrue(singee_rt_ring_init(ring, storage, 2))
        XCTAssertTrue(singee_rt_ring_init(ring, storage, 8))
    }

    func testSpscRingWrapAroundOverflowAndReset() {
        let ring = UnsafeMutablePointer<SingeeRTSpscRing>.allocate(capacity: 1)
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: 8)
        defer {
            storage.deallocate()
            ring.deallocate()
        }
        XCTAssertTrue(singee_rt_ring_init(ring, storage, 8))

        let batch1: [Float] = [1, 2, 3, 4, 5]
        XCTAssertEqual(singee_rt_ring_push(ring, batch1, 5), 5)
        XCTAssertEqual(singee_rt_ring_available_read(ring), 5)
        XCTAssertEqual(singee_rt_ring_dropped(ring), 0)

        var out1 = Array(repeating: Float(0), count: 3)
        XCTAssertEqual(singee_rt_ring_pop(ring, &out1, 3), 3)
        XCTAssertEqual(out1, [1, 2, 3])
        XCTAssertEqual(singee_rt_ring_available_read(ring), 2)

        // Wrap around and trigger overflow (only 6 writable out of 8).
        let batch2: [Float] = [6, 7, 8, 9, 10, 11, 12, 13]
        XCTAssertEqual(singee_rt_ring_push(ring, batch2, 8), 6)
        XCTAssertEqual(singee_rt_ring_available_read(ring), 8)
        XCTAssertEqual(singee_rt_ring_dropped(ring), 2)

        var out2 = Array(repeating: Float(0), count: 10)
        XCTAssertEqual(singee_rt_ring_pop(ring, &out2, 10), 8)
        XCTAssertEqual(Array(out2.prefix(8)), [4, 5, 6, 7, 8, 9, 10, 11])
        XCTAssertEqual(singee_rt_ring_available_read(ring), 0)

        singee_rt_ring_reset(ring)
        XCTAssertEqual(singee_rt_ring_available_read(ring), 0)
        XCTAssertEqual(singee_rt_ring_dropped(ring), 0)
    }

    func testModeBMixAndGainSmoothing() {
        let h = RTTestHarness()
        singee_rt_ctx_set_monitor_enabled(h.ctx, true)
        singee_rt_ctx_set_managed_mix_active(h.ctx, true)
        singee_rt_ctx_set_reverb_enabled(h.ctx, false)
        singee_rt_ctx_set_vocal_monitor_gain(h.ctx, 0.5)
        singee_rt_ctx_set_bgm_monitor_gain(h.ctx, 0.25)

        // Use constant BGM and zero vocal first to inspect smooth ramp without HPF transient.
        let frames = 256
        let bgmBlock = Array(repeating: Float(0.8), count: frames * 2)
        var out = Array(repeating: Float(0), count: frames * 2)
        XCTAssertEqual(singee_rt_ctx_push_bgm_monitor(h.ctx, bgmBlock, UInt32(bgmBlock.count)), UInt32(bgmBlock.count))
        singee_rt_process_output_block(h.ctx, &out, UInt32(frames))

        // First sample should be close to 0 (ramping from 0), last sample strictly larger and < target 0.2.
        XCTAssertLessThan(out[0], 0.01)
        XCTAssertGreaterThan(out[(frames - 1) * 2], 0.08)
        XCTAssertLessThan(out[(frames - 1) * 2], 0.2)

        // Continue pumping until settled, then verify vocal (alternating Nyquist) + BGM sum.
        for _ in 0..<25 {
            _ = singee_rt_ctx_push_bgm_monitor(h.ctx, bgmBlock, UInt32(bgmBlock.count))
            singee_rt_process_output_block(h.ctx, &out, UInt32(frames))
        }
        XCTAssertEqual(out[(frames - 1) * 2], 0.2, accuracy: 0.002)

        var vocalBlock = Array(repeating: Float(0), count: frames)
        for i in 0..<frames {
            vocalBlock[i] = (i % 2 == 0) ? 0.4 : -0.4
        }
        XCTAssertEqual(singee_rt_ctx_push_mic_to_out(h.ctx, vocalBlock, UInt32(frames)), UInt32(frames))
        XCTAssertEqual(singee_rt_ctx_push_bgm_monitor(h.ctx, bgmBlock, UInt32(bgmBlock.count)), UInt32(bgmBlock.count))
        singee_rt_process_output_block(h.ctx, &out, UInt32(frames))

        let lastEven = (frames - 2) * 2
        let lastOdd = (frames - 1) * 2
        XCTAssertEqual(out[lastEven], 0.4 * 0.5 + 0.8 * 0.25, accuracy: 0.01)
        XCTAssertEqual(out[lastOdd], -0.4 * 0.5 + 0.8 * 0.25, accuracy: 0.01)
    }

    func testReverbAddsStereoTailAndLeavesVocalCaptureDry() {
        let dryHarness = RTTestHarness()
        let wetHarness = RTTestHarness()
        let blockFrames = 256

        for (h, reverbOn) in [(dryHarness, false), (wetHarness, true)] {
            singee_rt_ctx_set_monitor_enabled(h.ctx, true)
            singee_rt_ctx_set_reverb_enabled(h.ctx, reverbOn)
            singee_rt_ctx_set_reverb_wet(h.ctx, 1.0)
            singee_rt_ctx_set_vocal_monitor_gain(h.ctx, 1.0)
            singee_rt_ctx_set_recording_active(h.ctx, true)
            singee_rt_ctx_snap_gains(h.ctx)
        }

        // Feed a short 1 kHz burst (with a DC offset too) followed by silence.
        var burst = Array(repeating: Float(0), count: blockFrames)
        for i in 0..<blockFrames {
            burst[i] = 0.25 + 0.4 * sinf(2.0 * .pi * 1000.0 * Float(i) / 48000.0)
        }
        let silence = Array(repeating: Float(0), count: blockFrames)

        singee_rt_process_input_block(dryHarness.ctx, burst, UInt32(blockFrames), 100)
        singee_rt_process_input_block(wetHarness.ctx, burst, UInt32(blockFrames), 100)

        var dryOut = Array(repeating: Float(0), count: blockFrames * 2)
        var wetOut = Array(repeating: Float(0), count: blockFrames * 2)
        singee_rt_process_output_block(dryHarness.ctx, &dryOut, UInt32(blockFrames))
        singee_rt_process_output_block(wetHarness.ctx, &wetOut, UInt32(blockFrames))

        // Pump enough silent blocks to let comb/allpass reverb tails emerge (max comb ~1637 frames).
        var dryTailEnergy: Double = 0
        var wetTailEnergy: Double = 0
        var stereoDiffEnergy: Double = 0
        for step in 0..<24 {
            singee_rt_process_input_block(dryHarness.ctx, silence, UInt32(blockFrames), 200)
            singee_rt_process_input_block(wetHarness.ctx, silence, UInt32(blockFrames), 200)
            singee_rt_process_output_block(dryHarness.ctx, &dryOut, UInt32(blockFrames))
            singee_rt_process_output_block(wetHarness.ctx, &wetOut, UInt32(blockFrames))
            if step >= 8 {
                for i in 0..<blockFrames {
                    let dl = Double(dryOut[i * 2])
                    let wl = Double(wetOut[i * 2])
                    let wr = Double(wetOut[i * 2 + 1])
                    dryTailEnergy += dl * dl
                    wetTailEnergy += wl * wl + wr * wr
                    stereoDiffEnergy += (wl - wr) * (wl - wr)
                }
            }
        }

        XCTAssertGreaterThan(wetTailEnergy, dryTailEnergy + 1e-3)
        XCTAssertGreaterThan(stereoDiffEnergy, 1e-5, "Reverb should produce stereo spread")

        // Verify wet harness's captured vocal_raw burst is bit-for-bit identical to dry input (including DC offset).
        var captured = Array(repeating: Float(0), count: blockFrames)
        let popped = singee_rt_ctx_pop_vocal_capture(wetHarness.ctx, &captured, UInt32(blockFrames))
        XCTAssertEqual(popped, UInt32(blockFrames))
        XCTAssertEqual(captured, burst)
    }

    func testHighPassFilterAttenuatesDC() {
        let h = RTTestHarness()
        singee_rt_ctx_set_monitor_enabled(h.ctx, true)
        singee_rt_ctx_set_reverb_enabled(h.ctx, false)
        singee_rt_ctx_set_vocal_monitor_gain(h.ctx, 1.0)
        singee_rt_ctx_snap_gains(h.ctx)

        let blockFrames = 512
        let dc = Array(repeating: Float(0.5), count: blockFrames)
        var out = Array(repeating: Float(0), count: blockFrames * 2)

        for _ in 0..<96 {
            _ = singee_rt_ctx_push_mic_to_out(h.ctx, dc, UInt32(blockFrames))
            singee_rt_process_output_block(h.ctx, &out, UInt32(blockFrames))
        }

        let finalSample = abs(out[(blockFrames - 1) * 2])
        XCTAssertLessThan(finalSample, 1e-3)
    }

    func testSustainedFeedbackTriggersEmergencyMuteAt960Frames() {
        let h = RTTestHarness()
        singee_rt_ctx_set_monitor_enabled(h.ctx, true)
        singee_rt_ctx_set_reverb_enabled(h.ctx, false)
        singee_rt_ctx_set_vocal_monitor_gain(h.ctx, 1.0)
        singee_rt_ctx_snap_gains(h.ctx)

        // Alternating +/-1.0 passes the 80 Hz HPF unattenuated and clips at SINGEE_APPLE_RT_LIMITER_CEILING (> 0.94).
        let almostFrames = 959
        var almost = Array(repeating: Float(0), count: almostFrames)
        for i in 0..<almostFrames {
            almost[i] = (i % 2 == 0) ? 1.0 : -1.0
        }
        var outAlmost = Array(repeating: Float(0), count: almostFrames * 2)
        _ = singee_rt_ctx_push_mic_to_out(h.ctx, almost, UInt32(almostFrames))
        singee_rt_process_output_block(h.ctx, &outAlmost, UInt32(almostFrames))

        XCTAssertFalse(singee_rt_ctx_is_emergency_muted(h.ctx))
        XCTAssertEqual(abs(outAlmost[(almostFrames - 1) * 2]), SINGEE_APPLE_RT_LIMITER_CEILING, accuracy: 1e-6)

        // One more clipped frame (frame 960) plus 15 trailing frames must trip emergency mute and output 0.0.
        let tripFrames = 16
        var trip = Array(repeating: Float(0), count: tripFrames)
        for i in 0..<tripFrames {
            trip[i] = ((almostFrames + i) % 2 == 0) ? 1.0 : -1.0
        }
        var outTrip = Array(repeating: Float(0), count: tripFrames * 2)
        _ = singee_rt_ctx_push_mic_to_out(h.ctx, trip, UInt32(tripFrames))
        singee_rt_process_output_block(h.ctx, &outTrip, UInt32(tripFrames))

        XCTAssertTrue(singee_rt_ctx_is_emergency_muted(h.ctx))
        for sample in outTrip {
            XCTAssertEqual(sample, 0.0)
        }

        var meters = SingeeRTMeterSnapshot()
        singee_rt_ctx_read_and_reset_meters(h.ctx, &meters)
        XCTAssertEqual(meters.feedback_trip_count, 1)
        XCTAssertEqual(meters.emergency_muted, 1)
    }

    func testFadeGainSmoothlyAttenuatesOutput() {
        let h = RTTestHarness()
        singee_rt_ctx_set_managed_mix_active(h.ctx, true)
        singee_rt_ctx_set_bgm_monitor_gain(h.ctx, 1.0)
        singee_rt_ctx_set_fade_gain_target(h.ctx, 1.0)
        singee_rt_ctx_snap_gains(h.ctx)

        singee_rt_ctx_set_fade_gain_target(h.ctx, 0.0)
        let block = Array(repeating: Float(0.5), count: 256 * 2)
        var out = Array(repeating: Float(0), count: 256 * 2)
        for _ in 0..<10 {
            _ = singee_rt_ctx_push_bgm_monitor(h.ctx, block, UInt32(block.count))
            singee_rt_process_output_block(h.ctx, &out, 256)
        }
        XCTAssertLessThan(out[out.count - 1], 0.05)
    }

    func testSilentBgmDetectorAndPreFaderCapture() {
        let h = RTTestHarness()
        singee_rt_ctx_set_recording_active(h.ctx, true)
        singee_rt_ctx_set_bgm_monitor_gain(h.ctx, 0.0) // Muted fader must not mute bgm_capture!

        let chunk = 4000
        let silent = Array(repeating: Float(0), count: chunk * 2)
        for _ in 0..<24 { // 96,000 frames = 2.0 s @ 48 kHz
            singee_rt_process_tap_block(h.ctx, silent, UInt32(chunk), 500)
            var drain = Array(repeating: Float(0), count: chunk * 2)
            _ = singee_rt_ctx_pop_bgm_capture(h.ctx, &drain, UInt32(drain.count))
        }
        var meters = SingeeRTMeterSnapshot()
        singee_rt_ctx_read_and_reset_meters(h.ctx, &meters)
        XCTAssertEqual(meters.bgm_silent_frames_consecutive, UInt64(SINGEE_RT_SILENT_WARNING_FRAMES))

        let loud: [Float] = [0.25, -0.75]
        singee_rt_process_tap_block(h.ctx, loud, 1, 600)
        singee_rt_ctx_read_and_reset_meters(h.ctx, &meters)
        XCTAssertEqual(meters.bgm_silent_frames_consecutive, 0)

        var captured = Array(repeating: Float(0), count: 2)
        XCTAssertEqual(singee_rt_ctx_pop_bgm_capture(h.ctx, &captured, 2), 2)
        XCTAssertEqual(captured, loud)
    }

    func testFilePlaybackFeedsOutputAndCapture() {
        let h = RTTestHarness()
        let stereoFrames = 128
        var samples = Array(repeating: Float(0), count: stereoFrames * 2)
        for i in 0..<stereoFrames {
            samples[i * 2] = 0.2
            samples[i * 2 + 1] = -0.3
        }

        samples.withUnsafeBufferPointer { buf in
            singee_rt_ctx_set_file_bgm(h.ctx, buf.baseAddress, UInt64(stereoFrames))
            singee_rt_ctx_set_bgm_monitor_gain(h.ctx, 1.0)
            singee_rt_ctx_set_file_playback_active(h.ctx, true, 0)
            singee_rt_ctx_snap_gains(h.ctx)
            singee_rt_ctx_set_recording_active(h.ctx, true)

            var out = Array(repeating: Float(0), count: stereoFrames * 2)
            singee_rt_process_output_block_with_host_time(h.ctx, &out, UInt32(stereoFrames), 777)

            XCTAssertEqual(out[0], 0.2, accuracy: 1e-6)
            XCTAssertEqual(out[1], -0.3, accuracy: 1e-6)
            XCTAssertEqual(singee_rt_ctx_first_bgm_host_time(h.ctx), 777)
            XCTAssertEqual(singee_rt_ctx_recorded_bgm_frames(h.ctx), UInt64(stereoFrames))

            var captured = Array(repeating: Float(0), count: stereoFrames * 2)
            XCTAssertEqual(singee_rt_ctx_pop_bgm_capture(h.ctx, &captured, UInt32(captured.count)), UInt32(captured.count))
            XCTAssertEqual(captured, samples)

            // Subsequent block after EOF should be silent.
            singee_rt_process_output_block(h.ctx, &out, UInt32(stereoFrames))
            XCTAssertEqual(out[0], 0.0, accuracy: 1e-6)
            singee_rt_ctx_set_file_bgm(h.ctx, nil, 0)
        }
    }

    func testSG008BeginRecordingArmsPlaybackAndCaptureOnExactSameBlockBoundary() {
        for blockFrames in [64, 128, 256] {
            let h = RTTestHarness()
            let totalFrames = 256
            var samples = Array(repeating: Float(0), count: totalFrames * 2)
            for i in 0..<totalFrames {
                let amp: Float = i < 128 ? 0.125 : 0.25
                samples[i * 2] = amp
                samples[i * 2 + 1] = amp
            }

            samples.withUnsafeBufferPointer { buf in
                singee_rt_ctx_set_file_bgm(h.ctx, buf.baseAddress, UInt64(totalFrames))
                singee_rt_ctx_set_bgm_monitor_gain(h.ctx, 1.0)
                singee_rt_ctx_snap_gains(h.ctx)

                // Interleaving output callback BEFORE begin_recording must neither advance cursor nor capture.
                var preOut = Array(repeating: Float(0), count: blockFrames * 2)
                singee_rt_process_output_block_with_host_time(h.ctx, &preOut, UInt32(blockFrames), 1_000)
                XCTAssertEqual(preOut.first ?? -1, 0.0, accuracy: 1e-6)
                XCTAssertEqual(singee_rt_ctx_recorded_bgm_frames(h.ctx), 0)
                XCTAssertEqual(singee_rt_ctx_first_bgm_host_time(h.ctx), 0)

                // Single atomic start activates file playback + recording simultaneously on the very next block.
                singee_rt_ctx_begin_recording(h.ctx, true, 0)
                singee_rt_ctx_snap_gains(h.ctx)

                var capturedAll: [Float] = []
                var hostTime: UInt64 = 2_000
                var remaining = totalFrames
                while remaining > 0 {
                    var out = Array(repeating: Float(0), count: blockFrames * 2)
                    singee_rt_process_output_block_with_host_time(h.ctx, &out, UInt32(blockFrames), hostTime)
                    hostTime += 1_000
                    remaining -= blockFrames
                }

                XCTAssertEqual(singee_rt_ctx_first_bgm_host_time(h.ctx), 2_000)
                XCTAssertEqual(singee_rt_ctx_recorded_bgm_frames(h.ctx), UInt64(totalFrames))
                capturedAll = Array(repeating: Float(0), count: totalFrames * 2)
                let popped = singee_rt_ctx_pop_bgm_capture(h.ctx, &capturedAll, UInt32(capturedAll.count))
                XCTAssertEqual(popped, UInt32(totalFrames * 2))
                XCTAssertEqual(capturedAll[0], 0.125, accuracy: 1e-6)
                XCTAssertEqual(capturedAll[128 * 2], 0.25, accuracy: 1e-6)
                XCTAssertEqual(capturedAll, samples)

                singee_rt_ctx_end_recording(h.ctx, true)
                singee_rt_ctx_set_file_bgm(h.ctx, nil, 0)
            }
        }
    }

    func testSG003M4AExportReplacesLongFilenameAtomicallyAndPreservesExistingOnFailure() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("singee-sg003-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        // Build a valid 0.25s 48 kHz stereo float32 WAV input.
        let wavURL = dir.appendingPathComponent("input.wav")
        let frames = 12_000
        let sampleRate: UInt32 = 48_000
        let dataBytes = UInt32(frames * 2 * 4)
        var wavData = Data()
        wavData.append(contentsOf: "RIFF".utf8)
        var riffSize = (dataBytes + 36).littleEndian
        wavData.append(Data(bytes: &riffSize, count: 4))
        wavData.append(contentsOf: "WAVEfmt ".utf8)
        var fmtSize = UInt32(16).littleEndian
        var audioFmt = UInt16(3).littleEndian
        var channels = UInt16(2).littleEndian
        var sr = sampleRate.littleEndian
        var byteRate = (sampleRate * 8).littleEndian
        var blockAlign = UInt16(8).littleEndian
        var bits = UInt16(32).littleEndian
        wavData.append(Data(bytes: &fmtSize, count: 4))
        wavData.append(Data(bytes: &audioFmt, count: 2))
        wavData.append(Data(bytes: &channels, count: 2))
        wavData.append(Data(bytes: &sr, count: 4))
        wavData.append(Data(bytes: &byteRate, count: 4))
        wavData.append(Data(bytes: &blockAlign, count: 2))
        wavData.append(Data(bytes: &bits, count: 2))
        wavData.append(contentsOf: "data".utf8)
        var dSize = dataBytes.littleEndian
        wavData.append(Data(bytes: &dSize, count: 4))
        for i in 0..<frames {
            var s = Float(sin(Double(i) * 0.05) * 0.25).bitPattern.littleEndian
            wavData.append(Data(bytes: &s, count: 4))
            wavData.append(Data(bytes: &s, count: 4))
        }
        try wavData.write(to: wavURL)

        // 1. Replacing an existing 225-'a' + .m4a target succeeds atomically and leaves no temp files.
        let longName = String(repeating: "a", count: 225) + ".m4a"
        let longTarget = dir.appendingPathComponent(longName)
        let oldSentinel = Data("PREVIOUS_M4A_SENTINEL".utf8)
        try oldSentinel.write(to: longTarget)

        try MacAudioExporter.transcodeWavToM4A(wavURL: wavURL, outputURL: longTarget)
        let replacedData = try Data(contentsOf: longTarget)
        XCTAssertNotEqual(replacedData, oldSentinel)
        XCTAssertGreaterThan(replacedData.count, 100)
        let leftoverTmps = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".singee-m4a-") }
        XCTAssertTrue(leftoverTmps.isEmpty, "Unexpected leftover M4A temp files: \(leftoverTmps)")

        // 2. When transcoding fails (missing/corrupt source WAV), existing target bytes stay intact.
        let protectedTarget = dir.appendingPathComponent("existing_keep.m4a")
        try oldSentinel.write(to: protectedTarget)
        let missingWav = dir.appendingPathComponent("does_not_exist.wav")
        XCTAssertThrowsError(try MacAudioExporter.transcodeWavToM4A(wavURL: missingWav, outputURL: protectedTarget))
        XCTAssertEqual(try Data(contentsOf: protectedTarget), oldSentinel)

        // 3. Exporting into a .singee bundle is rejected without creating/overwriting anything.
        let fakeBundle = dir.appendingPathComponent("sample.singee", isDirectory: true)
        try fm.createDirectory(at: fakeBundle, withIntermediateDirectories: true)
        let inBundleTarget = fakeBundle.appendingPathComponent("vocal_raw.m4a")
        XCTAssertThrowsError(try MacAudioExporter.transcodeWavToM4A(wavURL: wavURL, outputURL: inBundleTarget))
        XCTAssertFalse(fm.fileExists(atPath: inBundleTarget.path))
    }

    func testActiveTapRegistryRoundTrip() {
        singee_rt_register_active_tap(111, 222)
        var tapID: UInt32 = 0
        var aggID: UInt32 = 0
        singee_rt_take_active_tap(&tapID, &aggID)
        XCTAssertEqual(tapID, 111)
        XCTAssertEqual(aggID, 222)

        singee_rt_take_active_tap(&tapID, &aggID)
        XCTAssertEqual(tapID, 0)
        XCTAssertEqual(aggID, 0)
    }

    func testChunkMetaRingWrapAroundResetAndFullRejectionKeepsPcmInSync() {
        let metaRing = UnsafeMutablePointer<SingeeRTChunkMetaRing>.allocate(capacity: 1)
        let metaStorage = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: 4)
        defer {
            metaStorage.deallocate()
            metaRing.deallocate()
        }

        XCTAssertFalse(singee_rt_meta_ring_init(nil, metaStorage, 4))
        XCTAssertFalse(singee_rt_meta_ring_init(metaRing, nil, 4))
        XCTAssertFalse(singee_rt_meta_ring_init(metaRing, metaStorage, 0))
        XCTAssertFalse(singee_rt_meta_ring_init(metaRing, metaStorage, 3))
        XCTAssertTrue(singee_rt_meta_ring_init(metaRing, metaStorage, 4))

        for i in 1...4 {
            XCTAssertTrue(
                singee_rt_meta_ring_push(
                    metaRing,
                    SingeeRTChunkMeta(host_time: UInt64(i * 100), frames: UInt32(i * 10), reserved: 0)
                )
            )
        }
        // 5th push must fail when full.
        XCTAssertFalse(
            singee_rt_meta_ring_push(
                metaRing,
                SingeeRTChunkMeta(host_time: 999, frames: 99, reserved: 0)
            )
        )

        var popped = SingeeRTChunkMeta()
        XCTAssertTrue(singee_rt_meta_ring_pop(metaRing, &popped))
        XCTAssertEqual(popped.host_time, 100)
        XCTAssertEqual(popped.frames, 10)
        XCTAssertTrue(singee_rt_meta_ring_pop(metaRing, &popped))
        XCTAssertEqual(popped.host_time, 200)
        XCTAssertEqual(popped.frames, 20)

        // Wrap around past capacity 4.
        XCTAssertTrue(
            singee_rt_meta_ring_push(
                metaRing,
                SingeeRTChunkMeta(host_time: 500, frames: 50, reserved: 0)
            )
        )
        XCTAssertTrue(
            singee_rt_meta_ring_push(
                metaRing,
                SingeeRTChunkMeta(host_time: 600, frames: 60, reserved: 0)
            )
        )
        XCTAssertFalse(
            singee_rt_meta_ring_push(
                metaRing,
                SingeeRTChunkMeta(host_time: 700, frames: 70, reserved: 0)
            )
        )

        let expected: [(UInt64, UInt32)] = [(300, 30), (400, 40), (500, 50), (600, 60)]
        for (ht, frames) in expected {
            XCTAssertTrue(singee_rt_meta_ring_pop(metaRing, &popped))
            XCTAssertEqual(popped.host_time, ht)
            XCTAssertEqual(popped.frames, frames)
        }
        XCTAssertFalse(singee_rt_meta_ring_pop(metaRing, &popped))

        XCTAssertTrue(singee_rt_meta_ring_push(metaRing, SingeeRTChunkMeta(host_time: 42, frames: 8, reserved: 0)))
        singee_rt_meta_ring_reset(metaRing)
        XCTAssertFalse(singee_rt_meta_ring_pop(metaRing, &popped))

        // Verify full meta ring rejects PCM write so vocal_capture stays strictly in lockstep.
        let h = RTTestHarness(vocalCapSize: 64, bgmCapSize: 64, bgmMonSize: 16, micOutSize: 64)
        let vocalMeta = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: 2)
        let bgmMeta = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: 2)
        defer {
            bgmMeta.deallocate()
            vocalMeta.deallocate()
        }
        XCTAssertFalse(singee_rt_ctx_attach_meta_rings(h.ctx, vocalMeta, bgmMeta, 3))
        XCTAssertFalse(singee_rt_ctx_attach_meta_rings(h.ctx, vocalMeta, nil, 2))
        XCTAssertNil(h.ctx.pointee.vocal_meta.storage)
        XCTAssertTrue(singee_rt_ctx_attach_meta_rings(h.ctx, vocalMeta, bgmMeta, 2))

        singee_rt_ctx_set_recording_active(h.ctx, true)
        let c1: [Float] = [1, 2, 3, 4]
        let c2: [Float] = [5, 6, 7, 8]
        let c3: [Float] = [9, 10, 11, 12] // Must be rejected because meta capacity is 2.
        singee_rt_process_input_block(h.ctx, c1, 4, 1000)
        singee_rt_process_input_block(h.ctx, c2, 4, 2000)
        let pcmAvailBeforeReject = singee_rt_ring_available_read(&h.ctx.pointee.vocal_capture)
        singee_rt_process_input_block(h.ctx, c3, 4, 3000)

        XCTAssertEqual(pcmAvailBeforeReject, 8)
        XCTAssertEqual(singee_rt_ring_available_read(&h.ctx.pointee.vocal_capture), 8)
        XCTAssertEqual(singee_rt_ctx_recorded_vocal_frames(h.ctx), 8)
        XCTAssertEqual(singee_rt_ring_dropped(&h.ctx.pointee.vocal_capture), 4)

        var out = Array(repeating: Float(0), count: 8)
        var ht: UInt64 = 0
        XCTAssertEqual(singee_rt_ctx_pop_vocal_chunk(h.ctx, &out, 8, &ht), 4)
        XCTAssertEqual(ht, 1000)
        XCTAssertEqual(Array(out.prefix(4)), c1)

        XCTAssertEqual(singee_rt_ctx_pop_vocal_chunk(h.ctx, &out, 8, &ht), 4)
        XCTAssertEqual(ht, 2000)
        XCTAssertEqual(Array(out.prefix(4)), c2)

        XCTAssertEqual(singee_rt_ctx_pop_vocal_chunk(h.ctx, &out, 8, &ht), 0)
        XCTAssertEqual(singee_rt_ring_available_read(&h.ctx.pointee.vocal_capture), 0)

        // Reset recording state clears meta rings as well.
        singee_rt_process_input_block(h.ctx, c3, 4, 4000)
        singee_rt_ctx_reset_recording_state(h.ctx)
        XCTAssertEqual(singee_rt_ctx_pop_vocal_chunk(h.ctx, &out, 8, &ht), 0)
    }

    func testBgmChunkPopRoundTripAndStereoOddCapacityPrevention() {
        let h = RTTestHarness(vocalCapSize: 16, bgmCapSize: 16, bgmMonSize: 16, micOutSize: 16)
        let vocalMeta = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: 8)
        let bgmMeta = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: 8)
        defer {
            bgmMeta.deallocate()
            vocalMeta.deallocate()
        }
        XCTAssertTrue(singee_rt_ctx_attach_meta_rings(h.ctx, vocalMeta, bgmMeta, 8))
        singee_rt_ctx_set_recording_active(h.ctx, true)

        // Normal round-trip of 3 stereo frames.
        let chunkA: [Float] = [0.1, -0.1, 0.2, -0.2, 0.3, -0.3]
        singee_rt_process_tap_block(h.ctx, chunkA, 3, 12_345_678)
        var outA = Array(repeating: Float(0), count: 16)
        var htA: UInt64 = 0
        XCTAssertEqual(singee_rt_ctx_pop_bgm_chunk(h.ctx, &outA, 8, &htA), 3)
        XCTAssertEqual(htA, 12_345_678)
        XCTAssertEqual(Array(outA.prefix(6)), chunkA)

        // File playback path also attaches chunk metadata with exact host_time.
        let fileBgm: [Float] = [0.5, -0.5, 0.6, -0.6]
        fileBgm.withUnsafeBufferPointer { buf in
            singee_rt_ctx_set_file_bgm(h.ctx, buf.baseAddress, 2)
            singee_rt_ctx_set_file_playback_active(h.ctx, true, 0)
            var mixOut = Array(repeating: Float(0), count: 4)
            singee_rt_process_output_block_with_host_time(h.ctx, &mixOut, 2, 98_765_432)
            var poppedFile = Array(repeating: Float(0), count: 4)
            var htFile: UInt64 = 0
            XCTAssertEqual(singee_rt_ctx_pop_bgm_chunk(h.ctx, &poppedFile, 2, &htFile), 2)
            XCTAssertEqual(htFile, 98_765_432)
            XCTAssertEqual(poppedFile, fileBgm)
            singee_rt_ctx_set_file_bgm(h.ctx, nil, 0)
        }

        // Reset and pre-fill 1 sentinel float so writable space is odd (15 out of 16).
        singee_rt_ctx_reset_recording_state(h.ctx)
        let sentinel: [Float] = [99.0]
        XCTAssertEqual(singee_rt_ring_push(&h.ctx.pointee.bgm_capture, sentinel, 1), 1)

        var eightFrames = Array(repeating: Float(0), count: 16)
        for f in 0..<8 {
            eightFrames[f * 2] = Float(f + 1)
            eightFrames[f * 2 + 1] = -Float(f + 1)
        }
        singee_rt_process_tap_block(h.ctx, eightFrames, 8, 55_555)
        // Only 7 complete stereo frames (14 floats) may be written; 1 float stays free so no frame splits.
        XCTAssertEqual(singee_rt_ring_available_read(&h.ctx.pointee.bgm_capture), 15)
        XCTAssertEqual(singee_rt_ctx_recorded_bgm_frames(h.ctx), 7)
        XCTAssertEqual(singee_rt_ring_dropped(&h.ctx.pointee.bgm_capture), 2)

        // With only 1 float remaining writable, another stereo push must write 0 samples and 0 meta entries.
        let oneFrame: [Float] = [42.0, -42.0]
        singee_rt_process_tap_block(h.ctx, oneFrame, 1, 66_666)
        XCTAssertEqual(singee_rt_ring_available_read(&h.ctx.pointee.bgm_capture), 15)
        XCTAssertEqual(singee_rt_ctx_recorded_bgm_frames(h.ctx), 7)
        XCTAssertEqual(singee_rt_ring_dropped(&h.ctx.pointee.bgm_capture), 4)

        // Remove the 1 sentinel float and confirm exact 7-frame stereo chunk and metadata pop cleanly.
        var poppedSentinel: Float = 0
        XCTAssertEqual(singee_rt_ring_pop(&h.ctx.pointee.bgm_capture, &poppedSentinel, 1), 1)
        XCTAssertEqual(poppedSentinel, 99.0)

        var outStereo = Array(repeating: Float(0), count: 16)
        var htStereo: UInt64 = 0
        XCTAssertEqual(singee_rt_ctx_pop_bgm_chunk(h.ctx, &outStereo, 8, &htStereo), 7)
        XCTAssertEqual(htStereo, 55_555)
        XCTAssertEqual(Array(outStereo.prefix(14)), Array(eightFrames.prefix(14)))
        XCTAssertEqual(singee_rt_ctx_pop_bgm_chunk(h.ctx, &outStereo, 8, &htStereo), 0)
        XCTAssertEqual(singee_rt_ring_available_read(&h.ctx.pointee.bgm_capture), 0)
    }

    func testOversizeCaptureChunkTruncatesAndContinuesDraining() {
        let h = RTTestHarness(vocalCapSize: 4096, bgmCapSize: 4096, bgmMonSize: 1024, micOutSize: 1024)
        let vocalMeta = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: 16)
        let bgmMeta = UnsafeMutablePointer<SingeeRTChunkMeta>.allocate(capacity: 16)
        defer {
            bgmMeta.deallocate()
            vocalMeta.deallocate()
        }
        XCTAssertTrue(singee_rt_ctx_attach_meta_rings(h.ctx, vocalMeta, bgmMeta, 16))
        singee_rt_ctx_set_recording_active(h.ctx, true)

        // Mono vocal: 512-frame chunk followed by 128-frame chunk, drained with max_frames = 256.
        let vBig = (0..<512).map { Float($0 + 1) }
        let vSmall = (0..<128).map { Float(1000 + $0) }
        singee_rt_process_input_block(h.ctx, vBig, 512, 12345)
        singee_rt_process_input_block(h.ctx, vSmall, 128, 67890)

        var vOut = Array(repeating: Float(0), count: 256)
        var ht: UInt64 = 0
        XCTAssertEqual(singee_rt_ctx_pop_vocal_chunk(h.ctx, &vOut, 256, &ht), 256)
        XCTAssertEqual(ht, 12345)
        XCTAssertEqual(vOut, Array(vBig.prefix(256)))
        XCTAssertEqual(singee_rt_ring_dropped(&h.ctx.pointee.vocal_capture), 256)

        XCTAssertEqual(singee_rt_ctx_pop_vocal_chunk(h.ctx, &vOut, 256, &ht), 128)
        XCTAssertEqual(ht, 67890)
        XCTAssertEqual(Array(vOut.prefix(128)), vSmall)
        XCTAssertEqual(singee_rt_ring_available_read(&h.ctx.pointee.vocal_capture), 0)

        // Stereo BGM: 100-frame chunk followed by 32-frame chunk, drained with max_frames = 40.
        var bBig = Array(repeating: Float(0), count: 200)
        for f in 0..<100 {
            bBig[f * 2] = Float(f + 1)
            bBig[f * 2 + 1] = -Float(f + 1)
        }
        var bSmall = Array(repeating: Float(0), count: 64)
        for f in 0..<32 {
            bSmall[f * 2] = Float(500 + f)
            bSmall[f * 2 + 1] = -Float(500 + f)
        }
        singee_rt_process_tap_block(h.ctx, bBig, 100, 22222)
        singee_rt_process_tap_block(h.ctx, bSmall, 32, 33333)

        var bOut = Array(repeating: Float(0), count: 80)
        XCTAssertEqual(singee_rt_ctx_pop_bgm_chunk(h.ctx, &bOut, 40, &ht), 40)
        XCTAssertEqual(ht, 22222)
        XCTAssertEqual(bOut, Array(bBig.prefix(80)))
        XCTAssertEqual(singee_rt_ring_dropped(&h.ctx.pointee.bgm_capture), 120) // 60 dropped stereo frames = 120 samples

        XCTAssertEqual(singee_rt_ctx_pop_bgm_chunk(h.ctx, &bOut, 40, &ht), 32)
        XCTAssertEqual(ht, 33333)
        XCTAssertEqual(Array(bOut.prefix(64)), bSmall)
        XCTAssertEqual(singee_rt_ring_available_read(&h.ctx.pointee.bgm_capture), 0)
    }

    func testAtomicTapRegistryRoundTripsPairCleanly() {
        singee_rt_register_active_tap(0x11223344, 0x55667788)
        var tapID: UInt32 = 0
        var aggID: UInt32 = 0
        singee_rt_take_active_tap(&tapID, &aggID)
        XCTAssertEqual(tapID, 0x11223344)
        XCTAssertEqual(aggID, 0x55667788)

        singee_rt_take_active_tap(&tapID, &aggID)
        XCTAssertEqual(tapID, 0)
        XCTAssertEqual(aggID, 0)
    }

    #if os(macOS)
    func testMacOSOutputCallbackSingleBufferMonoStereoAndQuad() {
        let h = RTTestHarness()
        singee_rt_ctx_set_monitor_enabled(h.ctx, false)
        singee_rt_ctx_set_reverb_enabled(h.ctx, false)
        singee_rt_ctx_set_managed_mix_active(h.ctx, true)
        singee_rt_ctx_set_bgm_monitor_gain(h.ctx, 1.0)
        singee_rt_ctx_set_fade_gain_target(h.ctx, 1.0)
        singee_rt_ctx_snap_gains(h.ctx)

        let frames = 16
        var bgmBlock = Array(repeating: Float(0), count: frames * 2)
        for i in 0..<frames {
            bgmBlock[i * 2] = 0.6
            bgmBlock[i * 2 + 1] = -0.2
        }

        var flags = AudioUnitRenderActionFlags()
        var ts = AudioTimeStamp()
        ts.mFlags = .hostTimeValid
        ts.mHostTime = 999_999

        // 1-channel mono downmix: 0.5 * (L + R) = 0.2
        XCTAssertEqual(singee_rt_ctx_push_bgm_monitor(h.ctx, bgmBlock, UInt32(bgmBlock.count)), UInt32(bgmBlock.count))
        var monoOut = Array(repeating: Float(-99), count: frames)
        monoOut.withUnsafeMutableBytes { raw in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(frames * MemoryLayout<Float>.size),
                    mData: raw.baseAddress
                )
            )
            let status = singee_rt_macos_output_cb(h.ctx, &flags, &ts, 0, UInt32(frames), &abl)
            XCTAssertEqual(status, noErr)
        }
        for i in 0..<frames {
            XCTAssertEqual(monoOut[i], 0.2, accuracy: 1e-4)
        }
        XCTAssertFalse(singee_rt_ctx_output_cb_in_flight(h.ctx))

        // 2-channel interleaved stereo: (0.6, -0.2)
        XCTAssertEqual(singee_rt_ctx_push_bgm_monitor(h.ctx, bgmBlock, UInt32(bgmBlock.count)), UInt32(bgmBlock.count))
        var stereoOut = Array(repeating: Float(-99), count: frames * 2)
        stereoOut.withUnsafeMutableBytes { raw in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(frames * 2 * MemoryLayout<Float>.size),
                    mData: raw.baseAddress
                )
            )
            let status = singee_rt_macos_output_cb(h.ctx, &flags, &ts, 0, UInt32(frames), &abl)
            XCTAssertEqual(status, noErr)
        }
        for i in 0..<frames {
            XCTAssertEqual(stereoOut[i * 2], 0.6, accuracy: 1e-4)
            XCTAssertEqual(stereoOut[i * 2 + 1], -0.2, accuracy: 1e-4)
        }
        XCTAssertFalse(singee_rt_ctx_output_cb_in_flight(h.ctx))

        // 4-channel interleaved quad: ch0=0.6, ch1=-0.2, ch2=0.0, ch3=0.0
        XCTAssertEqual(singee_rt_ctx_push_bgm_monitor(h.ctx, bgmBlock, UInt32(bgmBlock.count)), UInt32(bgmBlock.count))
        var quadOut = Array(repeating: Float(-99), count: frames * 4)
        quadOut.withUnsafeMutableBytes { raw in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 4,
                    mDataByteSize: UInt32(frames * 4 * MemoryLayout<Float>.size),
                    mData: raw.baseAddress
                )
            )
            let status = singee_rt_macos_output_cb(h.ctx, &flags, &ts, 0, UInt32(frames), &abl)
            XCTAssertEqual(status, noErr)
        }
        for i in 0..<frames {
            XCTAssertEqual(quadOut[i * 4], 0.6, accuracy: 1e-4)
            XCTAssertEqual(quadOut[i * 4 + 1], -0.2, accuracy: 1e-4)
            XCTAssertEqual(quadOut[i * 4 + 2], 0.0, accuracy: 1e-6)
            XCTAssertEqual(quadOut[i * 4 + 3], 0.0, accuracy: 1e-6)
        }
        XCTAssertFalse(singee_rt_ctx_output_cb_in_flight(h.ctx))
    }
    #endif

    func testOutputBlockShortCircuitsWhenMonitorAndReverbDisabled() {
        let h = RTTestHarness()
        singee_rt_ctx_set_monitor_enabled(h.ctx, false)
        singee_rt_ctx_set_reverb_enabled(h.ctx, false)
        singee_rt_ctx_set_managed_mix_active(h.ctx, false)
        singee_rt_ctx_set_fade_gain_target(h.ctx, 1.0)
        singee_rt_ctx_snap_gains(h.ctx)

        let frames = 128
        let micBlock = Array(repeating: Float(0.75), count: frames)
        XCTAssertEqual(singee_rt_ctx_push_mic_to_out(h.ctx, micBlock, UInt32(frames)), UInt32(frames))

        var out = Array(repeating: Float(1.0), count: frames * 2)
        singee_rt_process_output_block(h.ctx, &out, UInt32(frames))
        XCTAssertTrue(out.allSatisfy { $0 == 0.0 })
        XCTAssertEqual(h.ctx.pointee.dsp.vocal_hpf.z1, 0.0)
        XCTAssertEqual(h.ctx.pointee.dsp.combs_l.0.index, 0)

        // Enable BGM while keeping monitor/reverb disabled: mixes BGM cleanly and still skips vocal HPF & combs.
        singee_rt_ctx_set_managed_mix_active(h.ctx, true)
        singee_rt_ctx_set_bgm_monitor_gain(h.ctx, 0.5)
        singee_rt_ctx_snap_gains(h.ctx)
        var bgmBlock = Array(repeating: Float(0), count: frames * 2)
        for i in 0..<frames {
            bgmBlock[i * 2] = 0.4
            bgmBlock[i * 2 + 1] = -0.6
        }
        XCTAssertEqual(singee_rt_ctx_push_mic_to_out(h.ctx, micBlock, UInt32(frames)), UInt32(frames))
        XCTAssertEqual(singee_rt_ctx_push_bgm_monitor(h.ctx, bgmBlock, UInt32(bgmBlock.count)), UInt32(bgmBlock.count))
        singee_rt_process_output_block(h.ctx, &out, UInt32(frames))
        for i in 0..<frames {
            XCTAssertEqual(out[i * 2], 0.2, accuracy: 1e-4)
            XCTAssertEqual(out[i * 2 + 1], -0.3, accuracy: 1e-4)
        }
        XCTAssertEqual(h.ctx.pointee.dsp.vocal_hpf.z1, 0.0)
        XCTAssertEqual(h.ctx.pointee.dsp.combs_l.0.index, 0)
    }
}

#if os(macOS)
final class SingeeAudioMacEngineTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("singee-audio-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeFloatWav(
        url: URL,
        channels: AVAudioChannelCount,
        frames: AVAudioFrameCount,
        constantAmplitude: Float? = nil
    ) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: channels,
            interleaved: false
        ), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            XCTFail("Failed to allocate test WAV buffer")
            return
        }
        buffer.frameLength = frames
        for ch in 0..<Int(channels) {
            if let data = buffer.floatChannelData?[ch] {
                for i in 0..<Int(frames) {
                    if let constantAmplitude {
                        data[i] = constantAmplitude
                    } else {
                        data[i] = 0.25 * sinf(2.0 * .pi * 440.0 * Float(i) / 48_000.0)
                    }
                }
            }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: buffer)
    }

    func testTranscodeWavToM4AStereoMonoAndAtomicOverwrite() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stereoWav = dir.appendingPathComponent("stereo.wav")
        let monoWav = dir.appendingPathComponent("mono.wav")
        let outM4A = dir.appendingPathComponent("mix.m4a")
        try writeFloatWav(url: stereoWav, channels: 2, frames: 4800)
        try writeFloatWav(url: monoWav, channels: 1, frames: 4800)

        try MacAudioExporter.transcodeWavToM4A(wavURL: stereoWav, outputURL: outM4A)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outM4A.path))
        let readableStereo = try AVAudioFile(forReading: outM4A)
        XCTAssertGreaterThan(readableStereo.length, 0)
        XCTAssertEqual(readableStereo.fileFormat.channelCount, 2)
        XCTAssertEqual(readableStereo.fileFormat.sampleRate, 48_000, accuracy: 1.0)

        // Overwrite existing M4A from a mono WAV source.
        try MacAudioExporter.transcodeWavToM4A(wavURL: monoWav, outputURL: outM4A, bitRate: 192_000)
        let readableMono = try AVAudioFile(forReading: outM4A)
        XCTAssertGreaterThan(readableMono.length, 0)
        XCTAssertEqual(readableMono.fileFormat.channelCount, 2)
    }

    func testMixPlayerLoadsAndTracksConfiguration() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vocalWav = dir.appendingPathComponent("vocal_raw.wav")
        let bgmWav = dir.appendingPathComponent("bgm_raw.wav")
        try writeFloatWav(url: vocalWav, channels: 1, frames: 9600)
        try writeFloatWav(url: bgmWav, channels: 2, frames: 9600)

        let player = MacMixPlayer()
        try player.load(vocalURL: vocalWav, bgmURL: bgmWav, alignmentOffsetMs: -12.0)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTime, 0.0, accuracy: 1e-6)
        XCTAssertEqual(player.duration, 0.2, accuracy: 0.01)

        player.setGains(vocal: 0.8, bgm: 0.4)
        player.setAlignmentOffsetMs(20.0)
        XCTAssertEqual(player.duration, 0.22, accuracy: 0.01)
        player.stop()
    }

    func testHostTimeTimelineAlignerLateStartPauseJitterAndPreAnchor() {
        // Apple Silicon 24 MHz mach timebase (125 / 3 ns per tick -> 500 ticks per 48 kHz frame).
        let numer: UInt32 = 125
        let denom: UInt32 = 3
        let ticksPerFrame: UInt64 = 500
        let anchor: UInt64 = 1_000_000_000

        var vocal = HostTimeTimelineAligner(anchorHostTime: anchor, timebaseNumer: numer, timebaseDenom: denom)
        var bgm = HostTimeTimelineAligner(anchorHostTime: anchor, timebaseNumer: numer, timebaseDenom: denom)

        // Vocal runs continuously from t = 0 for 10.0 s (480,000 frames) in 480-frame (10 ms) blocks.
        let totalFrames = 480_000
        let block = 480
        for f in stride(from: 0, to: totalFrames, by: block) {
            let silence = vocal.leadingSilenceFrames(
                hostTime: anchor + UInt64(f) * ticksPerFrame,
                frames: block
            )
            XCTAssertEqual(silence, 0)
        }
        XCTAssertEqual(vocal.emittedFrames, UInt64(totalFrames))

        // Reproduces take-20261218-194307.singee: BGM starts 4.57 s late (219,360 frames),
        // plays 2.0 s (96,000 frames), pauses 2.0 s (96,000 frames), resumes to 10.0 s.
        let lateStartFrames = 219_360
        let firstSegmentFrames = 96_000
        let pauseFrames = 96_000
        let resumeStartFrame = lateStartFrames + firstSegmentFrames + pauseFrames // 411,360

        for f in stride(from: lateStartFrames, to: lateStartFrames + firstSegmentFrames, by: block) {
            let silence = bgm.leadingSilenceFrames(
                hostTime: anchor + UInt64(f) * ticksPerFrame,
                frames: block
            )
            XCTAssertEqual(silence, f == lateStartFrames ? lateStartFrames : 0)
        }

        for f in stride(from: resumeStartFrame, to: totalFrames, by: block) {
            let silence = bgm.leadingSilenceFrames(
                hostTime: anchor + UInt64(f) * ticksPerFrame,
                frames: block
            )
            XCTAssertEqual(silence, f == resumeStartFrame ? pauseFrames : 0)
        }

        XCTAssertEqual(bgm.emittedFrames, vocal.emittedFrames)
        XCTAssertEqual(bgm.emittedFrames, UInt64(totalFrames))
        XCTAssertEqual(vocal.firstResidualMs - bgm.firstResidualMs, 0.0, accuracy: 1e-6)

        // Jitter of 3 ms (144 frames <= 1200) and exact 25 ms boundary (1200 frames) insert 0 silence;
        // 1201 frames exceeds tolerance and pads 1201 frames.
        var jitter = HostTimeTimelineAligner(anchorHostTime: anchor, timebaseNumer: numer, timebaseDenom: denom)
        XCTAssertEqual(jitter.leadingSilenceFrames(hostTime: anchor, frames: 512), 0)
        XCTAssertEqual(jitter.leadingSilenceFrames(hostTime: anchor + (512 + 144) * ticksPerFrame, frames: 512), 0)
        XCTAssertEqual(jitter.leadingSilenceFrames(hostTime: anchor + (1024 + 1200) * ticksPerFrame, frames: 512), 0)
        XCTAssertEqual(jitter.leadingSilenceFrames(hostTime: anchor + (1536 + 1201) * ticksPerFrame, frames: 512), 1201)

        // Zero hostTime appends contiguously without shifting expected frame count for later chunks.
        var zeroTs = HostTimeTimelineAligner(anchorHostTime: anchor, timebaseNumer: numer, timebaseDenom: denom)
        XCTAssertEqual(zeroTs.leadingSilenceFrames(hostTime: anchor, frames: 4096), 0)
        XCTAssertEqual(zeroTs.leadingSilenceFrames(hostTime: 0, frames: 1024), 0)
        XCTAssertEqual(zeroTs.leadingSilenceFrames(hostTime: anchor + 5120 * ticksPerFrame, frames: 512), 0)
        XCTAssertEqual(zeroTs.emittedFrames, 5632)

        // Pre-anchor vocal (-5 ms) + late BGM (+4570 ms) yields tiny -5 ms residual delta, not -4575 ms.
        var preVocal = HostTimeTimelineAligner(anchorHostTime: anchor, timebaseNumer: numer, timebaseDenom: denom)
        var lateBgm = HostTimeTimelineAligner(anchorHostTime: anchor, timebaseNumer: numer, timebaseDenom: denom)
        XCTAssertEqual(preVocal.leadingSilenceFrames(hostTime: anchor - 240 * ticksPerFrame, frames: 128), 0)
        XCTAssertEqual(preVocal.leadingSilenceFrames(hostTime: anchor - 112 * ticksPerFrame, frames: 128), 0)
        XCTAssertEqual(lateBgm.leadingSilenceFrames(hostTime: anchor + 219_360 * ticksPerFrame, frames: 512), 219_360)
        XCTAssertEqual(preVocal.firstResidualMs - lateBgm.firstResidualMs, -5.0, accuracy: 1e-3)
    }

    func testMixPlayerSeekLargeOffsetsAndBoostGains() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vocalWav = dir.appendingPathComponent("vocal_raw.wav")
        let bgmWav = dir.appendingPathComponent("bgm_raw.wav")
        try writeFloatWav(url: vocalWav, channels: 1, frames: 24_000) // 0.5 s
        try writeFloatWav(url: bgmWav, channels: 2, frames: 24_000)   // 0.5 s

        let player = MacMixPlayer()
        defer { player.stop() }
        try player.load(vocalURL: vocalWav, bgmURL: bgmWav, alignmentOffsetMs: 0.0)
        XCTAssertEqual(player.duration, 0.5, accuracy: 1e-3)

        player.seek(to: 0.25)
        XCTAssertEqual(player.currentTime, 0.25, accuracy: 1e-6)
        player.seek(to: -1.0)
        XCTAssertEqual(player.currentTime, 0.0, accuracy: 1e-6)
        player.seek(to: 99.0)
        XCTAssertEqual(player.currentTime, 0.5, accuracy: 1e-3)
        player.seek(to: 0.25)

        // Large negative offset clamps vocal contribution to 0, leaving BGM duration (0.5 s).
        player.setAlignmentOffsetMs(-4570.0)
        XCTAssertEqual(player.duration, 0.5, accuracy: 1e-3)

        // Positive offset extends duration to vocal + offset (0.68 s).
        player.setAlignmentOffsetMs(180.0)
        XCTAssertEqual(player.duration, 0.68, accuracy: 1e-3)

        // Gain boost > 0 dB is retained without clamping to 1.0, and clamped safely to 0...16.
        player.setGains(vocal: 4.0, bgm: 0.5)
        XCTAssertEqual(player.appliedGains.vocal, 4.0, accuracy: 1e-5)
        XCTAssertEqual(player.appliedGains.bgm, 0.5, accuracy: 1e-5)
        player.setGains(vocal: 99.0, bgm: -2.0)
        XCTAssertEqual(player.appliedGains.vocal, 16.0, accuracy: 1e-5)
        XCTAssertEqual(player.appliedGains.bgm, 0.0, accuracy: 1e-5)
        player.setGains(vocal: .nan, bgm: .infinity)
        XCTAssertEqual(player.appliedGains.vocal, 0.0, accuracy: 1e-5)
        XCTAssertEqual(player.appliedGains.bgm, 0.0, accuracy: 1e-5)

        // Exercise live playback, seek, offset retargeting, pause, and stop (if output device exists).
        player.setGains(vocal: 4.0, bgm: 0.5)
        player.seek(to: 0.25)
        player.play()
        if player.isPlaying {
            player.setAlignmentOffsetMs(-4570.0)
            XCTAssertEqual(player.duration, 0.5, accuracy: 1e-3)
            player.setAlignmentOffsetMs(180.0)
            XCTAssertEqual(player.duration, 0.68, accuracy: 1e-3)
            player.seek(to: 0.25)
            XCTAssertTrue(player.isPlaying)
            player.pause()
            XCTAssertFalse(player.isPlaying)
            XCTAssertGreaterThanOrEqual(player.currentTime, 0.25)
            XCTAssertLessThanOrEqual(player.currentTime, 0.68)
        }
        player.stop()
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTime, 0.0, accuracy: 1e-6)

        // Vocal-only load ignores alignment offset for duration.
        try player.load(vocalURL: vocalWav, bgmURL: nil, alignmentOffsetMs: -4570.0)
        XCTAssertEqual(player.duration, 0.5, accuracy: 1e-3)
    }

    func testMixPlayerBusGlueAndTrackSwap() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vocalRaw = dir.appendingPathComponent("vocal_raw.wav")
        let vocalPolished = dir.appendingPathComponent("vocal_polished.wav")
        let bgmRaw = dir.appendingPathComponent("bgm_raw.wav")
        let bgmGlued = dir.appendingPathComponent("bgm_raw_glued.wav")
        let bgmInstGlued = dir.appendingPathComponent("bgm_inst_glued.wav")
        try writeFloatWav(url: vocalRaw, channels: 1, frames: 24_000)
        try writeFloatWav(url: vocalPolished, channels: 2, frames: 24_000)
        try writeFloatWav(url: bgmRaw, channels: 2, frames: 24_000)
        try writeFloatWav(url: bgmGlued, channels: 2, frames: 24_000)
        try writeFloatWav(url: bgmInstGlued, channels: 2, frames: 24_000)

        let player = MacMixPlayer()
        defer { player.stop() }

        try player.load(
            vocalURL: vocalRaw,
            bgmURL: bgmRaw,
            bgmInstURL: nil,
            alignmentOffsetMs: 0.0,
            originalVocalMix: 1.0,
            mixGlue: 0.0
        )
        XCTAssertEqual(player.appliedMixGlue, 0.0, accuracy: 1e-5)

        player.setMixGlue(0.75)
        XCTAssertEqual(player.appliedMixGlue, 0.75, accuracy: 1e-5)
        player.setMixGlue(1.8)
        XCTAssertEqual(player.appliedMixGlue, 1.0, accuracy: 1e-5)
        player.setMixGlue(-0.5)
        XCTAssertEqual(player.appliedMixGlue, 0.0, accuracy: 1e-5)

        player.seek(to: 0.20)
        try player.replaceTracks(
            vocalURL: vocalPolished,
            bgmURL: bgmGlued,
            bgmInstURL: bgmInstGlued,
            mixGlue: 0.65
        )
        XCTAssertEqual(player.currentTime, 0.20, accuracy: 1e-6)
        XCTAssertEqual(player.appliedMixGlue, 0.65, accuracy: 1e-5)
        XCTAssertEqual(player.duration, 0.5, accuracy: 1e-3)

        // Instant dry A/B swap back to uncarved tracks disables bus glue cleanly.
        try player.replaceTracks(
            vocalURL: vocalRaw,
            bgmURL: bgmRaw,
            bgmInstURL: nil,
            mixGlue: 0.0
        )
        XCTAssertEqual(player.currentTime, 0.20, accuracy: 1e-6)
        XCTAssertEqual(player.appliedMixGlue, 0.0, accuracy: 1e-5)
    }

    func testEngineHealthSnapshotTelemetryAndFileLoad() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = MacAudioEngine()
        let health = engine.healthSnapshot()
        XCTAssertGreaterThanOrEqual(health.estimatedRoundTripMs, 0.0)
        XCTAssertTrue(health.estimatedRoundTripMs.isFinite)
        XCTAssertEqual(health.monitoringLockedOff, health.isBuiltInSpeakerOutput)
        XCTAssertEqual(health.tapToMixMs, 0.0)

        let telemetry = engine.telemetry()
        XCTAssertFalse(telemetry.isRecording)
        XCTAssertFalse(telemetry.isMonitoring)
        XCTAssertFalse(telemetry.tapSilentWarning)
        XCTAssertFalse(telemetry.feedbackTripped)
        XCTAssertEqual(telemetry.activeMode, .systemPassthrough)

        let bgmWav = dir.appendingPathComponent("bgm.wav")
        try writeFloatWav(url: bgmWav, channels: 1, frames: 4800)
        let duration = try engine.loadAccompanimentFile(url: bgmWav)
        XCTAssertEqual(duration, 0.1, accuracy: 0.01)

        // Reloading a stereo file safely replaces the previous buffer.
        let bgmStereo = dir.appendingPathComponent("bgm_stereo.wav")
        try writeFloatWav(url: bgmStereo, channels: 2, frames: 9600)
        let duration2 = try engine.loadAccompanimentFile(url: bgmStereo)
        XCTAssertEqual(duration2, 0.2, accuracy: 0.01)

        let missing = dir.appendingPathComponent("does-not-exist.wav")
        XCTAssertThrowsError(try engine.loadAccompanimentFile(url: missing)) { error in
            XCTAssertEqual(error as? MacAudioEngineError, .fileLoadFailed)
        }
    }

    func testEngineManagedMixSelfExclusionDeterministically() throws {
        let engine = MacAudioEngine()

        // Validate current process object registration status in Core Audio.
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = getpid()
        var selfObjID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &selfObjID
        )
        let resolvedSelf = (status == noErr) ? selfObjID : AudioObjectID(kAudioObjectUnknown)

        if resolvedSelf == AudioObjectID(kAudioObjectUnknown) {
            XCTAssertThrowsError(
                try engine.setMode(.systemManagedMix, target: .allSystemExcludingSelf)
            ) { error in
                XCTAssertEqual(error as? MacAudioEngineError, .tapSafety(.selfProcessObjectUnavailable))
            }
        } else {
            XCTAssertThrowsError(
                try engine.setMode(.systemManagedMix, target: .specificApp(resolvedSelf))
            ) { error in
                XCTAssertEqual(error as? MacAudioEngineError, .tapSafety(.selfProcessInTargetList))
            }
            try engine.setMode(.systemManagedMix, target: .allSystemExcludingSelf)
            XCTAssertEqual(engine.telemetry().activeMode, .systemManagedMix)
        }

        // Switching to filePlayback and systemPassthrough while idle always succeeds.
        try engine.setMode(.filePlayback, target: .allSystemExcludingSelf)
        XCTAssertEqual(engine.telemetry().activeMode, .filePlayback)
        try engine.setMode(.systemPassthrough, target: .allSystemExcludingSelf)
        XCTAssertEqual(engine.telemetry().activeMode, .systemPassthrough)
    }

    func testAppleMixPlayerCoreUnloadGainDbAndStartHook() throws {
        let dir1 = try makeTempDir()
        let dir2 = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }

        let vocalWav1 = dir1.appendingPathComponent("vocal_raw.wav")
        let bgmWav1 = dir1.appendingPathComponent("bgm_raw.wav")
        let vocalWav2 = dir2.appendingPathComponent("vocal_raw.wav")
        try writeFloatWav(url: vocalWav1, channels: 1, frames: 24_000)
        try writeFloatWav(url: bgmWav1, channels: 2, frames: 24_000)
        try writeFloatWav(url: vocalWav2, channels: 1, frames: 48_000)

        let hookLock = NSLock()
        nonisolated(unsafe) var hookCalls = 0
        let core = AppleMixPlayerCore(
            skipZeroLengthAuxiliaryFiles: true,
            onBeforeEngineStart: {
                hookLock.lock()
                hookCalls += 1
                hookLock.unlock()
            }
        )
        defer { core.unload() }

        try core.load(vocalURL: vocalWav1, bgmURL: bgmWav1, alignmentOffsetMs: 0.0)
        XCTAssertEqual(core.duration, 0.5, accuracy: 1e-3)

        core.setVocalGainDb(6.0)
        core.setBgmGainDb(-6.0)
        XCTAssertEqual(core.appliedGains.vocal, powf(10.0, 6.0 / 20.0), accuracy: 1e-4)
        XCTAssertEqual(core.appliedGains.bgm, powf(10.0, -6.0 / 20.0), accuracy: 1e-4)

        core.setVocalGainDb(-60.0)
        core.setBgmGainDb(.nan)
        XCTAssertEqual(core.appliedGains.vocal, 0.0, accuracy: 1e-6)
        XCTAssertEqual(core.appliedGains.bgm, 0.0, accuracy: 1e-6)

        core.seek(to: 0.2)
        XCTAssertEqual(core.currentTime, 0.2, accuracy: 1e-6)
        core.play()
        hookLock.lock()
        let observedCalls = hookCalls
        hookLock.unlock()
        XCTAssertEqual(observedCalls, 1)

        // unload() releases AVAudioFile handles and clears duration/position cleanly.
        core.unload()
        XCTAssertFalse(core.isPlaying)
        XCTAssertEqual(core.duration, 0.0, accuracy: 1e-6)
        XCTAssertEqual(core.currentTime, 0.0, accuracy: 1e-6)

        try FileManager.default.removeItem(at: dir1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir1.path))

        // Player remains reusable after unload().
        try core.load(vocalURL: vocalWav2, bgmURL: nil)
        XCTAssertEqual(core.duration, 1.0, accuracy: 1e-3)
    }

    func testAppleMixPlayerCoreMaintainsMaximumFramesToRenderCapacity() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vocalRaw = dir.appendingPathComponent("vocal_raw.wav")
        let vocalClean = dir.appendingPathComponent("vocal_clean.wav")
        let bgmRaw = dir.appendingPathComponent("bgm_raw.wav")
        let bgmInst = dir.appendingPathComponent("bgm_inst.wav")
        try writeFloatWav(url: vocalRaw, channels: 1, frames: 24_000)
        try writeFloatWav(url: vocalClean, channels: 1, frames: 24_000)
        try writeFloatWav(url: bgmRaw, channels: 2, frames: 24_000)
        try writeFloatWav(url: bgmInst, channels: 2, frames: 24_000)

        let core = AppleMixPlayerCore()
        defer { core.unload() }

        XCTAssertGreaterThanOrEqual(core.minimumConfiguredMaxFramesToRender, 4_096)

        try core.load(vocalURL: vocalRaw, bgmURL: bgmRaw, bgmInstURL: bgmInst)
        XCTAssertGreaterThanOrEqual(core.minimumConfiguredMaxFramesToRender, 4_096)

        try core.replaceVocalTrack(url: vocalClean)
        XCTAssertGreaterThanOrEqual(core.minimumConfiguredMaxFramesToRender, 4_096)

        try core.replaceTracks(vocalURL: vocalRaw, bgmURL: bgmRaw, bgmInstURL: nil, mixGlue: 0.5)
        XCTAssertGreaterThanOrEqual(core.minimumConfiguredMaxFramesToRender, 4_096)

        core.play()
        core.pause()
        core.stop()
        core.unload()

        try core.load(vocalURL: vocalRaw, bgmURL: bgmRaw, bgmInstURL: bgmInst)
        XCTAssertGreaterThanOrEqual(core.minimumConfiguredMaxFramesToRender, 4_096)
    }

    func testAppleMixPlayerCoreStartsCleanlyAfterOutputBufferFrameSizeTransition() throws {
        guard let outID = MacAudioHardware.defaultOutputDeviceID() else {
            return
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let vocalRaw = dir.appendingPathComponent("vocal_raw.wav")
        let bgmRaw = dir.appendingPathComponent("bgm_raw.wav")
        let bgmInst = dir.appendingPathComponent("bgm_inst.wav")
        try writeFloatWav(url: vocalRaw, channels: 1, frames: 48_000)
        try writeFloatWav(url: bgmRaw, channels: 2, frames: 48_000)
        try writeFloatWav(url: bgmInst, channels: 2, frames: 48_000)

        let origFrames = MacAudioHardware.bufferFrameSize(
            deviceID: outID,
            scope: kAudioObjectPropertyScopeOutput
        )
        defer {
            MacAudioHardware.setPreferredBufferFrameSize(
                deviceID: outID,
                scope: kAudioObjectPropertyScopeOutput,
                frames: origFrames
            )
        }

        let core = AppleMixPlayerCore()
        defer { core.unload() }

        // 1. Simulate monitoring/recording lowering output HAL buffer size to 128 frames.
        MacAudioHardware.setPreferredBufferFrameSize(
            deviceID: outID,
            scope: kAudioObjectPropertyScopeOutput,
            frames: MacAudioHardware.preferredBufferFrames
        )

        // 2. Load and prepare mix player while monitoring is active.
        try core.load(vocalURL: vocalRaw, bgmURL: bgmRaw, bgmInstURL: bgmInst)

        // 3. Simulate stopMonitoring() restoring output HAL buffer size to >= 512 right before play().
        MacAudioHardware.setPreferredBufferFrameSize(
            deviceID: outID,
            scope: kAudioObjectPropertyScopeOutput,
            frames: max(origFrames, 512)
        )
        usleep(25_000)

        // 4. First play() after HAL buffer restore must re-prepare cleanly without -10867.
        core.play()
        XCTAssertTrue(core.isPlaying)
        XCTAssertGreaterThanOrEqual(core.minimumConfiguredMaxFramesToRender, 4_096)

        core.pause()
        XCTAssertFalse(core.isPlaying)
        core.play()
        XCTAssertTrue(core.isPlaying)
        core.stop()
        XCTAssertFalse(core.isPlaying)
    }

    func testAppleAudioExporterTranscodeWavToM4A() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stereoWav = dir.appendingPathComponent("mix.wav")
        let outM4A = dir.appendingPathComponent("exports/mix.m4a")
        try writeFloatWav(url: stereoWav, channels: 2, frames: 24_000)

        try AppleAudioExporter.transcodeWavToM4A(wavURL: stereoWav, outputURL: outM4A)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outM4A.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: outM4A.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(size, 1_024)
    }

    func testSG016HostTimeTimelineAlignerCompensatesPositiveAndNegativeClockDriftAndDistinguishesLateStartAndDropouts() {
        let numer: UInt32 = 125
        let denom: UInt32 = 3
        let ticksPerFrame: Double = 500.0
        let anchor: UInt64 = 10_000_000_000
        let totalDurationSec = 180.0
        let nominalTotalFrames = Int(totalDurationSec * 48_000.0) // 8,640,000 frames
        let blockFrames = 480 // 10 ms @ 48 kHz
        let monoChunk = Array(repeating: Float(0.25), count: blockFrames)

        // 1. Test 0, +100, -100, +200, -200 ppm clock skew across 180 seconds.
        for ppm in [0.0, 100.0, -100.0, 200.0, -200.0] {
            var refAligner = HostTimeTimelineAligner(anchorHostTime: anchor, timebaseNumer: numer, timebaseDenom: denom)
            var skewAligner = HostTimeTimelineAligner(anchorHostTime: anchor, timebaseNumer: numer, timebaseDenom: denom)

            let refBlocks = nominalTotalFrames / blockFrames
            for idx in 0..<refBlocks {
                let hostTime = anchor + UInt64(idx * blockFrames) * UInt64(ticksPerFrame)
                let res = refAligner.alignMonoChunk(monoChunk[...], hostTime: hostTime)
                XCTAssertEqual(res.leadingSilenceFrames, 0)
            }

            let skewRateMultiplier = 1.0 + (ppm * 1e-6)
            let skewTotalRawFrames = Int((Double(nominalTotalFrames) * skewRateMultiplier).rounded())
            let skewBlocks = skewTotalRawFrames / blockFrames
            var sawInsert = false
            var sawDrop = false
            for idx in 0..<skewBlocks {
                let hostFrames = Double(idx * blockFrames) / skewRateMultiplier
                let hostTime = anchor + UInt64((hostFrames * ticksPerFrame).rounded())
                let res = skewAligner.alignMonoChunk(monoChunk[...], hostTime: hostTime)
                XCTAssertEqual(res.leadingSilenceFrames, 0, "Continuous \(ppm) ppm drift must not trigger silence gap")
                if res.kind == .clockDriftInsert { sawInsert = true }
                if res.kind == .clockDriftDrop { sawDrop = true }
            }

            // Expected host timeline covered by skewBlocks chunks:
            let skewCoveredHostFrames = Int((Double(skewBlocks * blockFrames) / skewRateMultiplier).rounded())
            let residual = abs(Int64(skewAligner.emittedFrames) - Int64(skewCoveredHostFrames))
            XCTAssertLessThanOrEqual(
                residual,
                24,
                "180 s residual at \(ppm) ppm exceeded 24 frames (0.5 ms): got \(residual)"
            )
            XCTAssertEqual(Int64(refAligner.emittedFrames), Int64(nominalTotalFrames))
            if ppm < 0 {
                XCTAssertTrue(sawInsert, "Negative clock drift (\(ppm) ppm) must insert drift frames")
            } else if ppm > 0 {
                XCTAssertTrue(sawDrop, "Positive clock drift (\(ppm) ppm) must drop drift frames")
            }
        }

        // 2. Verify 200 ms late start (9,600 frames) and 100 ms burst dropout (4,800 frames) are classified and padded accurately.
        var burst = HostTimeTimelineAligner(anchorHostTime: anchor, timebaseNumer: numer, timebaseDenom: denom)
        let lateFrames = 9_600 // 200 ms
        let r0 = burst.alignMonoChunk(monoChunk[...], hostTime: anchor + UInt64(lateFrames) * UInt64(ticksPerFrame))
        XCTAssertEqual(r0.leadingSilenceFrames, lateFrames)
        XCTAssertEqual(r0.kind, .initialLateStart)

        let r1 = burst.alignMonoChunk(monoChunk[...], hostTime: anchor + UInt64(lateFrames + blockFrames) * UInt64(ticksPerFrame))
        XCTAssertEqual(r1.leadingSilenceFrames, 0)
        XCTAssertEqual(r1.kind, .nominal)

        let holeFrames = 4_800 // 100 ms
        let r2 = burst.alignMonoChunk(
            monoChunk[...],
            hostTime: anchor + UInt64(lateFrames + blockFrames * 2 + holeFrames) * UInt64(ticksPerFrame)
        )
        XCTAssertEqual(r2.leadingSilenceFrames, holeFrames)
        XCTAssertEqual(r2.kind, .burstDropout)
        XCTAssertEqual(abs(burst.estimatedDriftPpm), 0.0, accuracy: 5.0)
    }

    func testSG019FeedbackProtectionTripsOnSustainedNarrowbandSineAndIgnoresBriefMusicalTransients() {
        // 1. Sustained 1 kHz sine @ amplitude 0.9 with 2.0x monitor gain (repeated zero-crossings).
        do {
            let h = RTTestHarness()
            singee_rt_ctx_set_monitor_enabled(h.ctx, true)
            singee_rt_ctx_set_vocal_monitor_gain(h.ctx, 2.0)
            singee_rt_ctx_set_fade_gain_target(h.ctx, 1.0)
            singee_rt_ctx_snap_gains(h.ctx)

            let blockFrames = 256
            var trippedAtFrame: Int? = nil
            var out = Array(repeating: Float(0), count: blockFrames * 2)
            for blockIdx in 0..<(48_000 / blockFrames) {
                var mic = [Float](repeating: 0, count: blockFrames)
                let base = blockIdx * blockFrames
                for i in 0..<blockFrames {
                    mic[i] = 0.9 * sinf(2.0 * Float.pi * 1_000.0 * Float(base + i) / 48_000.0)
                }
                _ = singee_rt_ctx_push_mic_to_out(h.ctx, mic, UInt32(blockFrames))
                singee_rt_process_output_block(h.ctx, &out, UInt32(blockFrames))
                if trippedAtFrame == nil && singee_rt_ctx_is_emergency_muted(h.ctx) {
                    trippedAtFrame = base + blockFrames
                }
            }
            XCTAssertNotNil(trippedAtFrame, "Sustained 1 kHz overdriven sine must trip emergency mute")
            XCTAssertLessThan(trippedAtFrame ?? 48_000, 4_800, "1 kHz feedback howl should trip within 100 ms")
            var meters = SingeeRTMeterSnapshot()
            singee_rt_ctx_read_and_reset_meters(h.ctx, &meters)
            XCTAssertEqual(meters.feedback_trip_count, 1)
            XCTAssertEqual(meters.emergency_muted, 1)
        }

        // 2. Dynamic normal music/vocals (3 seconds) with brief 10 ms loud peaks every 250 ms must NOT false-trip.
        do {
            let h = RTTestHarness()
            singee_rt_ctx_set_monitor_enabled(h.ctx, true)
            singee_rt_ctx_set_vocal_monitor_gain(h.ctx, 1.0)
            singee_rt_ctx_set_fade_gain_target(h.ctx, 1.0)
            singee_rt_ctx_snap_gains(h.ctx)

            let blockFrames = 256
            var out = Array(repeating: Float(0), count: blockFrames * 2)
            for blockIdx in 0..<(48_000 * 3 / blockFrames) {
                var mic = [Float](repeating: 0, count: blockFrames)
                let base = blockIdx * blockFrames
                for i in 0..<blockFrames {
                    let frame = base + i
                    let posInBeat = frame % 12_000 // every 250 ms
                    let amp: Float = posInBeat < 480 ? 0.96 : 0.45 // 10 ms loud transient, 240 ms normal headroom
                    let t = Float(frame) / 48_000.0
                    mic[i] = amp * (0.7 * sinf(2.0 * Float.pi * 330.0 * t) + 0.3 * sinf(2.0 * Float.pi * 660.0 * t))
                }
                _ = singee_rt_ctx_push_mic_to_out(h.ctx, mic, UInt32(blockFrames))
                singee_rt_process_output_block(h.ctx, &out, UInt32(blockFrames))
            }
            XCTAssertFalse(singee_rt_ctx_is_emergency_muted(h.ctx), "Brief musical transients must not false-trip feedback mute")
        }
    }

    func testSG020LoadAccompanimentFileRetainsOldBufferOnQuiescenceTimeoutAndReclaimsOnceQuiescent() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavA = dir.appendingPathComponent("song_a.wav")
        let wavB = dir.appendingPathComponent("song_b.wav")
        let wavC = dir.appendingPathComponent("song_c.wav")
        try writeFloatWav(url: wavA, channels: 2, frames: 2_400, constantAmplitude: 0.125)
        try writeFloatWav(url: wavB, channels: 2, frames: 2_400, constantAmplitude: 0.25)
        try writeFloatWav(url: wavC, channels: 2, frames: 2_400, constantAmplitude: 0.5)

        let engine = MacAudioEngine()
        var simulateInFlight = false
        engine.outputCallbackInFlightOverrideForTesting = { simulateInFlight }

        // Load song A while quiescent.
        _ = try engine.loadAccompanimentFile(url: wavA)
        XCTAssertEqual(engine.loadedFileBgmPreviewSampleForTesting() ?? -1, 0.125, accuracy: 1e-4)
        XCTAssertEqual(engine.retiredFileBgmBufferCountForTesting, 0)

        // Simulate blocked/in-flight output callback across consecutive song changes: old buffers must be retained, not UAF-freed.
        simulateInFlight = true
        _ = try engine.loadAccompanimentFile(url: wavB)
        XCTAssertEqual(engine.loadedFileBgmPreviewSampleForTesting() ?? -1, 0.25, accuracy: 1e-4)
        XCTAssertEqual(engine.retiredFileBgmBufferCountForTesting, 1)

        _ = try engine.loadAccompanimentFile(url: wavC)
        XCTAssertEqual(engine.loadedFileBgmPreviewSampleForTesting() ?? -1, 0.5, accuracy: 1e-4)
        XCTAssertEqual(engine.retiredFileBgmBufferCountForTesting, 2)

        // Once output callback becomes quiescent, next load or unload reclaims all retired buffers cleanly.
        simulateInFlight = false
        engine.unloadAccompanimentFile()
        XCTAssertNil(engine.loadedFileBgmPreviewSampleForTesting())
        XCTAssertFalse(engine.hasLoadedAccompanimentFile)
        XCTAssertEqual(engine.retiredFileBgmBufferCountForTesting, 0)
    }
}
#endif
