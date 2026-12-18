// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AudioToolbox
import AVFAudio
import Darwin
import Foundation

/// Synchronized dual-track preview player for `vocal_raw.wav` and optional `bgm_raw.wav`
/// backed by a single `AVAudioEngine` for sample-accurate start alignment, fast seeking,
/// and lossless `> 0 dB` boost (up to `+24 dB`) protected by an output peak limiter.
///
/// Matches `singee-project::export_mix_wav` alignment: `vocal[m]` aligns with `bgm[m + offset]`
/// (`vocalPos = timeline - offset`, `bgmPos = timeline`). A negative `alignmentOffsetMs`
/// (e.g. `-(d_in + d_out)`) skips ahead in `vocal_raw.wav` to compensate for capture latency.
public final class MacMixPlayer: @unchecked Sendable {
    private static let startLeadNs: UInt64 = 35_000_000 // 35 ms shared start lead-in
    private static let maxLinearGain: Float = 16.0      // ~+24.08 dB
    private static let limiterCeilingLinear: Float = powf(10.0, -1.0 / 20.0) // -1.0 dBFS

    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private let vocalNode = AVAudioPlayerNode()
    private let bgmNode = AVAudioPlayerNode()
    private let mixNode = AVAudioMixerNode()
    private let limiterNode: AVAudioUnitEffect?
    private let timebaseNumer: UInt32
    private let timebaseDenom: UInt32

    private var vocalFile: AVAudioFile?
    private var bgmFile: AVAudioFile?
    private var alignmentOffsetMs: Double = 0.0
    private var vocalGainLinear: Float = 1.0
    private var bgmGainLinear: Float = 1.0
    private var anchorTimelineTime: TimeInterval = 0.0
    private var scheduledStartHostTime: UInt64?
    private var playing: Bool = false

    public init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebaseNumer = info.numer == 0 ? 1 : info.numer
        timebaseDenom = max(info.denom, 1)

        engine.attach(vocalNode)
        engine.attach(bgmNode)
        engine.attach(mixNode)

