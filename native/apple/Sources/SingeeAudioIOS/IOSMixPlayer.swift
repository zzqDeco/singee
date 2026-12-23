// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import AudioToolbox
import AVFAudio
import Darwin
import Foundation

/// Synchronized multi-track preview player for `vocal_raw.wav`, optional `bgm_raw.wav`,
/// and optional separated `bgm_inst.wav` backed by a single `AVAudioEngine` on iOS 27.
///
/// Mirrors `MacMixPlayer` alignment (`vocal[m]` aligns with `bgm[m + offset]`, so negative
/// `alignmentOffsetMs` skips ahead in vocal to compensate for capture latency) and protects
/// output headroom with a `-1.0 dBFS` `kAudioUnitSubType_PeakLimiter`.
public final class IOSMixPlayer: @unchecked Sendable {
    private static let startLeadNs: UInt64 = 35_000_000 // 35 ms shared start lead-in
    private static let maxLinearGain: Float = 16.0      // ~+24.08 dB
    private static let minGainDb: Double = -60.0
    private static let maxGainDb: Double = 24.0
    private static let limiterCeilingLinear: Float = powf(10.0, -1.0 / 20.0) // -1.0 dBFS

    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private let vocalNode = AVAudioPlayerNode()
    private let bgmNode = AVAudioPlayerNode()
    private let bgmInstNode = AVAudioPlayerNode()
    private let mixNode = AVAudioMixerNode()
    private let busGlueNode: AVAudioUnitEffect?
    private let limiterNode: AVAudioUnitEffect?
    private let timebaseNumer: UInt32
    private let timebaseDenom: UInt32

    private var vocalFile: AVAudioFile?
    private var bgmFile: AVAudioFile?
    private var bgmInstFile: AVAudioFile?
    private var alignmentOffsetMs: Double = 0.0
    private var vocalGainLinear: Float = 1.0
    private var bgmGainLinear: Float = 1.0
    private var originalVocalMix: Float = 1.0
    private var mixGlueAmount: Float = 0.0
    private var anchorTimelineTime: TimeInterval = 0.0
    private var scheduledStartHostTime: UInt64?
    private var playing: Bool = false
    private var observerTokens: [NSObjectProtocol] = []

    public init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebaseNumer = info.numer == 0 ? 1 : info.numer
        timebaseDenom = max(info.denom, 1)

        engine.attach(vocalNode)
        engine.attach(bgmNode)
        engine.attach(bgmInstNode)
        engine.attach(mixNode)

