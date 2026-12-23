// SPDX-License-Identifier: Apache-2.0

package dev.singee.android

import dev.singee.android.audio.SINGEE_EXPORT_CEILING
import dev.singee.android.audio.SINGEE_SAMPLE_RATE_HZ
import dev.singee.android.audio.WavFloatIo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs

class AudioUtilsTest {
    @Test
    fun readWavDecodesIeeeFloat32MonoAndSanitizesNonFinite() {
        val tmp = File.createTempFile("singee-wav-float-", ".wav")
        try {
            val samples = floatArrayOf(0.25f, -0.5f, Float.NaN, Float.POSITIVE_INFINITY)
            writeFloatWav(tmp, sampleRate = SINGEE_SAMPLE_RATE_HZ, channels = 1, samples = samples)

            val decoded = WavFloatIo.readWav(tmp)
            assertNotNull(decoded)
            assertEquals(SINGEE_SAMPLE_RATE_HZ, decoded!!.sampleRateHz)
            assertEquals(1, decoded.channels)
            assertEquals(4, decoded.frameCount)
            assertEquals(0.25f, decoded.samples[0], 1e-6f)
            assertEquals(-0.5f, decoded.samples[1], 1e-6f)
            assertEquals(0.0f, decoded.samples[2], 1e-6f)
            assertEquals(0.0f, decoded.samples[3], 1e-6f)
        } finally {
            tmp.delete()
        }
    }

    @Test
    fun resampleInterleavedUpsamples44100To48000() {
        val inFrames = 441
        val input = FloatArray(inFrames * 2) { idx ->
            val frame = idx / 2
            frame.toFloat() / inFrames.toFloat()
        }
        val out = WavFloatIo.resampleInterleaved(input, channels = 2, sourceRateHz = 44_100, targetRateHz = 48_000)
        assertEquals(480 * 2, out.size)
        assertEquals(0f, out[0], 1e-5f)
        assertTrue(out.last() > 0.99f)
    }

    @Test
    fun vocalFrameForTimelineMatchesCoreAlignmentSignConvention() {
        // Negative alignment offset (-50 ms) skips 2400 frames ahead in vocal_raw.wav.
        assertEquals(2400L, WavFloatIo.vocalFrameForTimeline(0L, -50.0, SINGEE_SAMPLE_RATE_HZ))
        // Positive alignment offset (+25 ms) delays vocal by 1200 frames.
        assertEquals(-1200L, WavFloatIo.vocalFrameForTimeline(0L, 25.0, SINGEE_SAMPLE_RATE_HZ))
    }

    @Test
    fun softLimitBoundsPeaksAndSanitizesNonFinite() {
        assertEquals(0f, WavFloatIo.softLimit(Float.NaN), 0f)
        assertEquals(0f, WavFloatIo.softLimit(Float.NEGATIVE_INFINITY), 0f)
        assertEquals(0.25f, WavFloatIo.softLimit(0.25f), 1e-6f)
        assertTrue(abs(WavFloatIo.softLimit(4.0f)) <= SINGEE_EXPORT_CEILING)
        assertTrue(abs(WavFloatIo.softLimit(-4.0f)) <= SINGEE_EXPORT_CEILING)
    }

    private fun writeFloatWav(file: File, sampleRate: Int, channels: Int, samples: FloatArray) {
        val dataBytes = samples.size * 4
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt(36 + dataBytes)
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16)
        header.putShort(3) // IEEE Float
        header.putShort(channels.toShort())
        header.putInt(sampleRate)
        header.putInt(sampleRate * channels * 4)
        header.putShort((channels * 4).toShort())
        header.putShort(32)
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(dataBytes)

        val payload = ByteBuffer.allocate(dataBytes).order(ByteOrder.LITTLE_ENDIAN)
        for (s in samples) payload.putFloat(s)

        FileOutputStream(file).use { out ->
            out.write(header.array())
            out.write(payload.array())
        }
    }
}
