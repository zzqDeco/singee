// SPDX-License-Identifier: Apache-2.0

import CoreMedia
import Foundation
@testable import SingeeAppleML
import XCTest

#if canImport(MusicUnderstanding)
import MusicUnderstanding
#endif

final class MusicUnderstandingAnalyzerTests: XCTestCase {
    #if canImport(MusicUnderstanding)
    func testPitchClassMappingCoversAllSeventeenTonics() {
        let expected: [(KeyResult.Tonic, UInt8)] = [
            (.c, 0),
            (.cSharp, 1),
            (.dFlat, 1),
            (.d, 2),
            (.dSharp, 3),
            (.eFlat, 3),
            (.e, 4),
            (.f, 5),
            (.fSharp, 6),
            (.gFlat, 6),
            (.g, 7),
            (.gSharp, 8),
            (.aFlat, 8),
            (.a, 9),
            (.aSharp, 10),
            (.bFlat, 10),
            (.b, 11),
        ]

        XCTAssertEqual(expected.count, 17)
        XCTAssertEqual(Set(expected.map(\.0)).count, 17)

        for (tonic, pitchClass) in expected {
            XCTAssertEqual(
                MusicUnderstandingAnalyzer.pitchClass(for: tonic),
                pitchClass,
                "Unexpected pitch class for \(tonic)"
            )
        }
    }

    func testIsMinorMappingForMajorAndMinor() {
        XCTAssertEqual(MusicUnderstandingAnalyzer.isMinor(for: .major), false)
        XCTAssertEqual(MusicUnderstandingAnalyzer.isMinor(for: .minor), true)
    }

    func testSanitizeKeySegmentRejectsInvalidRanges() {
        let validRange = CMTimeRange(
            start: CMTime(seconds: 0.5, preferredTimescale: 1000),
            duration: CMTime(seconds: 2.0, preferredTimescale: 1000)
        )
        let segment = MusicUnderstandingAnalyzer.sanitizeKeySegment(
            range: validRange,
            tonic: .a,
            mode: .minor
        )
        XCTAssertEqual(
            segment,
            DetectedKeySegment(startMs: 500.0, endMs: 2500.0, rootPitchClass: 9, isMinor: true)
        )

        let negativeStart = CMTimeRange(
            start: CMTime(seconds: -0.1, preferredTimescale: 1000),
            duration: CMTime(seconds: 1.0, preferredTimescale: 1000)
        )
        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeKeySegment(range: negativeStart, tonic: .c, mode: .major))

