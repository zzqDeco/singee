// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.audio

import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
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
     * Downmixes mono, stereo, or N-channel interleaved PCM into mono Float32,
     * sanitizing non-finite values to `0f`.
     */
    fun toMono(input: FloatArray, channels: Int): FloatArray {
        if (input.isEmpty() || channels <= 0) return FloatArray(0)
        val frames = input.size / channels
        if (frames <= 0) return FloatArray(0)
        val out = FloatArray(frames)
        if (channels == 1) {
            for (i in 0 until frames) {
                val s = input[i]
                out[i] = if (s.isFinite()) s else 0f
            }
        } else if (channels == 2) {
            for (i in 0 until frames) {
                val l = input[i * 2]
                val r = input[i * 2 + 1]
                val sl = if (l.isFinite()) l else 0f
                val sr = if (r.isFinite()) r else 0f
                out[i] = 0.5f * (sl + sr)
            }
        } else {
            val inv = 1f / channels.toFloat()
            for (i in 0 until frames) {
                val base = i * channels
                var sum = 0f
                for (ch in 0 until channels) {
                    val s = input[base + ch]
                    if (s.isFinite()) sum += s
                }
                out[i] = sum * inv
            }
        }
        return out
    }

    /**
     * Atomically writes a 44-byte-header IEEE-754 Float32 WAV file (`fsync` + atomic replace),
     * sanitizing non-finite values to `0f`.
     */
    fun writeWavFloat32Atomic(
        targetFile: File,
        channels: Int,
        sampleRateHz: Int = SINGEE_SAMPLE_RATE_HZ,
        interleavedSamples: FloatArray,
    ) {
        require(channels == 1 || channels == 2) { "Unsupported WAV channels: $channels" }
        require(sampleRateHz > 0) { "Invalid sample rate: $sampleRateHz" }
        require(interleavedSamples.isNotEmpty() && interleavedSamples.size % channels == 0) {
            "Sample buffer must be non-empty and aligned to $channels channels"
        }

        val dataBytesLong = interleavedSamples.size.toLong() * 4L
        require(dataBytesLong <= (0xFFFFFFFFL - 36L)) { "WAV file exceeds RIFF 4 GiB limit" }
        val dataBytes = dataBytesLong.toInt()
        val riffSize = 36 + dataBytes
        val blockAlign = channels * 4
        val byteRate = sampleRateHz * blockAlign

        val parent = targetFile.absoluteFile.parentFile
            ?: throw IllegalArgumentException("Target WAV has no parent directory")
        if (!parent.exists() && !parent.mkdirs()) {
            throw java.io.IOException("Failed to create parent directory for WAV output")
        }
        val tmpFile = File(parent, ".${targetFile.name}.${System.nanoTime()}.tmp")
        var succeeded = false
        try {
            FileOutputStream(tmpFile).use { fos ->
                val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
                header.put('R'.code.toByte())
                header.put('I'.code.toByte())
                header.put('F'.code.toByte())
                header.put('F'.code.toByte())
                header.putInt(riffSize)
                header.put('W'.code.toByte())
                header.put('A'.code.toByte())
                header.put('V'.code.toByte())
                header.put('E'.code.toByte())
                header.put('f'.code.toByte())
                header.put('m'.code.toByte())
                header.put('t'.code.toByte())
                header.put(' '.code.toByte())
                header.putInt(16)
                header.putShort(WAVE_FORMAT_IEEE_FLOAT.toShort())
                header.putShort(channels.toShort())
                header.putInt(sampleRateHz)
                header.putInt(byteRate)
                header.putShort(blockAlign.toShort())
                header.putShort(32.toShort())
                header.put('d'.code.toByte())
                header.put('a'.code.toByte())
                header.put('t'.code.toByte())
                header.put('a'.code.toByte())
                header.putInt(dataBytes)
                fos.write(header.array())

                val chunkFloats = 16_384
                val byteBuf = ByteBuffer.allocate(chunkFloats * 4).order(ByteOrder.LITTLE_ENDIAN)
                val backing = byteBuf.array()
                var offset = 0
                while (offset < interleavedSamples.size) {
                    val count = min(chunkFloats, interleavedSamples.size - offset)
                    byteBuf.clear()
                    for (i in 0 until count) {
                        val v = interleavedSamples[offset + i]
                        byteBuf.putFloat(if (v.isFinite()) v else 0f)
                    }
                    fos.write(backing, 0, count * 4)
                    offset += count
                }
                fos.flush()
                fos.fd.sync()
            }
            try {
                Files.move(
                    tmpFile.toPath(),
                    targetFile.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE,
                )
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(
                    tmpFile.toPath(),
                    targetFile.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                )
            }
            succeeded = true
        } finally {
            if (!succeeded && tmpFile.exists()) {
                tmpFile.delete()
            }
        }
    }

    /**
     * Atomically writes planar stereo Float32 arrays (`left`, `right`) directly into a
     * 44-byte-header IEEE-754 Float32 WAV file (`fsync` + atomic replace) without allocating
     * an intermediate interleaved stereo buffer, sanitizing non-finite values to `0f`.
     */
    fun writeStereoPlanarFloat32Atomic(
        targetFile: File,
        left: FloatArray,
        right: FloatArray,
        sampleRateHz: Int = SINGEE_SAMPLE_RATE_HZ,
    ) {
        require(sampleRateHz > 0) { "Invalid sample rate: $sampleRateHz" }
        require(left.isNotEmpty() && left.size == right.size) {
            "Planar stereo buffers must be non-empty and equal length"
        }

        val totalFrames = left.size
        val dataBytesLong = totalFrames.toLong() * 8L
        require(dataBytesLong <= (0xFFFFFFFFL - 36L)) { "WAV file exceeds RIFF 4 GiB limit" }
        val dataBytes = dataBytesLong.toInt()
        val riffSize = 36 + dataBytes
        val blockAlign = 8
        val byteRate = sampleRateHz * blockAlign

        val parent = targetFile.absoluteFile.parentFile
            ?: throw IllegalArgumentException("Target WAV has no parent directory")
        if (!parent.exists() && !parent.mkdirs()) {
            throw java.io.IOException("Failed to create parent directory for WAV output")
        }
        val tmpFile = File(parent, ".${targetFile.name}.${System.nanoTime()}.tmp")
        var succeeded = false
        try {
            FileOutputStream(tmpFile).use { fos ->
                val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
                header.put('R'.code.toByte())
                header.put('I'.code.toByte())
                header.put('F'.code.toByte())
                header.put('F'.code.toByte())
                header.putInt(riffSize)
                header.put('W'.code.toByte())
                header.put('A'.code.toByte())
                header.put('V'.code.toByte())
                header.put('E'.code.toByte())
                header.put('f'.code.toByte())
                header.put('m'.code.toByte())
                header.put('t'.code.toByte())
                header.put(' '.code.toByte())
                header.putInt(16)
                header.putShort(WAVE_FORMAT_IEEE_FLOAT.toShort())
                header.putShort(2.toShort())
                header.putInt(sampleRateHz)
                header.putInt(byteRate)
                header.putShort(blockAlign.toShort())
                header.putShort(32.toShort())
                header.put('d'.code.toByte())
                header.put('a'.code.toByte())
                header.put('t'.code.toByte())
                header.put('a'.code.toByte())
                header.putInt(dataBytes)
                fos.write(header.array())

                val chunkFrames = 8_192
                val byteBuf = ByteBuffer.allocate(chunkFrames * 8).order(ByteOrder.LITTLE_ENDIAN)
                val backing = byteBuf.array()
                var frameOffset = 0
                while (frameOffset < totalFrames) {
                    val count = min(chunkFrames, totalFrames - frameOffset)
                    byteBuf.clear()
                    for (i in 0 until count) {
                        val l = left[frameOffset + i]
                        val r = right[frameOffset + i]
                        byteBuf.putFloat(if (l.isFinite()) l else 0f)
                        byteBuf.putFloat(if (r.isFinite()) r else 0f)
                    }
                    fos.write(backing, 0, count * 8)
                    frameOffset += count
                }
                fos.flush()
                fos.fd.sync()
            }
            try {
                Files.move(
                    tmpFile.toPath(),
                    targetFile.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE,
                )
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(
                    tmpFile.toPath(),
                    targetFile.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                )
            }
            succeeded = true
        } finally {
            if (!succeeded && tmpFile.exists()) {
                tmpFile.delete()
            }
        }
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

    /**
     * Encodes [count] floats from [samples] into packed little-endian IEEE-754 bytes
     * to avoid per-float JVM boxing across UniFFI boundaries.
     */
    fun floatsToLeBytes(samples: FloatArray, count: Int = samples.size): ByteArray {
        val n = count.coerceIn(0, samples.size)
        if (n == 0) return ByteArray(0)
        val out = ByteArray(n * 4)
        val bb = ByteBuffer.wrap(out).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until n) {
            bb.putFloat(samples[i])
        }
        return out
    }

    /**
     * Fast strided waveform peak extractor for UI timelines. Parses only the RIFF header
     * and samples up to 96 frames per bucket across `buckets` evenly spaced windows without
     * loading the full WAV file into memory.
     */
    fun extractWaveformPeaks(file: File, buckets: Int = 112): List<Float> {
        if (buckets <= 0 || !file.isFile || file.length() < 44L) return emptyList()
        return runCatching {
            RandomAccessFile(file, "r").use { raf ->
                val header = ByteArray(12)
                if (raf.read(header) != 12) return emptyList()
                if (String(header, 0, 4, Charsets.US_ASCII) != "RIFF") return emptyList()
                if (String(header, 8, 4, Charsets.US_ASCII) != "WAVE") return emptyList()

                var audioFormat = 0
                var channels = 0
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
                            if (fmtLen < 16) return emptyList()
                            val fmtBytes = ByteArray(fmtLen)
                            if (raf.read(fmtBytes) != fmtLen) return emptyList()
                            val bb = ByteBuffer.wrap(fmtBytes).order(ByteOrder.LITTLE_ENDIAN)
                            audioFormat = bb.short.toInt() and 0xFFFF
                            channels = bb.short.toInt() and 0xFFFF
                            bb.int // sampleRate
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

                if (dataOffset < 0L || channels <= 0) return emptyList()
                val isFloat32 = audioFormat == WAVE_FORMAT_IEEE_FLOAT && bitsPerSample == 32
                val isPcm16 = audioFormat == WAVE_FORMAT_PCM && bitsPerSample == 16
                if (!isFloat32 && !isPcm16) return emptyList()

                val bytesPerSample = bitsPerSample / 8
                val frameBytes = bytesPerSample * channels
                val totalFrames = dataSize / frameBytes.toLong()
                if (totalFrames <= 0L) return emptyList()

                val rawPeaks = FloatArray(buckets)
                var maxPeak = 0f
                val framesPerWindow = min(96L, max(1L, totalFrames / buckets.toLong())).toInt()
                val buf = ByteArray(framesPerWindow * frameBytes)

                for (b in 0 until buckets) {
                    val startFrame = ((totalFrames * b.toLong()) / buckets.toLong())
                        .coerceIn(0L, max(0L, totalFrames - framesPerWindow.toLong()))
                    raf.seek(dataOffset + startFrame * frameBytes.toLong())
                    val nRead = raf.read(buf, 0, buf.size)
                    if (nRead <= 0) continue
                    val bb = ByteBuffer.wrap(buf, 0, nRead).order(ByteOrder.LITTLE_ENDIAN)
                    val sampleCount = nRead / bytesPerSample
                    var bucketPeak = 0f
                    if (isFloat32) {
                        for (i in 0 until sampleCount) {
                            val v = bb.float
                            if (v.isFinite()) {
                                val a = abs(v)
                                if (a > bucketPeak) bucketPeak = a
                            }
                        }
                    } else {
                        for (i in 0 until sampleCount) {
                            val a = abs(bb.short.toFloat() / 32_768f)
                            if (a > bucketPeak) bucketPeak = a
                        }
                    }
                    rawPeaks[b] = bucketPeak
                    if (bucketPeak > maxPeak) maxPeak = bucketPeak
                }

                if (maxPeak <= 1e-5f) {
                    return List(buckets) { 0f }
                }
                val normScale = 1f / maxPeak
                rawPeaks.map { p ->
                    if (p <= 1e-5f) 0f else (p * normScale).coerceIn(0.05f, 1f)
                }
            }
        }.getOrDefault(emptyList())
    }
}