        var limiterDesc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let busFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)
        if AudioComponentFindNext(nil, &limiterDesc) != nil {
            let limiter = AVAudioUnitEffect(audioComponentDescription: limiterDesc)
            limiter.withAudioUnit { au in
                _ = AudioUnitSetParameter(au, kLimiterParam_AttackTime, kAudioUnitScope_Global, 0, 0.003, 0)
                _ = AudioUnitSetParameter(au, kLimiterParam_DecayTime, kAudioUnitScope_Global, 0, 0.050, 0)
                _ = AudioUnitSetParameter(au, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, 0.0, 0)
            }
            engine.attach(limiter)
            do {
                try engine.connectNode(mixNode, to: limiter, format: busFormat)
                try engine.connectNode(limiter, to: engine.mainMixerNode, format: busFormat)
                engine.mainMixerNode.outputVolume = Self.limiterCeilingLinear
                limiterNode = limiter
            } catch {
                engine.detach(limiter)
                try? engine.connectNode(mixNode, to: engine.mainMixerNode, format: busFormat)
                limiterNode = nil
            }
        } else {
            try? engine.connectNode(mixNode, to: engine.mainMixerNode, format: busFormat)
            limiterNode = nil
        }

        vocalNode.volume = vocalGainLinear
        bgmNode.volume = bgmGainLinear
    }

    deinit {
        stop()
    }

    public func load(
        vocalURL: URL,
        bgmURL: URL?,
        alignmentOffsetMs: Double = 0.0
    ) throws {
        let vocal = try AVAudioFile(forReading: vocalURL)
        let bgm: AVAudioFile? = try bgmURL.map { try AVAudioFile(forReading: $0) }

        lock.lock()
        defer { lock.unlock() }

        stopNodesLocked()
        if engine.isRunning {
            engine.stop()
        }
        self.vocalFile = nil
        self.bgmFile = nil
        self.anchorTimelineTime = 0.0
        self.scheduledStartHostTime = nil
        self.playing = false
        engine.disconnectNodeOutput(vocalNode)
        engine.disconnectNodeOutput(bgmNode)

        try engine.connectNode(vocalNode, to: mixNode, format: vocal.processingFormat)
        if let bgm {
            try engine.connectNode(bgmNode, to: mixNode, format: bgm.processingFormat)
        }
        limiterNode?.reset()

        self.vocalFile = vocal
        self.bgmFile = bgm
        self.alignmentOffsetMs = alignmentOffsetMs.isFinite ? alignmentOffsetMs : 0.0
        vocalNode.volume = clampVolume(vocalGainLinear)
        bgmNode.volume = clampVolume(bgmGainLinear)
        engine.prepare()
    }

    public func setGains(vocal: Float, bgm: Float) {
        lock.lock()
        defer { lock.unlock() }
        vocalGainLinear = clampVolume(vocal.isFinite ? vocal : 0.0)
        bgmGainLinear = clampVolume(bgm.isFinite ? bgm : 0.0)
        vocalNode.volume = vocalGainLinear
        bgmNode.volume = bgmGainLinear
    }

    public func setAlignmentOffsetMs(_ offsetMs: Double) {
        lock.lock()
        defer { lock.unlock() }
        let sanitized = offsetMs.isFinite ? offsetMs : 0.0
        if abs(sanitized - alignmentOffsetMs) < 0.001 {
            return
        }
        let wasPlaying = isPlayingLocked()
        let resumeTime = wasPlaying ? currentTimeLocked() : anchorTimelineTime
        alignmentOffsetMs = sanitized
        let updatedTotal = durationLocked()
        if wasPlaying {
            if resumeTime >= updatedTotal {
                finishPlaybackLocked(at: updatedTotal)
            } else {
                schedulePlaybackLocked(from: resumeTime)
            }
        } else {
            anchorTimelineTime = min(updatedTotal, max(0.0, resumeTime))
        }
    }

    public func seek(to time: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        guard vocalFile != nil else { return }
        let total = durationLocked()
        let sanitized = time.isFinite ? time : 0.0
        let clamped = min(total, max(0.0, sanitized))
        let wasPlaying = isPlayingLocked()
        if wasPlaying {
            if clamped >= total {
                finishPlaybackLocked(at: total)
            } else {
                schedulePlaybackLocked(from: clamped)
            }
        } else {
            stopNodesLocked()
            anchorTimelineTime = clamped
            scheduledStartHostTime = nil
            playing = false
        }
    }

    public func play() {
        lock.lock()
        defer { lock.unlock() }
        guard !isPlayingLocked(), vocalFile != nil else { return }
        let total = durationLocked()
        guard total > 0.0 else { return }
        if anchorTimelineTime >= total {
            anchorTimelineTime = 0.0
        }
        schedulePlaybackLocked(from: anchorTimelineTime)
    }

    public func pause() {
        lock.lock()
        defer { lock.unlock() }
        if isPlayingLocked() {
            anchorTimelineTime = currentTimeLocked()
        }
        stopNodesLocked()
        if engine.isRunning {
            engine.pause()
        }
        scheduledStartHostTime = nil
        playing = false
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopNodesLocked()
        if engine.isRunning {
            engine.stop()
        }
        anchorTimelineTime = 0.0
        scheduledStartHostTime = nil
        playing = false
    }

    public var isPlaying: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPlayingLocked()
    }

    public var currentTime: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return currentTimeLocked()
    }

    public var duration: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return durationLocked()
    }

    // Exposed internally for unit tests verifying > 0 dB gain retention and engine wiring.
    internal var appliedGains: (vocal: Float, bgm: Float) {
        lock.lock()
        defer { lock.unlock() }
        return (vocalNode.volume, bgmNode.volume)
    }

    // MARK: - Helpers (caller holds lock)

    private func stopNodesLocked() {
        vocalNode.stop()
        bgmNode.stop()
    }

    private func finishPlaybackLocked(at time: TimeInterval) {
        stopNodesLocked()
        if engine.isRunning {
            engine.pause()
        }
        anchorTimelineTime = time
        scheduledStartHostTime = nil
        playing = false
    }

    private func isPlayingLocked() -> Bool {
        guard playing else { return false }
        _ = currentTimeLocked()
        return playing
    }

    private func durationLocked() -> TimeInterval {
        guard let vocal = vocalFile else { return 0.0 }
        let vocalDuration = Self.fileDuration(vocal)
        if let bgm = bgmFile {
            let offsetSec = alignmentOffsetMs / 1000.0
            let bgmDuration = Self.fileDuration(bgm)
            return max(0.0, max(vocalDuration + offsetSec, bgmDuration))
        }
        return vocalDuration
    }

    private func currentTimeLocked() -> TimeInterval {
        let total = durationLocked()
        guard vocalFile != nil else { return 0.0 }
        guard playing, let startHost = scheduledStartHostTime else {
            return min(total, max(0.0, anchorTimelineTime))
        }
        let now = mach_absolute_time()
        if now <= startHost {
            return min(total, max(0.0, anchorTimelineTime))
        }
        let elapsed = hostTicksToSeconds(now - startHost)
        let position = anchorTimelineTime + elapsed
        if position >= total {
            finishPlaybackLocked(at: total)
            return total
        }
        return max(0.0, position)
    }

    private func schedulePlaybackLocked(from timelineTime: TimeInterval) {
        guard let vocal = vocalFile else {
            playing = false
            scheduledStartHostTime = nil
            return
        }

        stopNodesLocked()
        let clampedTimeline = max(0.0, timelineTime)
        let offsetSec = bgmFile != nil ? (alignmentOffsetMs / 1000.0) : 0.0

        let vocalPosSec = clampedTimeline - offsetSec
        let vocalDuration = Self.fileDuration(vocal)
        let bgmDuration = bgmFile.map(Self.fileDuration) ?? 0.0
        let canPlayVocal = vocal.length > 0 && vocalPosSec < vocalDuration
        let canPlayBgm = (bgmFile?.length ?? 0) > 0 && clampedTimeline < bgmDuration

        guard canPlayVocal || canPlayBgm else {
            anchorTimelineTime = min(durationLocked(), clampedTimeline)
            scheduledStartHostTime = nil
            playing = false
            return
        }

        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                anchorTimelineTime = min(durationLocked(), clampedTimeline)
                scheduledStartHostTime = nil
                playing = false
                return
            }
        }

        let startHostTime = mach_absolute_time() &+ nanosecondsToHostTicks(Self.startLeadNs)
        var startedAny = false

        if canPlayVocal {
            startedAny = scheduleTrack(
                node: vocalNode,
                file: vocal,
                trackPosSec: vocalPosSec,
                baseStartHostTime: startHostTime
            ) || startedAny
        }

        if let bgm = bgmFile, canPlayBgm {
            startedAny = scheduleTrack(
                node: bgmNode,
                file: bgm,
                trackPosSec: clampedTimeline,
                baseStartHostTime: startHostTime
            ) || startedAny
        }

        if startedAny {
            anchorTimelineTime = clampedTimeline
            scheduledStartHostTime = startHostTime
            playing = true
        } else {
            anchorTimelineTime = min(durationLocked(), clampedTimeline)
            scheduledStartHostTime = nil
            playing = false
        }
    }

    private func scheduleTrack(
        node: AVAudioPlayerNode,
        file: AVAudioFile,
        trackPosSec: TimeInterval,
        baseStartHostTime: UInt64
    ) -> Bool {
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0, file.length > 0 else { return false }

        if trackPosSec >= 0.0 {
            let startFrame = AVAudioFramePosition((trackPosSec * sampleRate).rounded())
            guard startFrame >= 0, startFrame < file.length else { return false }
            let remaining = file.length - startFrame
            let frameCount = AVAudioFrameCount(min(remaining, Int64(UInt32.max)))
            guard frameCount > 0 else { return false }
            node.scheduleSegment(
                file,
                startingFrame: startFrame,
                frameCount: frameCount,
                at: nil
            )
            do {
                try node.playAudio(at: AVAudioTime(hostTime: baseStartHostTime))
                return true
            } catch {
                return false
            }
        } else {
            let frameCount = AVAudioFrameCount(min(file.length, Int64(UInt32.max)))
            guard frameCount > 0 else { return false }
            let delayTicks = secondsToHostTicks(-trackPosSec)
            node.scheduleSegment(
                file,
                startingFrame: 0,
                frameCount: frameCount,
                at: nil
            )
            do {
                try node.playAudio(at: AVAudioTime(hostTime: baseStartHostTime &+ delayTicks))
                return true
            } catch {
                return false
            }
        }
    }

    private static func fileDuration(_ file: AVAudioFile) -> TimeInterval {
        let sr = file.processingFormat.sampleRate
        guard sr > 0, file.length > 0 else { return 0.0 }
        return Double(file.length) / sr
    }

    private func nanosecondsToHostTicks(_ ns: UInt64) -> UInt64 {
        let ticks = (Double(ns) * Double(timebaseDenom)) / Double(timebaseNumer)
        guard ticks.isFinite, ticks > 0 else { return 0 }
        return UInt64(min(ticks.rounded(.up), Double(UInt64.max / 4)))
    }

    private func secondsToHostTicks(_ seconds: TimeInterval) -> UInt64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let ns = seconds * 1_000_000_000.0
        let ticks = (ns * Double(timebaseDenom)) / Double(timebaseNumer)
        guard ticks.isFinite, ticks > 0 else { return 0 }
        return UInt64(min(ticks.rounded(), Double(UInt64.max / 4)))
    }

    private func hostTicksToSeconds(_ ticks: UInt64) -> TimeInterval {
        let ns = (Double(ticks) * Double(timebaseNumer)) / Double(timebaseDenom)
        return ns / 1_000_000_000.0
    }

    private func clampVolume(_ gain: Float) -> Float {
        max(0.0, min(gain, Self.maxLinearGain))
    }
}
#endif
