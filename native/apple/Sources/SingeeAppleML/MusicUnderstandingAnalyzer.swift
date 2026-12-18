// SPDX-License-Identifier: Apache-2.0

import AVFoundation
import CoreMedia
import Foundation

#if canImport(MusicUnderstanding)
import MusicUnderstanding
#endif

/// A time-bounded musical key estimate produced by Apple's `MusicUnderstanding` framework.
public struct DetectedKeySegment: Sendable, Equatable, Codable {
    public let startMs: Double
    public let endMs: Double
    public let rootPitchClass: UInt8
    public let isMinor: Bool

    public init(
        startMs: Double,
        endMs: Double,
        rootPitchClass: UInt8,
        isMinor: Bool
    ) {
        self.startMs = startMs
        self.endMs = endMs
        self.rootPitchClass = rootPitchClass
        self.isMinor = isMinor
    }
}

/// Sanitized offline key and loudness analysis result for an audio track.
public struct MusicTrackAnalysis: Sendable, Equatable, Codable {
    public let keySegments: [DetectedKeySegment]
    public let integratedLoudnessLUFS: Double?

    public init(
        keySegments: [DetectedKeySegment],
        integratedLoudnessLUFS: Double?
    ) {
        self.keySegments = keySegments
        self.integratedLoudnessLUFS = integratedLoudnessLUFS
    }
}

/// Offline musical key and integrated loudness analyzer backed by `MusicUnderstanding`.
///
/// Not real-time safe; call only from non-RT async contexts.
public final class MusicUnderstandingAnalyzer: Sendable {
    private static let minLoudnessLUFS: Double = -120.0
    private static let maxLoudnessLUFS: Double = 12.0

    public init() {}

    #if canImport(MusicUnderstanding)
    /// Maps a `KeyResult.Tonic` to its chromatic pitch class in `0...11` (`C = 0`).
    public static func pitchClass(for tonic: KeyResult.Tonic) -> UInt8 {
        switch tonic {
        case .c:
            return 0
        case .cSharp, .dFlat:
            return 1
        case .d:
            return 2
        case .dSharp, .eFlat:
            return 3
        case .e:
            return 4
        case .f:
            return 5
        case .fSharp, .gFlat:
            return 6
        case .g:
            return 7
        case .gSharp, .aFlat:
            return 8
        case .a:
            return 9
        case .aSharp, .bFlat:
            return 10
        case .b:
            return 11
        }
    }

    /// Maps a `KeyResult.Mode` to `false` for major, `true` for minor, or `nil` for unknown future modes.
    public static func isMinor(for mode: KeyResult.Mode) -> Bool? {
        switch mode {
        case .major:
            return false
        case .minor:
            return true
        @unknown default:
            return nil
        }
    }
    #endif

    /// Analyzes a local audio file for key segments and integrated loudness (LUFS).
    ///
    /// Requests only `[.key, .loudness]` (never `.structure`). Returns `nil` when the file is
    /// missing, analysis fails, or neither key segments nor integrated loudness are valid.
    public func analyze(url: URL) async -> MusicTrackAnalysis? {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        #if canImport(MusicUnderstanding)
        do {
            let asset = AVURLAsset(url: url)
            let session = try await MusicUnderstandingSession(asset: asset)
            let result = try await session.analyze(for: [.key, .loudness])

            let segments: [DetectedKeySegment] = (result.key?.ranges ?? [])
                .compactMap { entry in
                    Self.sanitizeKeySegment(
                        range: entry.range,
                        tonic: entry.value.tonic,
                        mode: entry.value.mode
                    )
                }
                .sorted { $0.startMs < $1.startMs }

            let integratedLoudnessLUFS = result.loudness.flatMap {
                Self.sanitizeLoudness(Double($0.integrated.value))
            }

            guard !segments.isEmpty || integratedLoudnessLUFS != nil else {
                return nil
            }

            return MusicTrackAnalysis(
                keySegments: segments,
                integratedLoudnessLUFS: integratedLoudnessLUFS
            )
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    #if canImport(MusicUnderstanding)
    internal static func sanitizeKeySegment(
        range: CMTimeRange,
        tonic: KeyResult.Tonic,
        mode: KeyResult.Mode
    ) -> DetectedKeySegment? {
        let startSeconds = CMTimeGetSeconds(range.start)
        let endSeconds = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
        guard startSeconds.isFinite, endSeconds.isFinite, startSeconds >= 0.0 else {
            return nil
        }

        let startMs = startSeconds == 0.0 ? 0.0 : startSeconds * 1000.0
        let endMs = endSeconds * 1000.0
        guard startMs.isFinite, endMs.isFinite, endMs > startMs else {
            return nil
        }

        guard let isMinor = Self.isMinor(for: mode) else {
            return nil
        }

        let rootPitchClass = Self.pitchClass(for: tonic)
        guard rootPitchClass <= 11 else {
            return nil
        }

        return DetectedKeySegment(
            startMs: startMs,
            endMs: endMs,
            rootPitchClass: rootPitchClass,
            isMinor: isMinor
        )
    }
    #endif

    internal static func sanitizeLoudness(_ value: Double) -> Double? {
        guard value.isFinite, value > minLoudnessLUFS, value < maxLoudnessLUFS else {
            return nil
        }
        return value
    }
}