        var glueDesc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_DynamicsProcessor,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        var limiterDesc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let busFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)

        var attachedGlue: AVAudioUnitEffect?
        var upstreamNode: AVAudioNode = mixNode
        if AudioComponentFindNext(nil, &glueDesc) != nil {
            let glue = AVAudioUnitEffect(audioComponentDescription: glueDesc)
            engine.attach(glue)
            do {
                try engine.connectNode(mixNode, to: glue, format: busFormat)
                attachedGlue = glue
                upstreamNode = glue
            } catch {
                engine.detach(glue)
            }
        }
        busGlueNode = attachedGlue

        if AudioComponentFindNext(nil, &limiterDesc) != nil {
            let limiter = AVAudioUnitEffect(audioComponentDescription: limiterDesc)
            limiter.withAudioUnit { au in
                _ = AudioUnitSetParameter(au, kLimiterParam_AttackTime, kAudioUnitScope_Global, 0, 0.003, 0)
                _ = AudioUnitSetParameter(au, kLimiterParam_DecayTime, kAudioUnitScope_Global, 0, 0.050, 0)
                _ = AudioUnitSetParameter(au, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, 0.0, 0)
            }
            engine.attach(limiter)
            do {
                try engine.connectNode(upstreamNode, to: limiter, format: busFormat)
                try engine.connectNode(limiter, to: engine.mainMixerNode, format: busFormat)
                engine.mainMixerNode.outputVolume = Self.limiterCeilingLinear
                limiterNode = limiter
            } catch {
                engine.detach(limiter)
                try? engine.connectNode(upstreamNode, to: engine.mainMixerNode, format: busFormat)
                limiterNode = nil
            }
        } else {
            try? engine.connectNode(upstreamNode, to: engine.mainMixerNode, format: busFormat)
            limiterNode = nil
        }

        applyVolumesLocked()
        applyMixGlueLocked()
        installSessionObservers()
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
        stop()
    }

    public func load(
        vocalURL: URL,
        bgmURL: URL?,
        bgmInstURL: URL? = nil,
        alignmentOffsetMs: Double = 0.0,
        originalVocalMix: Float = 1.0,
        mixGlue: Float = 0.0
    ) throws {
        let vocal = try AVAudioFile(forReading: vocalURL)
        let bgm: AVAudioFile? = try bgmURL.flatMap { url in
            let file = try AVAudioFile(forReading: url)
            return file.length > 0 ? file : nil
        }
        let bgmInst: AVAudioFile? = try bgmInstURL.flatMap { url in
            let file = try AVAudioFile(forReading: url)
            return file.length > 0 ? file : nil
        }

        lock.lock()
        defer { lock.unlock() }

        stopNodesLocked()
        if engine.isRunning {
            engine.stop()
        }
        self.vocalFile = nil
        self.bgmFile = nil
        self.bgmInstFile = nil
        self.anchorTimelineTime = 0.0
        self.scheduledStartHostTime = nil
        self.playing = false
        engine.disconnectNodeOutput(vocalNode)
        engine.disconnectNodeOutput(bgmNode)
        engine.disconnectNodeOutput(bgmInstNode)

        try engine.connectNode(vocalNode, to: mixNode, format: vocal.processingFormat)
        if let bgm {
            try engine.connectNode(bgmNode, to: mixNode, format: bgm.processingFormat)
        }
        if let bgmInst {
            try engine.connectNode(bgmInstNode, to: mixNode, format: bgmInst.processingFormat)
        }
        busGlueNode?.reset()
        limiterNode?.reset()

        self.vocalFile = vocal
        self.bgmFile = bgm
        self.bgmInstFile = bgmInst
        self.alignmentOffsetMs = alignmentOffsetMs.isFinite ? alignmentOffsetMs : 0.0
        self.originalVocalMix = clampMix(originalVocalMix)
        self.mixGlueAmount = clampMix(mixGlue)
        applyVolumesLocked()
        applyMixGlueLocked()
        engine.prepare()
    }

    public func setMixGlue(_ mixGlue: Float) {
        lock.lock()
        defer { lock.unlock() }
        mixGlueAmount = clampMix(mixGlue)
        applyMixGlueLocked()
    }

    public func setGains(vocal: Float, bgm: Float) {
        lock.lock()
        defer { lock.unlock() }
        vocalGainLinear = clampVolume(vocal.isFinite ? vocal : 0.0)
        bgmGainLinear = clampVolume(bgm.isFinite ? bgm : 0.0)
        applyVolumesLocked()
    }

    public func setVocalGainDb(_ db: Double) {
        lock.lock()
        defer { lock.unlock() }
        vocalGainLinear = clampVolume(Self.dbToLinear(db))
        applyVolumesLocked()
    }

    public func setBgmGainDb(_ db: Double) {
        lock.lock()
        defer { lock.unlock() }
        bgmGainLinear = clampVolume(Self.dbToLinear(db))
        applyVolumesLocked()
    }

    public func setOriginalVocalMix(_ mix: Float) {
        lock.lock()
        defer { lock.unlock() }
        originalVocalMix = clampMix(mix)
        applyVolumesLocked()
    }

    /// Swaps the active vocal and optional accompaniment tracks (e.g. raw vs. glued) while
    /// preserving timeline position and playback state for instant A/B auditioning.
    public func replaceTracks(
        vocalURL: URL,
        bgmURL: URL?,
        bgmInstURL: URL?,
        mixGlue: Float? = nil
    ) throws {
        let newVocal = try AVAudioFile(forReading: vocalURL)
        let newBgm: AVAudioFile? = try bgmURL.flatMap { url in
            let file = try AVAudioFile(forReading: url)
            return file.length > 0 ? file : nil
        }
        let newBgmInst: AVAudioFile? = try bgmInstURL.flatMap { url in
            let file = try AVAudioFile(forReading: url)
            return file.length > 0 ? file : nil
        }

        lock.lock()
        defer { lock.unlock() }

        let wasPlaying = isPlayingLocked()
        let resumeTime = wasPlaying ? currentTimeLocked() : anchorTimelineTime
        let previousVocal = vocalFile
        let previousBgm = bgmFile
        let previousBgmInst = bgmInstFile

        stopNodesLocked()
        if engine.isRunning {
            engine.stop()
        }
        engine.disconnectNodeOutput(vocalNode)
        engine.disconnectNodeOutput(bgmNode)
        engine.disconnectNodeOutput(bgmInstNode)

        do {
            try engine.connectNode(vocalNode, to: mixNode, format: newVocal.processingFormat)
            if let newBgm {
                try engine.connectNode(bgmNode, to: mixNode, format: newBgm.processingFormat)
            }
            if let newBgmInst {
                try engine.connectNode(bgmInstNode, to: mixNode, format: newBgmInst.processingFormat)
            }
        } catch {
            engine.disconnectNodeOutput(vocalNode)
            engine.disconnectNodeOutput(bgmNode)
            engine.disconnectNodeOutput(bgmInstNode)
            if let previousVocal {
                try? engine.connectNode(vocalNode, to: mixNode, format: previousVocal.processingFormat)
            }
            if let previousBgm {
                try? engine.connectNode(bgmNode, to: mixNode, format: previousBgm.processingFormat)
            }
            if let previousBgmInst {
                try? engine.connectNode(bgmInstNode, to: mixNode, format: previousBgmInst.processingFormat)
            }
            anchorTimelineTime = min(durationLocked(), max(0.0, resumeTime))
            scheduledStartHostTime = nil
            playing = false
            throw error
        }

        vocalFile = newVocal
        bgmFile = newBgm
        bgmInstFile = newBgmInst
        if let mixGlue {
            mixGlueAmount = clampMix(mixGlue)
        }
        applyVolumesLocked()
        applyMixGlueLocked()
        engine.prepare()

        let updatedTotal = durationLocked()
        let clampedResume = min(updatedTotal, max(0.0, resumeTime))
        if wasPlaying {
            if clampedResume >= updatedTotal {
                finishPlaybackLocked(at: updatedTotal)
            } else {
                schedulePlaybackLocked(from: clampedResume)
            }
        } else {
            anchorTimelineTime = clampedResume
            scheduledStartHostTime = nil
            playing = false
        }
    }

    /// Swaps the active vocal track (e.g. raw vs. clean vs. polished) while preserving
    /// timeline position and playback state for instant A/B auditioning.
    public func replaceVocalTrack(url: URL) throws {
        let newVocal = try AVAudioFile(forReading: url)

        lock.lock()
        defer { lock.unlock() }

        let wasPlaying = isPlayingLocked()
        let resumeTime = wasPlaying ? currentTimeLocked() : anchorTimelineTime
        let previousVocal = vocalFile

        stopNodesLocked()
        if engine.isRunning {
            engine.stop()
        }
        engine.disconnectNodeOutput(vocalNode)

        do {
            try engine.connectNode(vocalNode, to: mixNode, format: newVocal.processingFormat)
        } catch {
            if let previousVocal {
                try? engine.connectNode(vocalNode, to: mixNode, format: previousVocal.processingFormat)
            }
            anchorTimelineTime = min(durationLocked(), max(0.0, resumeTime))
            scheduledStartHostTime = nil
            playing = false
            throw error
        }

        vocalFile = newVocal
        applyVolumesLocked()
        engine.prepare()

        let updatedTotal = durationLocked()
        let clampedResume = min(updatedTotal, max(0.0, resumeTime))
        if wasPlaying {
            if clampedResume >= updatedTotal {
                finishPlaybackLocked(at: updatedTotal)
            } else {
                schedulePlaybackLocked(from: clampedResume)
            }
        } else {
            anchorTimelineTime = clampedResume
            scheduledStartHostTime = nil
            playing = false
        }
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
        pauseLocked()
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

    // MARK: - Helpers (caller holds lock)

    private func installSessionObservers() {
        let center = NotificationCenter.default
        let routeToken = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            guard let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: reasonValue) == .oldDeviceUnavailable
            else { return }
            self?.pause()
        }

        let inactiveToken = center.addObserver(
            forName: AVAudioSession.didBecomeInactiveNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notification in
            let context = notification.userInfo?[AVAudioSession.deactivationContextKey]
                as? AVAudioSession.DeactivationContext
            if (context?.source ?? .system) == .system {
                self?.pause()
            }
        }

        observerTokens = [routeToken, inactiveToken]
    }

    private func activatePlaybackSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    private func pauseLocked() {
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

    private func applyVolumesLocked() {
        vocalNode.volume = clampVolume(vocalGainLinear)
        if bgmInstFile != nil {
            bgmNode.volume = clampVolume(bgmGainLinear * originalVocalMix)
            bgmInstNode.volume = clampVolume(bgmGainLinear * (1.0 - originalVocalMix))
        } else {
            bgmNode.volume = clampVolume(bgmGainLinear)
            bgmInstNode.volume = 0.0
        }
    }

    private func applyMixGlueLocked() {
        guard let glueNode = busGlueNode else { return }
        let g = (bgmFile != nil || bgmInstFile != nil) ? mixGlueAmount : 0.0
        glueNode.withAudioUnit { au in
            _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_ExpansionRatio, kAudioUnitScope_Global, 0, 1.0, 0)
            if g <= 0.001 {
                _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, 20.0, 0)
                _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 40.0, 0)
                _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, 0.025, 0)
                _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, 0.140, 0)
                _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_OverallGain, kAudioUnitScope_Global, 0, 0.0, 0)
            } else {
                _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, -13.5, 0)
                _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 36.0 - 18.0 * g, 0)
                _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, 0.025, 0)
                _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, 0.140, 0)
                _ = AudioUnitSetParameter(au, kDynamicsProcessorParam_OverallGain, kAudioUnitScope_Global, 0, 0.75 * g, 0)
            }
        }
    }

    private func stopNodesLocked() {
        vocalNode.stop()
        bgmNode.stop()
        bgmInstNode.stop()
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
        let hasBgm = bgmFile != nil || bgmInstFile != nil
        if hasBgm {
            let offsetSec = alignmentOffsetMs / 1_000.0
            let bgmDuration = max(
                bgmFile.map(Self.fileDuration) ?? 0.0,
                bgmInstFile.map(Self.fileDuration) ?? 0.0
            )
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
        let hasBgm = bgmFile != nil || bgmInstFile != nil
        let offsetSec = hasBgm ? (alignmentOffsetMs / 1_000.0) : 0.0

        let vocalPosSec = clampedTimeline - offsetSec
        let vocalDuration = Self.fileDuration(vocal)
        let bgmDuration = bgmFile.map(Self.fileDuration) ?? 0.0
        let bgmInstDuration = bgmInstFile.map(Self.fileDuration) ?? 0.0
        let canPlayVocal = vocal.length > 0 && vocalPosSec < vocalDuration
        let canPlayBgm = (bgmFile?.length ?? 0) > 0 && clampedTimeline < bgmDuration
        let canPlayBgmInst = (bgmInstFile?.length ?? 0) > 0 && clampedTimeline < bgmInstDuration

        guard canPlayVocal || canPlayBgm || canPlayBgmInst else {
            anchorTimelineTime = min(durationLocked(), clampedTimeline)
            scheduledStartHostTime = nil
            playing = false
            return
        }

        activatePlaybackSession()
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

        if let bgmInst = bgmInstFile, canPlayBgmInst {
            startedAny = scheduleTrack(
                node: bgmInstNode,
                file: bgmInst,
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

    private static func dbToLinear(_ db: Double) -> Float {
        guard db.isFinite, db > minGainDb else { return 0.0 }
        let clamped = min(max(db, minGainDb), maxGainDb)
        return Float(pow(10.0, clamped / 20.0))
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

    private func clampMix(_ mix: Float) -> Float {
        guard mix.isFinite else { return 1.0 }
        return max(0.0, min(mix, 1.0))
    }
}
#endif
