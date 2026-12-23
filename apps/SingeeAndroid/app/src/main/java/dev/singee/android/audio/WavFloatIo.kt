// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.audio

import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

internal const val SINGEE_SAMPLE_RATE_HZ = 48_000
internal const val SINGEE_EXPORT_CEILING = 0.8912509f // -1.0 dBTP

internal data class DecodedWav(
    val sampleRateHz: Int,
    val channels: Int,
    val samples: FloatArray,
) {
    val frameCount: Int
        get() = if (channels > 0) samples.size / channels else 0

    val durationSeconds: Double
        get() = if (sampleRateHz > 0) frameCount.toDouble() / sampleRateHz.toDouble() else 0.0
}

internal object WavFloatIo {
    private const val WAVE_FORMAT_PCM = 1
    private const val WAVE_FORMAT_IEEE_FLOAT = 3
    private const val WAVE_FORMAT_EXTENSIBLE = 0xFFFE

    /**
     * Reads an IEEE Float32 or 16-bit PCM WAV file into normalized interleaved Float32 samples.
     */
    fun readWav(file: File): DecodedWav? {
        if (!file.isFile || file.length() < 44L) return null
        return runCatching {
            RandomAccessFile(file, "r").use { raf ->
                val header = ByteArray(12)
                if (raf.read(header) != 12) return null
                if (String(header, 0, 4, Charsets.US_ASCII) != "RIFF") return null
                if (String(header, 8, 4, Charsets.US_ASCII) != "WAVE") return null

                var audioFormat = 0
                var channels = 0
                var sampleRate = 0
                var bitsPerSample = 0
                var dataOffset = -1L
                var dataSize = 0L

                val chunkHeader = ByteArray(8)
                while (raf.filePointer + 8L <= raf.length()) {
                    if (raf.read(chunkHeader) != 8) break
                    val chunkId = String(chunkHeader, 0, 4, Charsets.US_ASCII)
                    val chunkSize = ByteBuffer.wrap(chunkHeader, 4, 4)
                        .order(ByteOrder.LITTLE_ENDIAN)
                        .int
                        .toLong() and 0xFFFFFFFFL
                    val chunkStart = raf.filePointer

                    when (chunkId) {
                        "fmt " -> {
                            val fmtLen = min(chunkSize, 40L).toInt()
                            if (fmtLen < 16) return null
                            val fmtBytes = ByteArray(fmtLen)
                            if (raf.read(fmtBytes) != fmtLen) return null
                            val bb = ByteBuffer.wrap(fmtBytes).order(ByteOrder.LITTLE_ENDIAN)
                            audioFormat = bb.short.toInt() and 0xFFFF
                            channels = bb.short.toInt() and 0xFFFF
                            sampleRate = bb.int
                            bb.int // byteRate
                            bb.short // blockAlign
                            bitsPerSample = bb.short.toInt() and 0xFFFF
                            if (audioFormat == WAVE_FORMAT_EXTENSIBLE && fmtLen >= 26) {
                                audioFormat = bb.getShort(24).toInt() and 0xFFFF
                            }
                        }

                        "data" -> {
                            dataOffset = chunkStart
                            dataSize = min(chunkSize, raf.length() - chunkStart)
                        }
                    }

                    val nextPos = chunkStart + chunkSize + (chunkSize and 1L)
                    if (nextPos <= chunkStart || nextPos > raf.length()) break
                    raf.seek(nextPos)
                }

                if (dataOffset < 0L || channels <= 0 || sampleRate <= 0) return null
                if (audioFormat != WAVE_FORMAT_IEEE_FLOAT && audioFormat != WAVE_FORMAT_PCM) return null
                if (audioFormat == WAVE_FORMAT_IEEE_FLOAT && bitsPerSample != 32) return null
                if (audioFormat == WAVE_FORMAT_PCM && bitsPerSample != 16) return null

                val bytesPerSample = bitsPerSample / 8
                val totalSamples = (dataSize / bytesPerSample).toInt()
                val alignedSamples = totalSamples - (totalSamples % channels)
                if (alignedSamples <= 0) {
                    return DecodedWav(sampleRate, channels, FloatArray(0))
                }

                raf.seek(dataOffset)
                val out = FloatArray(alignedSamples)
                val chunkByteSize = 65_536 - (65_536 % (bytesPerSample * channels))
                val buf = ByteArray(max(chunkByteSize, bytesPerSample * channels))
                var outIdx = 0
                while (outIdx < alignedSamples) {
                    val remainingBytes = (alignedSamples - outIdx) * bytesPerSample
                    val toRead = min(buf.size, remainingBytes)
                    val n = raf.read(buf, 0, toRead)
                    if (n <= 0) break
                    val bb = ByteBuffer.wrap(buf, 0, n).order(ByteOrder.LITTLE_ENDIAN)
                    if (audioFormat == WAVE_FORMAT_IEEE_FLOAT) {
                        val count = n / 4
                        for (i in 0 until count) {
                            val v = bb.float
                            out[outIdx++] = if (v.isFinite()) v else 0f
                        }
                    } else {
                        val count = n / 2
                        for (i in 0 until count) {
                            out[outIdx++] = bb.short.toFloat() / 32_768f
                        }
                    }
                }
                DecodedWav(sampleRate, channels, out)
            }
        }.getOrNull()
    }

