// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ml

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import dev.singee.android.R
import dev.singee.android.audio.SINGEE_SAMPLE_RATE_HZ
import dev.singee.android.audio.WavFloatIo
import dev.singee.android.i18n.SingeeI18n
import kotlinx.coroutines.ensureActive
import org.json.JSONObject
import java.io.File
import java.nio.FloatBuffer
import kotlin.coroutines.coroutineContext
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

data class DfNet3ModelConfig(
    val sampleRateHz: Int,
    val fftSize: Int,
    val hopSize: Int,
    val nbErb: Int,
    val nbDf: Int,
    val dfOrder: Int,
    val dfLookahead: Int,
    val convLookahead: Int,
    val chunkFrames: Int,
    val normTau: Float,
    val normAlpha: Float,
    val erbWidths: IntArray,
    val featErbInputName: String,
    val featSpecInputName: String,
    val hiddenInputName: String,
    val erbMaskOutputName: String,
    val dfCoefsOutputName: String,
    val hiddenOutputName: String,
) {
    companion object {
        val default48k = DfNet3ModelConfig(
            sampleRateHz = 48_000,
            fftSize = 960,
            hopSize = 480,
            nbErb = 32,
            nbDf = 96,
            dfOrder = 5,
            dfLookahead = 2,
            convLookahead = 2,
            chunkFrames = 50,
            normTau = 1.0f,
            normAlpha = 0.99f,
            erbWidths = intArrayOf(
                2, 2, 2, 2, 2, 2, 2, 2,
                2, 2, 2, 2, 2, 5, 5, 7,
                7, 8, 10, 12, 13, 15, 18, 20,
                24, 28, 31, 37, 42, 50, 56, 67,
            ),
            featErbInputName = "feat_erb_pad",
            featSpecInputName = "feat_spec_pad",
            hiddenInputName = "h_in",
            erbMaskOutputName = "erb_mask",
            dfCoefsOutputName = "df_coefs",
            hiddenOutputName = "h_out",
        )

        fun loadOrDefault(file: File?): DfNet3ModelConfig {
            if (file == null || !file.isFile) return default48k
            return runCatching {
                val j = JSONObject(file.readText(Charsets.UTF_8))
                val arr = j.getJSONArray("erbWidths")
                val widths = IntArray(arr.length()) { arr.getInt(it) }
                DfNet3ModelConfig(
                    sampleRateHz = j.optInt("sampleRateHz", 48_000),
                    fftSize = j.optInt("fftSize", 960),
                    hopSize = j.optInt("hopSize", 480),
                    nbErb = j.optInt("nbErb", 32),
                    nbDf = j.optInt("nbDf", 96),
                    dfOrder = j.optInt("dfOrder", 5),
                    dfLookahead = j.optInt("dfLookahead", 2),
                    convLookahead = j.optInt("convLookahead", 2),
                    chunkFrames = j.optInt("chunkFrames", 50),
                    normTau = j.optDouble("normTau", 1.0).toFloat(),
                    normAlpha = j.optDouble("normAlpha", 0.99).toFloat(),
                    erbWidths = widths,
                    featErbInputName = j.optString("featErbInputName", "feat_erb_pad"),
                    featSpecInputName = j.optString("featSpecInputName", "feat_spec_pad"),
                    hiddenInputName = j.optString("hiddenInputName", "h_in"),
                    erbMaskOutputName = j.optString("erbMaskOutputName", "erb_mask"),
                    dfCoefsOutputName = j.optString("dfCoefsOutputName", "df_coefs"),
                    hiddenOutputName = j.optString("hiddenOutputName", "h_out"),
                )
            }.getOrDefault(default48k)
        }
    }
}

data class AndroidDenoiseResult(
    val outputFile: File,
    val sampleRateHz: Int,
    val frameCount: Int,
    val chunkCount: Int,
    val elapsedMs: Long,
)

/**
 * Offline 48 kHz DeepFilterNet3 stateful vocal denoiser powered by ONNX Runtime Android.
 * Carries all 5 GRU hidden states across `chunkFrames` boundaries for zero-reset recurrence.
 */