        let zeroLength = CMTimeRange(
            start: CMTime(seconds: 1.0, preferredTimescale: 1000),
            duration: .zero
        )
        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeKeySegment(range: zeroLength, tonic: .c, mode: .major))

        let negativeDuration = CMTimeRange(
            start: CMTime(seconds: 2.0, preferredTimescale: 1000),
            duration: CMTime(seconds: -0.5, preferredTimescale: 1000)
        )
        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeKeySegment(range: negativeDuration, tonic: .c, mode: .major))

        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeKeySegment(range: .invalid, tonic: .c, mode: .major))
        XCTAssertNil(
            MusicUnderstandingAnalyzer.sanitizeKeySegment(
                range: CMTimeRange(start: .zero, duration: .indefinite),
                tonic: .c,
                mode: .major
            )
        )
        XCTAssertNil(
            MusicUnderstandingAnalyzer.sanitizeKeySegment(
                range: CMTimeRange(start: .zero, duration: .positiveInfinity),
                tonic: .c,
                mode: .major
            )
        )
    }
    #endif

    func testSanitizeLoudnessBounds() {
        XCTAssertEqual(MusicUnderstandingAnalyzer.sanitizeLoudness(-14.5), -14.5)
        XCTAssertEqual(MusicUnderstandingAnalyzer.sanitizeLoudness(-119.99), -119.99)
        XCTAssertEqual(MusicUnderstandingAnalyzer.sanitizeLoudness(11.99), 11.99)
        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeLoudness(-120.0))
        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeLoudness(-120.1))
        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeLoudness(12.0))
        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeLoudness(12.1))
        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeLoudness(.nan))
        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeLoudness(.infinity))
        XCTAssertNil(MusicUnderstandingAnalyzer.sanitizeLoudness(-.infinity))
    }

    func testAnalyzeMissingFileReturnsNil() async {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("singee-missing-\(UUID().uuidString).wav")
        let analyzer = MusicUnderstandingAnalyzer()

        let result = await analyzer.analyze(url: missingURL)
        XCTAssertNil(result)
    }

    func testAnalyzeSynthesizedCMajorProgression() async throws {
        #if !canImport(MusicUnderstanding)
        throw XCTSkip("MusicUnderstanding framework is unavailable in this SDK.")
        #else
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("singee-mu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavURL = tempDir.appendingPathComponent("c-major-progression.wav")
        let sampleRate = 48_000
        let chordDurationSeconds = 1
        let framesPerChord = sampleRate * chordDurationSeconds
        let fadeFrames = sampleRate / 100 // 10 ms

        // C - F - G - C progression (bass + triad, A4 = 440 Hz).
        let chords: [[Double]] = [
            [130.8128, 261.6256, 329.6276, 391.9954], // C major
            [174.6141, 261.6256, 349.2282, 440.0000], // F major
            [195.9977, 246.9417, 293.6648, 391.9954], // G major
            [130.8128, 261.6256, 329.6276, 391.9954], // C major
        ]

        var samples = [Float]()
        samples.reserveCapacity(chords.count * framesPerChord)
        let twoPi = 2.0 * Double.pi
        let invSampleRate = 1.0 / Double(sampleRate)

        for chord in chords {
            let noteScale = 0.25 / Double(chord.count)
            for frame in 0..<framesPerChord {
                let t = Double(frame) * invSampleRate
                var value = 0.0
                for freq in chord {
                    let phase = twoPi * freq * t
                    value += sin(phase) + 0.3 * sin(2.0 * phase) + 0.1 * sin(3.0 * phase)
                }

                let envelope: Double
                if frame < fadeFrames {
                    envelope = Double(frame) / Double(fadeFrames)
                } else if frame >= framesPerChord - fadeFrames {
                    envelope = Double(framesPerChord - 1 - frame) / Double(fadeFrames)
                } else {
                    envelope = 1.0
                }

                samples.append(Float(value * noteScale * envelope))
            }
        }

        try WavFloat32Writer.writeStereo(
            left: samples,
            right: samples,
            sampleRateHz: sampleRate,
            to: wavURL
        )

        let analyzer = MusicUnderstandingAnalyzer()
        let analysis = await analyzer.analyze(url: wavURL)
        let unwrapped = try XCTUnwrap(analysis, "Expected non-nil analysis for 4-second C-major WAV")

        let lufs = try XCTUnwrap(unwrapped.integratedLoudnessLUFS, "Expected integratedLoudnessLUFS")
        XCTAssertTrue(lufs.isFinite)
        XCTAssertGreaterThan(lufs, -120.0)
        XCTAssertLessThan(lufs, 12.0)

        var previousStartMs = -Double.infinity
        for segment in unwrapped.keySegments {
            XCTAssertTrue(segment.startMs.isFinite)
            XCTAssertTrue(segment.endMs.isFinite)
            XCTAssertGreaterThanOrEqual(segment.startMs, 0.0)
            XCTAssertGreaterThan(segment.endMs, segment.startMs)
            XCTAssertGreaterThanOrEqual(segment.startMs, previousStartMs)
            XCTAssertLessThanOrEqual(segment.rootPitchClass, 11)
            previousStartMs = segment.startMs
        }

        // Verify Codable + Equatable round-trip on the live result.
        let encoded = try JSONEncoder().encode(unwrapped)
        let decoded = try JSONDecoder().decode(MusicTrackAnalysis.self, from: encoded)
        XCTAssertEqual(decoded, unwrapped)
        #endif
    }
}
