// SPDX-License-Identifier: Apache-2.0

#if os(iOS)
import AVFAudio
import Foundation
import SingeeAudioShared

/// Synchronized multi-track preview player for iOS 27 backed by `AppleMixPlayerCore`
/// with `AVAudioSession` playback activation and route/deactivation observers.
public final class IOSMixPlayer: @unchecked Sendable {
    private let core: AppleMixPlayerCore
    private var observerTokens: [NSObjectProtocol] = []

    public init() {
        self.core = AppleMixPlayerCore(
            skipZeroLengthAuxiliaryFiles: true,
            onBeforeEngineStart: {
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .default, options: [])
                try? session.setActive(true)
            }
        )
        installSessionObservers()
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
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

    public func setGains(vocal: Float, bgm: Float) {
        core.setGains(vocal: vocal, bgm: bgm)
    }

    public func setVocalGainDb(_ db: Double) {
        core.setVocalGainDb(db)
    }

    public func setBgmGainDb(_ db: Double) {
        core.setBgmGainDb(db)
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
}
#endif
