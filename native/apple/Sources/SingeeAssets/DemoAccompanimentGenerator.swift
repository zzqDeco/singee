// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation

/// Synthesizes a lightweight, original, royalty-free stereo 48 kHz WAV accompaniment track
/// on demand so first-time users and App Store reviewers can test recording, mixing, and
/// export in one tap without bundling binary audio inside the repository.
public enum DemoAccompanimentGenerator: Sendable {
    public static let filename = "Singee_Demo_Backing_88BPM_C.wav"
    public static let sampleRate: Int = 48_000
    public static let channels: Int = 2
    public static let durationSeconds: Double = 12.0

    public static var displayName: String {
        L10n.tr("models.demo.display_name")
    }

    public static func defaultDirectory() -> URL {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("Singee", isDirectory: true)
            .appendingPathComponent("Demo", isDirectory: true)
    }

    /// Returns the URL of the cached demo WAV, generating it atomically if absent.
    public static func ensureDemoTrackURL(baseDirectory: URL? = nil) throws -> URL {
        let dir = (baseDirectory ?? defaultDirectory()).standardizedFileURL
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let targetURL = dir.appendingPathComponent(filename)
        if fm.fileExists(atPath: targetURL.path),
           let attrs = try? fm.attributesOfItem(atPath: targetURL.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 100_000
        {
            return targetURL
        }

        let wavData = buildDemoWavData()
        let tmpURL = dir.appendingPathComponent(".\(filename).\(UUID().uuidString).tmp")
        var committed = false
        defer {
            if !committed {
                try? fm.removeItem(at: tmpURL)
            }
        }
        try wavData.write(to: tmpURL, options: .atomic)
        if fm.fileExists(atPath: targetURL.path) {
            _ = try fm.replaceItemAt(targetURL, withItemAt: tmpURL)
        } else {
            try fm.moveItem(at: tmpURL, to: targetURL)
        }
        committed = true
        return targetURL
    }

    // MARK: - Procedural 48 kHz Stereo Electric-Piano Chord Progression

    private static func buildDemoWavData() -> Data {
        let totalFrames = Int(Double(sampleRate) * durationSeconds)
        let dataByteCount = totalFrames * channels * MemoryLayout<Int16>.size

        var data = Data(capacity: 44 + dataByteCount)

        func appendASCII(_ str: String) {
            data.append(contentsOf: str.utf8)
        }
        func appendUInt32LE(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt16LE(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        // Standard 44-byte RIFF PCM WAV header
        appendASCII("RIFF")
        appendUInt32LE(UInt32(36 + dataByteCount))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32LE(16) // PCM fmt chunk size
        appendUInt16LE(1)  // PCM linear
        appendUInt16LE(UInt16(channels))
        appendUInt32LE(UInt32(sampleRate))
        appendUInt32LE(UInt32(sampleRate * channels * 2))
        appendUInt16LE(UInt16(channels * 2))
        appendUInt16LE(16)
        appendASCII("data")
        appendUInt32LE(UInt32(dataByteCount))

        // 4 bars × 3.0 s = 12.0 s warm pop ballad progression: Cmaj7 -> Am7 -> Fmaj7 -> G7
        let chords: [[Double]] = [
            [130.81, 261.63, 329.63, 392.00, 493.88], // Cmaj7
            [110.00, 220.00, 261.63, 329.63, 392.00], // Am7
            [87.31, 174.61, 220.00, 261.63, 329.63],  // Fmaj7
            [98.00, 196.00, 246.94, 293.66, 349.23],  // G7
        ]
        let barDuration = 3.0
        let beatDuration = 0.75
        let sr = Double(sampleRate)
        let twoPi = 2.0 * Double.pi

        var pcm = [Int16](repeating: 0, count: totalFrames * channels)
        for frame in 0..<totalFrames {
            let t = Double(frame) / sr
            let barIdx = min(chords.count - 1, Int(t / barDuration))
            let tBar = t - Double(barIdx) * barDuration
            let tBeat = t.truncatingRemainder(dividingBy: beatDuration)

            // Smooth chord pad attack/decay envelope
            let attack = min(1.0, tBar / 0.045)
            let release = min(1.0, max(0.0, (barDuration - tBar) / 0.14))
            let barEnv = attack * release * exp(-0.32 * tBar)

            // Subtle electric-piano pulse on each quarter beat
            let pulseEnv = min(1.0, tBeat / 0.012) * exp(-4.2 * tBeat)
            let freqs = chords[barIdx]

            var left = 0.0
            var right = 0.0
            for (idx, f0) in freqs.enumerated() {
                let detune = (idx == 0) ? 0.0 : (idx % 2 == 0 ? 0.0022 : -0.0022)
                let pan = (idx == 0) ? 0.0 : (idx % 2 == 0 ? 0.28 : -0.28)
                let weight = (idx == 0) ? 0.34 : 0.18

                let phaseL = twoPi * f0 * (1.0 + detune) * t
                let phaseR = twoPi * f0 * (1.0 - detune) * t
                let voiceL = sin(phaseL) + 0.22 * sin(2.0 * phaseL) + 0.06 * sin(3.0 * phaseL)
                let voiceR = sin(phaseR) + 0.22 * sin(2.0 * phaseR) + 0.06 * sin(3.0 * phaseR)

                let env = (idx == 0) ? (0.65 * barEnv + 0.35 * pulseEnv) : (0.72 * barEnv + 0.28 * pulseEnv)
                left += weight * env * voiceL * (1.0 - 0.5 * pan)
                right += weight * env * voiceR * (1.0 + 0.5 * pan)
            }

            // Gentle master fade-in/out (~-15 dBFS target leaving vocal headroom)
            let fadeIn = min(1.0, t / 0.05)
            let fadeOut = min(1.0, max(0.0, (durationSeconds - t) / 0.35))
            let masterGain = 0.36 * fadeIn * fadeOut

            let clampedL = max(-0.95, min(0.95, left * masterGain))
            let clampedR = max(-0.95, min(0.95, right * masterGain))
            pcm[frame * 2] = Int16((clampedL * 32767.0).rounded())
            pcm[frame * 2 + 1] = Int16((clampedR * 32767.0).rounded())
        }

        pcm.withUnsafeBytes { raw in
            data.append(contentsOf: raw)
        }
        return data
    }
}
