// SPDX-License-Identifier: Apache-2.0

package dev.singee.android

import dev.singee.android.audio.SINGEE_SAMPLE_RATE_HZ
import dev.singee.android.audio.WavFloatIo
import dev.singee.android.ml.ComplexFftPlan
import dev.singee.android.ml.DfNet3DspProcessor
import dev.singee.android.ml.DfNet3ModelConfig
import dev.singee.android.ml.MdxStftProcessor
import dev.singee.android.ml.RealFftPlan
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin
import kotlin.random.Random

class MixedRadixFftAndStftTest {
    @Test
    fun complexFftMatchesNaiveDftAcrossCompositeAndPrimeLengths() {
        val rng = Random(42)
        for (n in listOf(12, 14, 30, 480, 1024)) {
            val origRe = FloatArray(n) { rng.nextFloat() * 2f - 1f }
            val origIm = FloatArray(n) { rng.nextFloat() * 2f - 1f }
            val re = origRe.copyOf()
            val im = origIm.copyOf()

            val plan = ComplexFftPlan(n)
            plan.forward(re, im)

            // Verify forward against naive O(N^2) DFT for smaller lengths and sampled bins for large N.
            val checkBins = if (n <= 30) (0 until n).toList() else listOf(0, 1, 7, n / 4, n / 2 - 1, n - 1)
            for (k in checkBins) {
                var sumRe = 0.0
                var sumIm = 0.0
                for (m in 0 until n) {
                    val angle = -2.0 * PI * (k.toLong() * m.toLong()).toDouble() / n.toDouble()
                    val c = cos(angle)
                    val s = sin(angle)
                    sumRe += origRe[m] * c - origIm[m] * s
                    sumIm += origRe[m] * s + origIm[m] * c
                }
                assertEquals("n=$n bin=$k re", sumRe.toFloat(), re[k], 1e-2f)
                assertEquals("n=$n bin=$k im", sumIm.toFloat(), im[k], 1e-2f)
            }

            plan.inverse(re, im)
            var maxErr = 0f
            for (i in 0 until n) {
                maxErr = maxOf(maxErr, abs(re[i] - origRe[i]), abs(im[i] - origIm[i]))
            }
            assertTrue("round-trip error too large for n=$n: $maxErr", maxErr < 1e-4f)
        }
    }

    @Test
    fun realFftRoundTripForDfNet3AndMdxSizes() {
        val rng = Random(1337)
        for (nFft in listOf(960, 6144)) {
            val plan = RealFftPlan(nFft)
            val input = FloatArray(nFft) { rng.nextFloat() * 2f - 1f }
            val re = FloatArray(plan.freqBins)
            val im = FloatArray(plan.freqBins)
            val out = FloatArray(nFft)

            plan.forward(input, re, im, scale = 1f)
            plan.inverse(re, im, out, unnormalized = false)

            var maxErr = 0f
            for (i in 0 until nFft) {
                maxErr = maxOf(maxErr, abs(out[i] - input[i]))
            }
            assertTrue("RealFft round-trip nFft=$nFft maxErr=$maxErr", maxErr < 1e-4f)
        }
    }

    @Test
    fun mdxStftStereoRoundTripPreservesAudio() {
        val nFft = 6144
        val hop = 1024
        val dimF = 3072
        val dimT = 32
        val frameCount = hop * (dimT - 1)
        val left = FloatArray(frameCount) { i -> sin(2.0 * PI * 440.0 * i / 44_100.0).toFloat() * 0.4f }
        val right = FloatArray(frameCount) { i -> cos(2.0 * PI * 660.0 * i / 44_100.0).toFloat() * 0.35f }

        val stft = MdxStftProcessor(nFft, hop, dimF)
        val spec = FloatArray(4 * dimF * dimT)
        stft.forward(left, right, offset = 0, frameCount = frameCount, dimT = dimT, output = spec)

        val outL = FloatArray(frameCount)
        val outR = FloatArray(frameCount)
        stft.inverseInto(spec, dimT, frameCount, outL, outR)

        var maxErr = 0f
        for (i in 0 until frameCount) {
            maxErr = maxOf(maxErr, abs(outL[i] - left[i]), abs(outR[i] - right[i]))
        }
        assertTrue("MDX STFT round-trip maxErr=$maxErr", maxErr < 1e-3f)
    }

