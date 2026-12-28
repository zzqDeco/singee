// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import Foundation
import SingeeAudioShared

/// Synchronized multi-track preview player for macOS 27 backed by `AppleMixPlayerCore`.
public final class MacMixPlayer: @unchecked Sendable {
    private let core = AppleMixPlayerCore()

    public init() {}

    deinit {
        core.unload()
    }

    public func load(
        vocalURL: URL,
        bgmURL: URL?,
        bgmInstURL: URL? = nil,
        alignmentOffsetMs: Double = 0.0,
        originalVocalMix: Float = 1.0,
        mixGlue: Float = 0.0
    ) throws {
        try core.load(
            vocalURL: vocalURL,
            bgmURL: bgmURL,
            bgmInstURL: bgmInstURL,
            alignmentOffsetMs: alignmentOffsetMs,
            originalVocalMix: originalVocalMix,
            mixGlue: mixGlue
        )
    }

    public func unload() {
        core.unload()
    }

    public func setMixGlue(_ mixGlue: Float) {
        core.setMixGlue(mixGlue)
    }

    public var appliedMixGlue: Float {
        core.appliedMixGlue
    }

    public func setGains(vocal: Float, bgm: Float) {
        core.setGains(vocal: vocal, bgm: bgm)
    }

    public func setOriginalVocalMix(_ mix: Float) {
        core.setOriginalVocalMix(mix)
    }

    public func replaceTracks(
        vocalURL: URL,
        bgmURL: URL?,
        bgmInstURL: URL?,
        mixGlue: Float? = nil
    ) throws {
        try core.replaceTracks(
            vocalURL: vocalURL,
            bgmURL: bgmURL,
            bgmInstURL: bgmInstURL,
            mixGlue: mixGlue
        )
    }

    public func replaceVocalTrack(url: URL) throws {
        try core.replaceVocalTrack(url: url)
    }

    public func setAlignmentOffsetMs(_ offsetMs: Double) {
        core.setAlignmentOffsetMs(offsetMs)
    }

    public func seek(to time: TimeInterval) {
        core.seek(to: time)
    }

    public func play() {
        core.play()
    }

    public func pause() {
        core.pause()
    }

    public func stop() {
        core.stop()
    }

    public var isPlaying: Bool {
        core.isPlaying
    }

    public var currentTime: TimeInterval {
        core.currentTime
    }

    public var duration: TimeInterval {
        core.duration
    }

    internal var appliedGains: (vocal: Float, bgm: Float) {
        core.appliedGains
    }

    internal var appliedBgmSplitGains: (raw: Float, inst: Float) {
        core.appliedBgmSplitGains
    }
}
#endif