    /**
     * Resamples interleaved PCM (1 or 2 channels) to [targetRateHz] using linear interpolation.
     */
    fun resampleInterleaved(
        input: FloatArray,
        channels: Int,
        sourceRateHz: Int,
        targetRateHz: Int = SINGEE_SAMPLE_RATE_HZ,
    ): FloatArray {
        if (input.isEmpty() || channels <= 0 || sourceRateHz <= 0 || targetRateHz <= 0) {
            return FloatArray(0)
        }
        val inFrames = input.size / channels
        if (inFrames <= 0) return FloatArray(0)
        if (sourceRateHz == targetRateHz || inFrames == 1) {
            return input.copyOf(inFrames * channels)
        }
        val outFrames = max(1, (inFrames.toDouble() * targetRateHz.toDouble() / sourceRateHz.toDouble()).roundToInt())
        val out = FloatArray(outFrames * channels)
        val step = sourceRateHz.toDouble() / targetRateHz.toDouble()
        for (frame in 0 until outFrames) {
            val pos = frame * step
            val i0 = min(pos.toInt(), inFrames - 1)
            val i1 = min(i0 + 1, inFrames - 1)
            val frac = (pos - i0).toFloat()
            val outBase = frame * channels
            val base0 = i0 * channels
            val base1 = i1 * channels
            for (ch in 0 until channels) {
                val s0 = input[base0 + ch]
                val s1 = input[base1 + ch]
                out[outBase + ch] = s0 + (s1 - s0) * frac
            }
        }
        return out
    }

    /**
     * Converts 1-channel or N-channel interleaved PCM into interleaved stereo (2-channel) Float32.
     */
    fun toInterleavedStereo(input: FloatArray, channels: Int): FloatArray {
        if (input.isEmpty() || channels <= 0) return FloatArray(0)
        val frames = input.size / channels
        if (frames <= 0) return FloatArray(0)
        if (channels == 2) return input.copyOf(frames * 2)
        val out = FloatArray(frames * 2)
        if (channels == 1) {
            for (i in 0 until frames) {
                val s = input[i]
                out[i * 2] = s
                out[i * 2 + 1] = s
            }
        } else {
            for (i in 0 until frames) {
                val base = i * channels
                out[i * 2] = input[base]
                out[i * 2 + 1] = input[base + 1]
            }
        }
        return out
    }

    /**
     * Computes a C1-continuous soft-limited sample matching Singee's `-1.0 dBTP` export ceiling.
     */
    fun softLimit(sample: Float): Float {
        if (!sample.isFinite()) return 0f
        val ceiling = SINGEE_EXPORT_CEILING
        val knee = ceiling * 0.75f
        val magnitude = abs(sample)
        if (magnitude <= knee) return sample
        val excess = magnitude - knee
        val headroom = ceiling - knee
        val shaped = knee + headroom * (excess / (excess + headroom))
        return if (sample >= 0f) min(shaped, ceiling) else -min(shaped, ceiling)
    }

    fun dbToLinear(db: Double): Float {
        if (!db.isFinite()) return 1f
        val clamped = db.coerceIn(-60.0, 24.0)
        if (clamped <= -59.99) return 0f
        return 10.0.pow(clamped / 20.0).toFloat()
    }

    /**
     * Computes aligned vocal frame index for a timeline frame given [alignmentOffsetMs].
     * Mirrors Mac/iOS/Rust sign convention: `vocal[m]` aligns with `bgm[m + offset]`,
     * so `vocalFrame = timelineFrame - offsetFrames` (negative offset skips vocal latency).
     */
    fun vocalFrameForTimeline(timelineFrame: Long, alignmentOffsetMs: Double, sampleRateHz: Int = SINGEE_SAMPLE_RATE_HZ): Long {
        val safeOffset = if (alignmentOffsetMs.isFinite()) alignmentOffsetMs.coerceIn(-10_000.0, 10_000.0) else 0.0
        val offsetFrames = ((safeOffset / 1_000.0) * sampleRateHz.toDouble()).roundToInt().toLong()
        return timelineFrame - offsetFrames
    }

    fun peakAndRms(samples: FloatArray, count: Int = samples.size): Pair<Float, Float> {
        val n = min(count, samples.size)
        if (n <= 0) return 0f to 0f
        var peak = 0f
        var sumSq = 0.0
        for (i in 0 until n) {
            val s = samples[i]
            val a = if (s.isFinite()) abs(s) else 0f
            if (a > peak) peak = a
            sumSq += a.toDouble() * a.toDouble()
        }
        val rms = sqrt(sumSq / n.toDouble()).toFloat()
        return peak to rms
    }
}
