// SPDX-License-Identifier: Apache-2.0

#if DEBUG
import Foundation
import SingeeCore

/// Deterministic, synthetic fixtures for SwiftUI previews and the human-review
/// screenshot matrix (decision D15).
///
/// Uses strictly synthetic IDs, neutral placeholder names, and generated sine/harmonic
/// audio waveforms so no real user recordings, paths, or song titles are ever needed.
enum SingeePreviewFixtures {
    static let primaryProjectID = "preview-take-01"
    static let secondaryProjectID = "preview-take-02"

    static let primaryCreatedAt = "2026-12-28T10:15:30Z"
    static let secondaryCreatedAt = "2026-12-27T18:40:12Z"

    static let primaryDisplayName = "Studio Take A"
    static let secondaryDisplayName = "Acoustic Demo B"

    /// Creates a valid split-track `.singee` bundle on disk inside `projectsDir`
    /// with gentle synthetic vocal and stereo accompaniment PCM.
    static func makeSyntheticTake(
        in projectsDir: URL,
        projectId: String = primaryProjectID,
        createdAt: String = primaryCreatedAt,
        displayName: String? = primaryDisplayName,
        mode: SingeeCore.AccompanimentMode = .filePlayback,
        sampleRateHz: Int = 48_000,
        durationSeconds: Double = 2.0,
        alignmentOffsetMs: Double = -18.0
    ) throws -> SingeeCore.ProjectSummary {
        let frameCount = max(sampleRateHz / 2, Int(Double(sampleRateHz) * durationSeconds))
        let recorder = try SingeeCore.TakeRecorder.start(
            parentDir: projectsDir.path(percentEncoded: false),
            projectId: projectId,
            createdAt: createdAt,
            mode: mode,
            hasBgm: true
        )

        var vocal = [Float](repeating: 0, count: frameCount)
        var bgm = [Float](repeating: 0, count: frameCount * 2)
        let sr = Double(sampleRateHz)

        for i in 0..<frameCount {
            let t = Double(i) / sr
            let phraseEnv = 0.55 + 0.45 * sin(2.0 * .pi * 1.15 * t)
            let vibrato = 3.0 * sin(2.0 * .pi * 5.2 * t)
            let vocalSample = Float(0.24 * phraseEnv * sin(2.0 * .pi * (293.66 + vibrato) * t))
            vocal[i] = vocalSample

            let bgmL = Float(0.14 * sin(2.0 * .pi * 146.83 * t) + 0.08 * sin(2.0 * .pi * 220.0 * t))
            let bgmR = Float(0.14 * sin(2.0 * .pi * 146.83 * t) + 0.08 * sin(2.0 * .pi * 293.66 * t))
            bgm[i * 2] = bgmL
            bgm[i * 2 + 1] = bgmR
        }

        try recorder.appendVocalPcm(samples: vocal)
        try recorder.appendBgmPcm(interleavedStereo: bgm)
        var summary = try recorder.finish(alignmentOffsetMs: alignmentOffsetMs)
        summary.displayName = displayName
        return summary
    }

    /// Creates a synthetic `VocalPolishResult` with detected notes and a smooth F0 contour
    /// so pitch-tuning sheets can render realistically without running ML inference.
    static func makeSyntheticPolishResult(
        for project: SingeeCore.ProjectSummary
    ) -> SingeeCore.VocalPolishResult {
        let baseNotes: [(id: UInt32, start: Double, end: Double, median: Float, target: Int32, mode: SingeeCore.NoteEditMode, ref: Float?)] = [
            (1, 120, 420, 60.22, 60, .auto, 60.0),
            (2, 460, 760, 62.18, 62, .auto, 62.0),
            (3, 810, 1140, 64.31, 64, .auto, 64.0),
            (4, 1190, 1520, 65.10, 65, .flatten, 65.0),
            (5, 1580, 1980, 67.27, 67, .auto, 67.0),
            (6, 2060, 2400, 64.05, 64, .bypass, 64.0),
            (7, 2460, 2820, 62.35, 62, .auto, 62.0),
            (8, 2880, 3360, 60.14, 60, .auto, 60.0),
        ]

        let notes = baseNotes.map { item in
            SingeeCore.DetectedVocalNote(
                noteId: item.id,
                startMs: item.start,
                endMs: item.end,
                medianMidi: item.median,
                autoTargetMidi: item.target,
                effectiveTargetMidi: item.target,
                mode: item.mode,
                chromaticPreserved: item.mode == .bypass,
                referenceMidi: item.ref
            )
        }

        var contour: [SingeeCore.PitchContourPoint] = []
        contour.reserveCapacity(notes.count * 12)
        for item in baseNotes {
            let steps = 12
            for step in 0..<steps {
                let frac = Double(step) / Double(max(steps - 1, 1))
                let timeMs = item.start + frac * (item.end - item.start)
                let drift = Float(0.18 * sin(frac * .pi * 2.0))
                contour.append(
                    SingeeCore.PitchContourPoint(
                        timeMs: timeMs,
                        rawMidi: item.median + drift,
                        targetMidi: Float(item.target),
                        voiced: true,
                        referenceMidi: item.ref
                    )
                )
            }
        }

        return SingeeCore.VocalPolishResult(
            summary: project,
            detectedKeyRootPitchClass: 0,
            detectedScale: .major,
            detectedKeyConfidence: 0.91,
            medianAbsCentsBefore: 24.5,
            medianAbsCentsAfter: 6.2,
            activeVocalRmsDb: -16.8,
            bgmRmsDb: -14.2,
            recommendedVocalGainDb: 1.5,
            recommendedBgmGainDb: -1.0,
            usedF0Cache: true,
            usedCleanVocalSource: false,
            renderDurationMs: 142,
            notes: notes,
            contour: contour
        )
    }
}
#endif