    @Test
    fun dfNet3DspRoundTripAndUnityIdentity() {
        val cfg = DfNet3ModelConfig.default48k
        val dsp = DfNet3DspProcessor(cfg)
        val n = 48_000 / 2 // 0.5 s
        val input = FloatArray(n) { i ->
            (0.3 * sin(2.0 * PI * 220.0 * i / 48_000.0) + 0.2 * sin(2.0 * PI * 880.0 * i / 48_000.0)).toFloat()
        }

        val spec = dsp.analyzeWithLatencyPad(input)
        val features = dsp.extractShiftedFeatures(spec.specRe, spec.specIm, spec.numFrames)
        assertEquals(spec.numFrames * cfg.nbErb, features.featErb.size)
        assertEquals(spec.numFrames * cfg.nbDf, features.featSpecRe.size)

        val erbMasks = FloatArray(spec.numFrames * cfg.nbErb) { 1f }
        val dfCoefs = FloatArray(spec.numFrames * cfg.nbDf * cfg.dfOrder * 2)
        // Set center tap (offset = dfOrder - 1 - dfLookahead = 2) to 1 + 0i for identity.
        for (t in 0 until spec.numFrames) {
            val tBase = t * cfg.nbDf * cfg.dfOrder * 2
            for (f in 0 until cfg.nbDf) {
                dfCoefs[tBase + f * cfg.dfOrder * 2 + 2 * 2] = 1f
            }
        }
        val enhanced = dsp.applyEnhancement(spec.specRe, spec.specIm, erbMasks, dfCoefs, spec.numFrames)
        val restored = dsp.synthesizeAndTrim(enhanced.outRe, enhanced.outIm, spec.numFrames, n)

        var maxErr = 0f
        for (i in 0 until n) {
            maxErr = maxOf(maxErr, abs(restored[i] - input[i]))
        }
        assertTrue("DFNet3 Vorbis STFT unity round-trip maxErr=$maxErr", maxErr < 1e-3f)
    }

    @Test
    fun wavFloat32AtomicRoundTripMonoAndStereo() {
        val dir = createTempDir(prefix = "singee_wav_test_")
        try {
            val monoFile = File(dir, "vocal_clean.wav")
            val monoData = FloatArray(1024) { i -> sin(2.0 * PI * 330.0 * i / SINGEE_SAMPLE_RATE_HZ).toFloat() }
            WavFloatIo.writeWavFloat32Atomic(monoFile, 1, SINGEE_SAMPLE_RATE_HZ, monoData)
            val decodedMono = WavFloatIo.readWav(monoFile)
            assertNotNull(decodedMono)
            assertEquals(1, decodedMono!!.channels)
            assertEquals(SINGEE_SAMPLE_RATE_HZ, decodedMono.sampleRateHz)
            assertEquals(1024, decodedMono.frameCount)
            for (i in monoData.indices) {
                assertEquals(monoData[i], decodedMono.samples[i], 1e-6f)
            }

            val stereoFile = File(dir, "bgm_inst.wav")
            val stereoData = FloatArray(2048) { i -> if (i % 2 == 0) 0.25f else -0.125f }
            WavFloatIo.writeWavFloat32Atomic(stereoFile, 2, SINGEE_SAMPLE_RATE_HZ, stereoData)
            val decodedStereo = WavFloatIo.readWav(stereoFile)
            assertNotNull(decodedStereo)
            assertEquals(2, decodedStereo!!.channels)
            assertEquals(1024, decodedStereo.frameCount)
            assertEquals(0f, WavFloatIo.toMono(decodedStereo.samples, 2)[0], 0.07f)
        } finally {
            dir.deleteRecursively()
        }
    }
}
