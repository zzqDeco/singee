// SPDX-License-Identifier: Apache-2.0

package dev.singee.android

import dev.singee.android.audio.SINGEE_SAMPLE_RATE_HZ
import dev.singee.android.audio.WavFloatIo
import dev.singee.android.ml.AndroidModelPackCatalog
import dev.singee.android.ml.AndroidOfflineEchoCanceller
import dev.singee.android.ml.DfNet3DspProcessor
import dev.singee.android.ml.DfNet3ModelConfig
import dev.singee.android.ml.VoxGlueOnnxConfig
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin
import kotlin.random.Random

class AndroidDspAndMemoryRegressionTest {
    @Test
    fun writeStereoPlanarFloat32AtomicMatchesInterleavedAndSanitizesNonFinite() {
        val dir = Files.createTempDirectory("singee_planar_wav_test_").toFile()
        try {
            // Spans multiple 8,192-frame internal streaming chunks.
            val totalFrames = 20_000
            val left = FloatArray(totalFrames) { i ->
                (0.45 * sin(2.0 * PI * 310.0 * i / SINGEE_SAMPLE_RATE_HZ.toDouble())).toFloat()
            }
            val right = FloatArray(totalFrames) { i ->
                (0.35 * cos(2.0 * PI * 520.0 * i / SINGEE_SAMPLE_RATE_HZ.toDouble())).toFloat()
            }
            // Inject non-finite samples across chunk boundaries.
            left[0] = Float.NaN
            right[8_191] = Float.POSITIVE_INFINITY
            left[8_192] = Float.NEGATIVE_INFINITY
            right[19_999] = Float.NaN

            val interleaved = FloatArray(totalFrames * 2)
            for (i in 0 until totalFrames) {
                interleaved[i * 2] = left[i]
                interleaved[i * 2 + 1] = right[i]
            }

            val planarFile = File(dir, "planar.wav")
            val interleavedFile = File(dir, "interleaved.wav")
            WavFloatIo.writeStereoPlanarFloat32Atomic(planarFile, left, right, SINGEE_SAMPLE_RATE_HZ)
            WavFloatIo.writeWavFloat32Atomic(interleavedFile, 2, SINGEE_SAMPLE_RATE_HZ, interleaved)

            assertArrayEquals(
                "Planar stereo WAV must be byte-identical to interleaved WAV",
                interleavedFile.readBytes(),
                planarFile.readBytes(),
            )

            val decoded = WavFloatIo.readWav(planarFile)
            assertNotNull(decoded)
            assertEquals(2, decoded!!.channels)
            assertEquals(SINGEE_SAMPLE_RATE_HZ, decoded.sampleRateHz)
            assertEquals(totalFrames, decoded.frameCount)
            assertEquals(0f, decoded.samples[0], 0f)
            assertEquals(0f, decoded.samples[8_191 * 2 + 1], 0f)
            assertEquals(0f, decoded.samples[8_192 * 2], 0f)
            assertEquals(0f, decoded.samples[19_999 * 2 + 1], 0f)
            for (i in 1 until totalFrames) {
                val expectedL = if (left[i].isFinite()) left[i] else 0f
                val expectedR = if (right[i].isFinite()) right[i] else 0f
                assertEquals(expectedL, decoded.samples[i * 2], 0f)
                assertEquals(expectedR, decoded.samples[i * 2 + 1], 0f)
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun dfNet3ApplyEnhancementInPlaceIsBitExactWithOutOfPlaceWithAndWithoutAttenLimit() {
        val cfg = DfNet3ModelConfig.default48k
        val dsp = DfNet3DspProcessor(cfg)
        val rng = Random(2026)

        // Verify both multi-frame streams and short edge cases (< backLook frames).
        for (numFrames in listOf(1, 2, 3, 40)) {
            val totalTf = numFrames * dsp.freqBins
            val origRe = FloatArray(totalTf) { (rng.nextFloat() * 2f - 1f) * 0.5f }
            val origIm = FloatArray(totalTf) { (rng.nextFloat() * 2f - 1f) * 0.5f }
            val erbMasks = FloatArray(numFrames * cfg.nbErb) { rng.nextFloat() }
            val dfCoefs = FloatArray(numFrames * cfg.nbDf * cfg.dfOrder * 2) { (rng.nextFloat() * 2f - 1f) * 0.4f }

            // Include non-finite mask and coefficient values to check identical sanitization.
            if (numFrames >= 3) {
                erbMasks[cfg.nbErb + 1] = Float.NaN
                dfCoefs[cfg.nbDf * cfg.dfOrder * 2] = Float.POSITIVE_INFINITY
            }

            for (attenLimit in listOf(null, 12f)) {
                val ref = dsp.applyEnhancement(
                    specRe = origRe,
                    specIm = origIm,
                    erbMasks = erbMasks,
                    dfCoefs = dfCoefs,
                    numFrames = numFrames,
                    attenuationLimitDb = attenLimit,
                )
                val inPlaceRe = origRe.copyOf()
                val inPlaceIm = origIm.copyOf()
                dsp.applyEnhancementInPlace(
                    specRe = inPlaceRe,
                    specIm = inPlaceIm,
                    erbMasks = erbMasks,
                    dfCoefs = dfCoefs,
                    numFrames = numFrames,
                    attenuationLimitDb = attenLimit,
                )

                var maxDiff = 0f
                for (i in 0 until totalTf) {
                    val dr = abs(ref.outRe[i] - inPlaceRe[i])
                    val di = abs(ref.outIm[i] - inPlaceIm[i])
                    if (dr > maxDiff) maxDiff = dr
                    if (di > maxDiff) maxDiff = di
                }
                assertTrue(
                    "applyEnhancementInPlace diverged (numFrames=$numFrames, attenLimit=$attenLimit): maxDiff=$maxDiff",
                    maxDiff <= 1e-6f,
                )
            }
        }

        // Verify in-place convLookahead shift in extractShiftedFeatures matches unshifted + manual shift.
        val unshiftedDsp = DfNet3DspProcessor(cfg.copy(convLookahead = 0))
        val samples = FloatArray(SINGEE_SAMPLE_RATE_HZ / 2) { i ->
            (0.25 * sin(2.0 * PI * 440.0 * i / SINGEE_SAMPLE_RATE_HZ.toDouble())).toFloat()
        }
        val spec = dsp.analyzeWithLatencyPad(samples)
        val rawFeat = unshiftedDsp.extractShiftedFeatures(spec.specRe, spec.specIm, spec.numFrames)
        val shiftedFeat = dsp.extractShiftedFeatures(spec.specRe, spec.specIm, spec.numFrames)
        val lookahead = cfg.convLookahead
        val validFrames = spec.numFrames - lookahead
        for (t in 0 until validFrames) {
            for (b in 0 until cfg.nbErb) {
                assertEquals(
                    rawFeat.featErb[(t + lookahead) * cfg.nbErb + b],
                    shiftedFeat.featErb[t * cfg.nbErb + b],
                    1e-6f,
                )
            }
            for (f in 0 until cfg.nbDf) {
                assertEquals(
                    rawFeat.featSpecRe[(t + lookahead) * cfg.nbDf + f],
                    shiftedFeat.featSpecRe[t * cfg.nbDf + f],
                    1e-6f,
                )
                assertEquals(
                    rawFeat.featSpecIm[(t + lookahead) * cfg.nbDf + f],
                    shiftedFeat.featSpecIm[t * cfg.nbDf + f],
                    1e-6f,
                )
            }
        }
        for (t in validFrames until spec.numFrames) {
            for (b in 0 until cfg.nbErb) {
                assertEquals(0f, shiftedFeat.featErb[t * cfg.nbErb + b], 0f)
            }
            for (f in 0 until cfg.nbDf) {
                assertEquals(0f, shiftedFeat.featSpecRe[t * cfg.nbDf + f], 0f)
                assertEquals(0f, shiftedFeat.featSpecIm[t * cfg.nbDf + f], 0f)
            }
        }
    }

    @Test
    fun offlineEchoCancellerSuppressesSyntheticDelayedStereoBleed() = runBlocking {
        val totalFrames = (SINGEE_SAMPLE_RATE_HZ * 2.5).toInt() // 2.5 s at 48 kHz
        val rng = Random(9001)
        val bgmL = FloatArray(totalFrames)
        val bgmR = FloatArray(totalFrames)

        // Generate broadband stereo accompaniment with distinct L/R signals.
        var lpL = 0f
        var lpR = 0f
        for (i in 0 until totalFrames) {
            val nL = rng.nextFloat() * 2f - 1f
            val nR = rng.nextFloat() * 2f - 1f
            lpL = 0.72f * lpL + 0.28f * nL
            lpR = 0.68f * lpR + 0.32f * nR
            val t = i.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble()
            bgmL[i] = (0.45f * lpL + 0.15f * sin(2.0 * PI * 180.0 * t).toFloat()).coerceIn(-0.95f, 0.95f)
            bgmR[i] = (0.45f * lpR + 0.15f * cos(2.0 * PI * 270.0 * t).toFloat()).coerceIn(-0.95f, 0.95f)
        }

        val trueLagSamples = 1_440 // 30.0 ms at 48 kHz
        val vocalWithBleed = FloatArray(totalFrames) { i ->
            val dryVocal = if (i in 24_000 until 48_000) {
                (0.06 * sin(2.0 * PI * 330.0 * i / SINGEE_SAMPLE_RATE_HZ.toDouble())).toFloat()
            } else {
                0f
            }
            val src = i - trueLagSamples
            val bleed = if (src in 0 until totalFrames) {
                0.42f * bgmL[src] + 0.31f * bgmR[src]
            } else {
                0f
            }
            dryVocal + bleed
        }

        val result = AndroidOfflineEchoCanceller.cancelEchoSamples(
            vocal = vocalWithBleed,
            bgmL = bgmL,
            bgmR = bgmR,
            hintDelayMs = 25.0,
            preserveNaturalResidualForNeuralStage = true,
        )

        assertTrue("Expected speaker bleed detection (z=${result.peakZScore})", result.detectedBleed)
        assertTrue(
            "Expected delay near 30 ms, got ${result.estimatedDelayMs} ms",
            abs(result.estimatedDelayMs - 30.0) <= 2.0,
        )
        assertTrue(
            "Expected ERLE > 8.0 dB on synthetic stereo bleed, got ${result.erleDb} dB",
            result.erleDb > 8.0,
        )
        assertNotNull(result.cleanedSamples)
        assertEquals(totalFrames, result.cleanedSamples!!.size)

        // Control: uncorrelated vocal signal should NOT trigger false bleed cancellation.
        val cleanVocal = FloatArray(totalFrames) { i ->
            (0.2 * sin(2.0 * PI * 440.0 * i / SINGEE_SAMPLE_RATE_HZ.toDouble())).toFloat()
        }
        val control = AndroidOfflineEchoCanceller.cancelEchoSamples(
            vocal = cleanVocal,
            bgmL = bgmL,
            bgmR = bgmR,
            hintDelayMs = 0.0,
        )
        assertFalse("Uncorrelated vocal should not detect bleed (z=${control.peakZScore})", control.detectedBleed)
        assertNull(control.cleanedSamples)
    }

    @Test
    fun floatsToLeBytesEncodesLittleEndianIeee754BitExact() {
        val samples = floatArrayOf(
            0f,
            -0f,
            1f,
            -1f,
            0.25f,
            -0.75f,
            Float.MAX_VALUE,
            Float.MIN_VALUE,
            Float.POSITIVE_INFINITY,
            Float.NEGATIVE_INFINITY,
            Float.NaN,
        )
        val bytes = WavFloatIo.floatsToLeBytes(samples)
        assertEquals(samples.size * 4, bytes.size)

        val bb = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        for (i in samples.indices) {
            val expectedBits = java.lang.Float.floatToRawIntBits(samples[i])
            val actualBits = bb.int
            assertEquals("Mismatch at index $i", expectedBits, actualBits)
        }

        // Prefix count and empty inputs.
        val prefix = WavFloatIo.floatsToLeBytes(samples, count = 3)
        assertEquals(12, prefix.size)
        assertArrayEquals(bytes.copyOf(12), prefix)
        assertEquals(0, WavFloatIo.floatsToLeBytes(samples, count = 0).size)
        assertEquals(0, WavFloatIo.floatsToLeBytes(FloatArray(0)).size)
    }

    @Test
    fun voxGlueCatalogIs043AndOnnxConfigSupportsV4AndV5GlobalParams() {
        val general = AndroidModelPackCatalog.entry(AndroidModelPackCatalog.VOXGLUE_GENERAL_ID)
        val dfnet3 = AndroidModelPackCatalog.entry(AndroidModelPackCatalog.VOXGLUE_DFNET3_ID)
        assertNotNull(general)
        assertNotNull(dfnet3)
        assertEquals("0.4.3", general!!.version)
        assertEquals("0.4.3", dfnet3!!.version)
        assertTrue(general.attribution.contains("VoxGlue v4.3"))
        assertTrue(dfnet3.attribution.contains("VoxGlue v4.3"))

        assertEquals(10, VoxGlueOnnxConfig.defaultV4.numGlobalParams)
        assertEquals(13, VoxGlueOnnxConfig(numGlobalParams = 13).numGlobalParams)
    }
}