object OnnxDeepFilterNet3Enhancer {
    suspend fun enhanceVocal(
        inputMonoWav: File,
        outputMono48kWav: File,
        modelFile: File,
        configFile: File?,
        i18n: SingeeI18n,
        attenuationLimitDb: Float? = null,
        onProgress: (Float, String) -> Unit = { _, _ -> },
    ): AndroidDenoiseResult {
        val started = System.nanoTime()
        val config = DfNet3ModelConfig.loadOrDefault(configFile)
        DfNet3DspProcessor.validate(config)

        onProgress(0.02f, i18n.str(R.string.ml_dfnet_reading))
        val decoded = WavFloatIo.readWav(inputMonoWav)
            ?: throw IllegalStateException(i18n.str(R.string.ml_dfnet_err_read))
        if (decoded.frameCount <= 0) {
            throw IllegalStateException(i18n.str(R.string.ml_dfnet_err_empty))
        }

        val targetFrames = max(
            1,
            (decoded.frameCount.toDouble() * SINGEE_SAMPLE_RATE_HZ.toDouble() / decoded.sampleRateHz.toDouble()).roundToInt(),
        )
        val monoNative = WavFloatIo.toMono(decoded.samples, decoded.channels)
        val inputAtModelRate = WavFloatIo.resampleInterleaved(
            monoNative,
            1,
            decoded.sampleRateHz,
            config.sampleRateHz,
        )
        val modelFrames = inputAtModelRate.size

        var peak = 0f
        for (s in inputAtModelRate) {
            val a = abs(s)
            if (a > peak) peak = a
        }
        val preGain = if (peak.isFinite() && peak >= 1e-4f && peak < 0.5f) {
            min(16f, 0.5f / peak)
        } else {
            1f
        }
        val analysisInput = if (preGain > 1f) {
            FloatArray(modelFrames) { inputAtModelRate[it] * preGain }
        } else {
            inputAtModelRate
        }

        onProgress(0.08f, i18n.str(R.string.ml_dfnet_analyzing))
        val dsp = DfNet3DspProcessor(config)
        val spectrum = dsp.analyzeWithLatencyPad(analysisInput)
        val features = dsp.extractShiftedFeatures(spectrum.specRe, spectrum.specIm, spectrum.numFrames)

        val numFrames = spectrum.numFrames
        val chunkFrames = config.chunkFrames
        val chunkCount = max(1, (numFrames + chunkFrames - 1) / chunkFrames)
        val nbErb = config.nbErb
        val nbDf = config.nbDf
        val coefPerFrame = nbDf * config.dfOrder * 2
        val hiddenCount = 5 * 256

        val allMasks = FloatArray(numFrames * nbErb)
        val allCoefs = FloatArray(numFrames * coefPerFrame)

        val erbChunkFrames = chunkFrames + 2
        val specChunkFrames = chunkFrames + 6
        val erbChunkBuf = FloatArray(erbChunkFrames * nbErb)
        val specChunkBuf = FloatArray(2 * specChunkFrames * nbDf)
        val hiddenState = FloatArray(hiddenCount)
        val maskChunkOut = FloatArray(chunkFrames * nbErb)
        val coefChunkOut = FloatArray(chunkFrames * coefPerFrame)

        val erbShape = longArrayOf(1L, 1L, erbChunkFrames.toLong(), nbErb.toLong())
        val specShape = longArrayOf(1L, 2L, specChunkFrames.toLong(), nbDf.toLong())
        val hShape = longArrayOf(5L, 1L, 256L)

        onProgress(0.12f, i18n.str(R.string.ml_dfnet_loading))
        val env = OrtEnvironment.getEnvironment()
        OrtSession.SessionOptions().use { opts ->
            opts.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            val threads = Runtime.getRuntime().availableProcessors().coerceIn(2, 4)
            opts.setIntraOpNumThreads(threads)
            runCatching { opts.addXnnpack(emptyMap()) }

            env.createSession(modelFile.absolutePath, opts).use { session ->
                for (chunkIdx in 0 until chunkCount) {
                    coroutineContext.ensureActive()
                    onProgress(
                        0.15f + 0.75f * (chunkIdx.toFloat() / chunkCount.toFloat()),
                        i18n.str(R.string.ml_dfnet_processing_fmt, chunkIdx + 1, chunkCount),
                    )
                    val t0 = chunkIdx * chunkFrames

                    for (dt in 0 until erbChunkFrames) {
                        val srcT = t0 - 2 + dt
                        val dstBase = dt * nbErb
                        if (srcT in 0 until numFrames) {
                            System.arraycopy(features.featErb, srcT * nbErb, erbChunkBuf, dstBase, nbErb)
                        } else {
                            erbChunkBuf.fill(0f, dstBase, dstBase + nbErb)
                        }
                    }

                    val chStride = specChunkFrames * nbDf
                    for (dt in 0 until specChunkFrames) {
                        val srcT = t0 - 6 + dt
                        val dstBase = dt * nbDf
                        if (srcT in 0 until numFrames) {
                            System.arraycopy(features.featSpecRe, srcT * nbDf, specChunkBuf, dstBase, nbDf)
                            System.arraycopy(features.featSpecIm, srcT * nbDf, specChunkBuf, chStride + dstBase, nbDf)
                        } else {
                            specChunkBuf.fill(0f, dstBase, dstBase + nbDf)
                            specChunkBuf.fill(0f, chStride + dstBase, chStride + dstBase + nbDf)
                        }
                    }

                    val erbTensor = OnnxTensor.createTensor(env, FloatBuffer.wrap(erbChunkBuf), erbShape)
                    val specTensor = OnnxTensor.createTensor(env, FloatBuffer.wrap(specChunkBuf), specShape)
                    val hTensor = OnnxTensor.createTensor(env, FloatBuffer.wrap(hiddenState), hShape)
                    try {
                        session.run(
                            mapOf(
                                config.featErbInputName to erbTensor,
                                config.featSpecInputName to specTensor,
                                config.hiddenInputName to hTensor,
                            ),
                            setOf(
                                config.erbMaskOutputName,
                                config.dfCoefsOutputName,
                                config.hiddenOutputName,
                            ),
                        ).use { results ->
                            val maskBuf = (results.get(config.erbMaskOutputName).get() as OnnxTensor).floatBuffer
                            maskBuf.rewind()
                            maskBuf.get(maskChunkOut, 0, maskChunkOut.size)

                            val coefBuf = (results.get(config.dfCoefsOutputName).get() as OnnxTensor).floatBuffer
                            coefBuf.rewind()
                            coefBuf.get(coefChunkOut, 0, coefChunkOut.size)

                            val hBuf = (results.get(config.hiddenOutputName).get() as OnnxTensor).floatBuffer
                            hBuf.rewind()
                            hBuf.get(hiddenState, 0, hiddenCount)
                        }
                    } finally {
                        erbTensor.close()
                        specTensor.close()
                        hTensor.close()
                    }

                    val validFrames = min(chunkFrames, numFrames - t0)
                    if (validFrames > 0) {
                        System.arraycopy(maskChunkOut, 0, allMasks, t0 * nbErb, validFrames * nbErb)
                        System.arraycopy(coefChunkOut, 0, allCoefs, t0 * coefPerFrame, validFrames * coefPerFrame)
                    }
                }
            }
        }

        coroutineContext.ensureActive()
        onProgress(0.92f, i18n.str(R.string.ml_dfnet_synthesizing))
        val enhanced = dsp.applyEnhancement(
            specRe = spectrum.specRe,
            specIm = spectrum.specIm,
            erbMasks = allMasks,
            dfCoefs = allCoefs,
            numFrames = numFrames,
            attenuationLimitDb = attenuationLimitDb,
        )
        val restored = dsp.synthesizeAndTrim(enhanced.outRe, enhanced.outIm, numFrames, modelFrames)
        if (preGain > 1f) {
            val invGain = 1f / preGain
            for (i in restored.indices) restored[i] *= invGain
        }

        val outMono = WavFloatIo.resampleInterleaved(
            restored,
            1,
            config.sampleRateHz,
            SINGEE_SAMPLE_RATE_HZ,
        )
        val finalMono = if (outMono.size == targetFrames) outMono else outMono.copyOf(targetFrames)

        onProgress(0.97f, i18n.str(R.string.ml_dfnet_saving))
        WavFloatIo.writeWavFloat32Atomic(
            targetFile = outputMono48kWav,
            channels = 1,
            sampleRateHz = SINGEE_SAMPLE_RATE_HZ,
            interleavedSamples = finalMono,
        )
        val elapsedMs = (System.nanoTime() - started) / 1_000_000L
        onProgress(1f, i18n.str(R.string.ml_dfnet_done))
        return AndroidDenoiseResult(outputMono48kWav, SINGEE_SAMPLE_RATE_HZ, targetFrames, chunkCount, elapsedMs)
    }
}
