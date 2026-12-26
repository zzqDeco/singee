// SPDX-License-Identifier: Apache-2.0

package dev.singee.android

import dev.singee.android.audio.SINGEE_EXPORT_CEILING
import dev.singee.android.audio.SINGEE_SAMPLE_RATE_HZ
import dev.singee.android.audio.WavFloatIo
import dev.singee.android.ui.SingeeViewModel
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

    @Test
    fun extractWaveformPeaksNormalizesMonoAndStereoWavs() {
        val monoTmp = File.createTempFile("singee-peaks-mono-", ".wav")
        val stereoTmp = File.createTempFile("singee-peaks-stereo-", ".wav")
        try {
            val monoSamples = FloatArray(1600) { i -> if (i in 400..799) 0.5f else if (i in 1200..1599) 0.25f else 0f }
            WavFloatIo.writeWavFloat32Atomic(monoTmp, 1, SINGEE_SAMPLE_RATE_HZ, monoSamples)
            val monoPeaks = WavFloatIo.extractWaveformPeaks(monoTmp, buckets = 8)
            assertEquals(8, monoPeaks.size)
            assertEquals(0f, monoPeaks[0], 1e-5f)
            assertEquals(1f, monoPeaks[2], 1e-4f)
            assertEquals(0.5f, monoPeaks[6], 1e-4f)

            val stereoSamples = FloatArray(3200) { i -> if (i in 0..799 && i % 2 == 1) 0.8f else 0.2f }
            WavFloatIo.writeWavFloat32Atomic(stereoTmp, 2, SINGEE_SAMPLE_RATE_HZ, stereoSamples)
            val stereoPeaks = WavFloatIo.extractWaveformPeaks(stereoTmp, buckets = 8)
            assertEquals(8, stereoPeaks.size)
            assertEquals(1f, stereoPeaks[0], 1e-4f)
            assertEquals(0.25f, stereoPeaks[6], 1e-4f)
        } finally {
            monoTmp.delete()
            stereoTmp.delete()
        }
    }

    @Test
    fun formatProjectTitleHumanizesTakeIdsAndPreservesCustomNames() {
        assertEquals("12-24 10:57", SingeeViewModel.formatProjectTitle(null, "take-20261224-105713"))
        assertEquals("12-24 10:57", SingeeViewModel.formatProjectTitle("   ", "take-20261224-105713-2"))
        assertEquals(
            "12月24日 10:57 录音",
            SingeeViewModel.formatProjectTitle(null, "take-20261224-105713") { month, day, hour, min ->
                "${month}月${day}日 $hour:$min 录音"
            },
        )
        assertEquals("晴天试唱", SingeeViewModel.formatProjectTitle(" 晴天试唱 ", "take-20261224-105713"))
        assertEquals("custom-id", SingeeViewModel.formatProjectTitle(null, "custom-id"))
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
