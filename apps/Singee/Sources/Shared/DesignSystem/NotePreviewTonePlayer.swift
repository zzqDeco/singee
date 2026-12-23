// SPDX-License-Identifier: Apache-2.0

#if os(macOS) || os(iOS)
import AVFoundation
import Foundation

/// Gentle synthesized electric-piano/vocal-reference tone player used for audible pitch
/// preview while dragging note capsules in the manual note editor on macOS 27 and iOS 27.
@MainActor
final class NotePreviewTonePlayer {
    static let shared = NotePreviewTonePlayer()

    private static let sampleRateHz: Int = 48_000
    private static let totalFrames: Int = 6_960 // 145 ms @ 48 kHz
    private static let fadeInFrames: Int = 384 // 8 ms raised-cosine fade-in
    private static let decayFrames: Int = 4_800 // 100 ms exponential decay to 0.0
    private static let peakAmplitude: Double = 0.125 // -18 dBFS
    private static let minMidi: Int32 = 36
    private static let maxMidi: Int32 = 92
    private static let duplicateRateLimit: Duration = .milliseconds(30)

    private var activePlayer: AVAudioPlayer?
    private var wavCache: [Int32: Data] = [:]
    private var lastPlayedMidi: Int32?
    private var lastPlayedAt: ContinuousClock.Instant?

    private init() {}

    /// Plays a soft 145 ms reference tone for `midi` (clamped to `36...92`), replacing any
    /// overlapping preview tone without modifying the platform audio session category.
    func play(midi: Int32) {
        let clampedMidi = min(max(midi, Self.minMidi), Self.maxMidi)
        let now = ContinuousClock.now
        if lastPlayedMidi == clampedMidi,
           let lastAt = lastPlayedAt,
           (now - lastAt) < Self.duplicateRateLimit
        {
            return
        }

        let wavData = toneWavData(for: clampedMidi)
        do {
            activePlayer?.stop()
            let player = try AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue)
            player.volume = 1.0
            player.prepareToPlay()
            if player.play() {
                activePlayer = player
                lastPlayedMidi = clampedMidi
                lastPlayedAt = now
            }
        } catch {
            // Headless CI, unavailable audio output, or inactive session: no-op safely.
        }
    }

    /// Stops any active pitch preview tone and releases the player instance.
    func stop() {
        activePlayer?.stop()
        activePlayer = nil
        lastPlayedMidi = nil
        lastPlayedAt = nil
    }

    private func toneWavData(for midi: Int32) -> Data {
        if let cached = wavCache[midi] {
            return cached
        }

        let totalFrames = Self.totalFrames
        let fadeInFrames = Self.fadeInFrames
        let decayFrames = Self.decayFrames
        let decayStartFrame = totalFrames - decayFrames
        let freqHz = 440.0 * pow(2.0, Double(midi - 69) / 12.0)
        let omega = 2.0 * Double.pi * freqHz / Double(Self.sampleRateHz)
        let decayRate = 5.0
        let expEnd = exp(-decayRate)
        let invExpSpan = 1.0 / (1.0 - expEnd)

        var samples = [Double](repeating: 0.0, count: totalFrames)
        var peak = 0.0

        for i in 0..<totalFrames {
            let phase = omega * Double(i)
            let wave = sin(phase)
                + 0.24 * sin(2.0 * phase)
                + 0.08 * sin(3.0 * phase)

            let env: Double
            if i < fadeInFrames {
                env = 0.5 * (1.0 - cos(Double.pi * Double(i) / Double(fadeInFrames)))
            } else if i >= decayStartFrame {
                let progress = Double(i - decayStartFrame) / Double(max(decayFrames - 1, 1))
                env = (exp(-decayRate * progress) - expEnd) * invExpSpan
            } else {
                env = 1.0
            }

            let value = wave * env
            samples[i] = value
            let absValue = abs(value)
            if absValue > peak {
                peak = absValue
            }
        }

        let scale = peak > 1e-9 ? (Self.peakAmplitude / peak) : 0.0
        let dataByteCount = UInt32(totalFrames * 2) // 16-bit mono PCM
        let riffChunkSize = 36 + dataByteCount
        let sampleRateU32 = UInt32(Self.sampleRateHz)
        let byteRate = sampleRateU32 * 2

        var data = Data(capacity: 44 + Int(dataByteCount))
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(riffChunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(UInt32(16)) // PCM fmt chunk size
        appendLE(UInt16(1)) // PCM format
        appendLE(UInt16(1)) // mono
        appendLE(sampleRateU32)
        appendLE(byteRate)
        appendLE(UInt16(2)) // block align
        appendLE(UInt16(16)) // bits per sample
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(dataByteCount)

        for i in 0..<totalFrames {
            let scaled = max(-1.0, min(1.0, samples[i] * scale))
            let pcm16 = Int16((scaled * 32_767.0).rounded())
            appendLE(pcm16)
        }

        wavCache[midi] = data
        return data
    }
}
#endif
