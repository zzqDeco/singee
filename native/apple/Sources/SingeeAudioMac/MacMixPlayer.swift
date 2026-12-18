// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AVFAudio
import Foundation

/// Synchronized dual-track preview player for `vocal_raw.wav` and optional `bgm_raw.wav`.
///
/// Matches `singee-project::export_mix_wav` alignment: `vocal[m]` aligns with `bgm[m + offset]`
/// (`vocalPos = timeline - offset`, `bgmPos = timeline`). A negative `alignmentOffsetMs`
/// (e.g. `-(d_in + d_out)`) skips ahead in `vocal_raw.wav` to compensate for capture latency.
public final class MacMixPlayer: @unchecked Sendable {
    private static let startLeadTime: TimeInterval = 0.05

    private let lock = NSLock()
    private var vocalPlayer: AVAudioPlayer?
    private var bgmPlayer: AVAudioPlayer?
    private var alignmentOffsetMs: Double = 0.0
    private var vocalGainLinear: Float = 1.0
    private var bgmGainLinear: Float = 1.0
    private var anchorTimelineTime: TimeInterval = 0.0
    private var scheduledDeviceStartTime: TimeInterval?

    public init() {}

    deinit {
        stop()
    }

    public func load(
        vocalURL: URL,
        bgmURL: URL?,
        alignmentOffsetMs: Double = 0.0
    ) throws {
        let vocal = try AVAudioPlayer(contentsOf: vocalURL)
        let bgm: AVAudioPlayer? = try bgmURL.map { try AVAudioPlayer(contentsOf: $0) }

        lock.lock()
        defer { lock.unlock() }
        vocalPlayer?.stop()
        bgmPlayer?.stop()

        self.alignmentOffsetMs = alignmentOffsetMs.isFinite ? alignmentOffsetMs : 0.0
        vocal.volume = clampVolume(vocalGainLinear)
        bgm?.volume = clampVolume(bgmGainLinear)
        vocal.prepareToPlay()
        bgm?.prepareToPlay()

        self.vocalPlayer = vocal
        self.bgmPlayer = bgm
        self.anchorTimelineTime = 0.0
        self.scheduledDeviceStartTime = nil
    }

    public func setGains(vocal: Float, bgm: Float) {
        lock.lock()
        defer { lock.unlock() }
        vocalGainLinear = vocal.isFinite ? vocal : 0.0
        bgmGainLinear = bgm.isFinite ? bgm : 0.0
        vocalPlayer?.volume = clampVolume(vocalGainLinear)
        bgmPlayer?.volume = clampVolume(bgmGainLinear)
    }

    public func setAlignmentOffsetMs(_ offsetMs: Double) {
        lock.lock()
        defer { lock.unlock() }
        let sanitized = offsetMs.isFinite ? offsetMs : 0.0
        let wasPlaying = isPlayingLocked()
        if wasPlaying {
            anchorTimelineTime = currentTimeLocked()
            vocalPlayer?.stop()
            bgmPlayer?.stop()
            scheduledDeviceStartTime = nil
        }
        alignmentOffsetMs = sanitized
        if wasPlaying {
            schedulePlaybackLocked(from: anchorTimelineTime)
        }
    }

    public func play() {
        lock.lock()
        defer { lock.unlock() }
        guard !isPlayingLocked(), vocalPlayer != nil else { return }
        if anchorTimelineTime >= durationLocked() {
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
        vocalPlayer?.stop()
        bgmPlayer?.stop()
        scheduledDeviceStartTime = nil
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        vocalPlayer?.stop()
        bgmPlayer?.stop()
        vocalPlayer?.currentTime = 0.0
        bgmPlayer?.currentTime = 0.0
        anchorTimelineTime = 0.0
        scheduledDeviceStartTime = nil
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

    private func isPlayingLocked() -> Bool {
        (vocalPlayer?.isPlaying ?? false) || (bgmPlayer?.isPlaying ?? false)
    }

    private func durationLocked() -> TimeInterval {
        guard let vocal = vocalPlayer else { return 0.0 }
        let offsetSec = alignmentOffsetMs / 1000.0
        if let bgm = bgmPlayer {
            return max(0.0, max(vocal.duration + offsetSec, bgm.duration))
        }
        return vocal.duration
    }

    private func currentTimeLocked() -> TimeInterval {
        let total = durationLocked()
        guard let vocal = vocalPlayer else { return 0.0 }
        if let startDeviceTime = scheduledDeviceStartTime, isPlayingLocked() {
            let elapsed = vocal.deviceCurrentTime - startDeviceTime
            if elapsed < 0 {
                return anchorTimelineTime
            }
            return min(total, max(0.0, anchorTimelineTime + elapsed))
        }
        return min(total, max(0.0, anchorTimelineTime))
    }

    private func schedulePlaybackLocked(from timelineTime: TimeInterval) {
        guard let vocal = vocalPlayer else { return }
        let offsetSec = bgmPlayer != nil ? (alignmentOffsetMs / 1000.0) : 0.0
        let baseStart = vocal.deviceCurrentTime + Self.startLeadTime

        vocal.prepareToPlay()
        bgmPlayer?.prepareToPlay()

        let vocalPos = timelineTime - offsetSec
        var startedAny = false
        if vocalPos < vocal.duration {
            if vocalPos >= 0 {
                vocal.currentTime = vocalPos
                startedAny = vocal.play(atTime: baseStart) || startedAny
            } else {
                vocal.currentTime = 0.0
                startedAny = vocal.play(atTime: baseStart + (-vocalPos)) || startedAny
            }
        }

        if let bgm = bgmPlayer, timelineTime < bgm.duration {
            if timelineTime >= 0 {
                bgm.currentTime = timelineTime
                startedAny = bgm.play(atTime: baseStart) || startedAny
            } else {
                bgm.currentTime = 0.0
                startedAny = bgm.play(atTime: baseStart + (-timelineTime)) || startedAny
            }
        }

        scheduledDeviceStartTime = startedAny ? baseStart : nil
    }

    private func clampVolume(_ gain: Float) -> Float {
        max(0.0, min(gain, 1.0))
    }
}
#endif
