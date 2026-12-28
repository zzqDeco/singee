// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ml

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import dev.singee.android.R
import dev.singee.android.audio.DecodedWav
import dev.singee.android.audio.SINGEE_SAMPLE_RATE_HZ
import dev.singee.android.audio.WavFloatIo
import dev.singee.android.i18n.SingeeI18n
import kotlinx.coroutines.ensureActive
import org.json.JSONObject
import java.io.File
import java.nio.FloatBuffer
import kotlin.coroutines.coroutineContext
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

data class StemModelConfig(
    val nFft: Int,
    val hopLength: Int,
    val dimF: Int,
    val dimT: Int,
    val sampleRateHz: Int,
    val compensate: Float,
    val primaryStem: String,
    val inputName: String,
    val outputName: String,
) {
    companion object {
        val uvrMdxNetInstHQ3 = StemModelConfig(
            nFft = 6144,
            hopLength = 1024,
            dimF = 3072,
            dimT = 256,
            sampleRateHz = 44_100,
            compensate = 1.022f,
            primaryStem = "Instrumental",
            inputName = "input",
            outputName = "output",
        )

        fun loadOrDefault(file: File?): StemModelConfig {
            if (file == null || !file.isFile) return uvrMdxNetInstHQ3
            return runCatching {
                val j = JSONObject(file.readText(Charsets.UTF_8))
                StemModelConfig(
                    nFft = j.optInt("nFft", 6144),
                    hopLength = j.optInt("hopLength", 1024),
                    dimF = j.optInt("dimF", 3072),
                    dimT = j.optInt("dimT", 256),
                    sampleRateHz = j.optInt("sampleRateHz", 44_100),
                    compensate = j.optDouble("compensate", 1.022).toFloat(),
                    primaryStem = j.optString("primaryStem", "Instrumental"),
                    inputName = j.optString("inputName", "input"),
                    outputName = j.optString("outputName", "output"),
                )
            }.getOrDefault(uvrMdxNetInstHQ3)
        }
    }
}

data class AndroidStemResult(
    val outputFile: File,
    val sampleRateHz: Int,
    val frameCount: Int,
    val chunkCount: Int,
    val elapsedMs: Long,
)

/**
 * Offline UVR MDX-Net stem separator powered by ONNX Runtime Android (CPU + XNNPACK when
 * available). Mirrors `CoreAIStemSeparator` STFT, spectral ceiling clamp, and overlap-add.
 */
object OnnxStemSeparator {
    suspend fun separateInstrumental(
        inputWav: File,
        outputStereo48kWav: File,
        modelFile: File,
        configFile: File?,
        i18n: SingeeI18n,
        onProgress: (Float, String) -> Unit = { _, _ -> },
    ): AndroidStemResult {
        val started = System.nanoTime()
        val config = StemModelConfig.loadOrDefault(configFile)
        val (instL, instR, targetFrames, chunkCount) = runSeparation(
            inputWav = inputWav,
            modelFile = modelFile,
            config = config,
            i18n = i18n,
            onProgress = onProgress,
        )
        coroutineContext.ensureActive()
        onProgress(0.95f, i18n.str(R.string.ml_stem_saving_inst))
        WavFloatIo.writeStereoPlanarFloat32Atomic(
            targetFile = outputStereo48kWav,
            left = instL,
            right = instR,
            sampleRateHz = SINGEE_SAMPLE_RATE_HZ,
        )
        val elapsedMs = (System.nanoTime() - started) / 1_000_000L
        onProgress(1f, i18n.str(R.string.ml_stem_done))
        return AndroidStemResult(outputStereo48kWav, SINGEE_SAMPLE_RATE_HZ, targetFrames, chunkCount, elapsedMs)
    }

    suspend fun extractVocalRemovingInstrumental(
        inputWav: File,
        outputMono48kWav: File,
        modelFile: File,
        configFile: File?,
        i18n: SingeeI18n,
        onProgress: (Float, String) -> Unit = { _, _ -> },
    ): AndroidStemResult {
        val started = System.nanoTime()
        val config = StemModelConfig.loadOrDefault(configFile)
        val (instL, instR, targetFrames, chunkCount) = runSeparation(
            inputWav = inputWav,
            modelFile = modelFile,
            config = config,
            i18n = i18n,
            onProgress = onProgress,
        )
        coroutineContext.ensureActive()
        var decoded: DecodedWav? = WavFloatIo.readWav(inputWav)
            ?: throw IllegalStateException(i18n.str(R.string.ml_stem_err_read_input))
        val srcRate = decoded!!.sampleRateHz
        var monoNative: FloatArray? = WavFloatIo.toMono(decoded.samples, decoded.channels)
        decoded = null
        val mono48k = if (srcRate == SINGEE_SAMPLE_RATE_HZ) {
            monoNative!!
        } else {
            WavFloatIo.resampleInterleaved(monoNative!!, 1, srcRate, SINGEE_SAMPLE_RATE_HZ)
        }
        monoNative = null
        val vocal = if (mono48k.size == targetFrames) mono48k else mono48k.copyOf(targetFrames)
        val n = min(targetFrames, mono48k.size)
        for (i in 0 until n) {
            val m = vocal[i]
            vocal[i] = 0.5f * ((m - instL[i]) + (m - instR[i]))
        }
        WavFloatIo.writeWavFloat32Atomic(
            targetFile = outputMono48kWav,
            channels = 1,
            sampleRateHz = SINGEE_SAMPLE_RATE_HZ,
            interleavedSamples = vocal,
        )
        val elapsedMs = (System.nanoTime() - started) / 1_000_000L
        onProgress(1f, i18n.str(R.string.ml_stem_residual_done))
        return AndroidStemResult(outputMono48kWav, SINGEE_SAMPLE_RATE_HZ, targetFrames, chunkCount, elapsedMs)
    }

    private data class SeparationOutput(
        val instL: FloatArray,
        val instR: FloatArray,
        val targetFrames: Int,
        val chunkCount: Int,
    )

    private suspend fun runSeparation(
        inputWav: File,
        modelFile: File,
        config: StemModelConfig,
        i18n: SingeeI18n,
        onProgress: (Float, String) -> Unit,
    ): SeparationOutput {
        onProgress(0.02f, i18n.str(R.string.ml_stem_reading))
        var decoded: DecodedWav? = WavFloatIo.readWav(inputWav)
            ?: throw IllegalStateException(i18n.str(R.string.ml_stem_err_read_file))
        val srcFrames = decoded!!.frameCount
        val srcRate = decoded.sampleRateHz
        val srcChannels = decoded.channels
        if (srcFrames <= 0) {
            throw IllegalStateException(i18n.str(R.string.ml_stem_err_empty))
        }

        val targetFrames = max(
            1,
            (srcFrames.toDouble() * SINGEE_SAMPLE_RATE_HZ.toDouble() / srcRate.toDouble()).roundToInt(),
        )
        val modelFrames = max(
            1,
            (srcFrames.toDouble() * config.sampleRateHz.toDouble() / srcRate.toDouble()).roundToInt(),
        )

        var rawL: FloatArray? = FloatArray(srcFrames)
        var rawR: FloatArray? = FloatArray(srcFrames)
        run {
            val srcSamples = decoded!!.samples
            if (srcChannels == 1) {
                System.arraycopy(srcSamples, 0, rawL!!, 0, srcFrames)
                System.arraycopy(srcSamples, 0, rawR!!, 0, srcFrames)
            } else {
                for (i in 0 until srcFrames) {
                    val base = i * srcChannels
                    rawL!![i] = srcSamples[base]
                    rawR!![i] = srcSamples[base + 1]
                }
            }
        }
        decoded = null

        var inL: FloatArray? = if (srcRate == config.sampleRateHz) {
            rawL!!
        } else {
            WavFloatIo.resampleInterleaved(rawL!!, 1, srcRate, config.sampleRateHz)
        }
        rawL = null
        if (inL!!.size != modelFrames) inL = inL.copyOf(modelFrames)

        var inR: FloatArray? = if (srcRate == config.sampleRateHz) {
            rawR!!
        } else {
            WavFloatIo.resampleInterleaved(rawR!!, 1, srcRate, config.sampleRateHz)
        }
        rawR = null
        if (inR!!.size != modelFrames) inR = inR.copyOf(modelFrames)

        val trim = config.nFft / 2
        val chunkSize = config.hopLength * (config.dimT - 1)
        val genSize = chunkSize - 2 * trim
        val overlapFrames = max(0, min(genSize / 4, genSize - 1))
        val step = genSize - overlapFrames

        val starts = ArrayList<Int>()
        starts.add(0)
        if (modelFrames > genSize) {
            var s = step
            while (s < modelFrames) {
                starts.add(s)
                if (s + genSize >= modelFrames) break
                s += step
            }
        }
        val chunkCount = starts.size
        val lastStart = starts[chunkCount - 1]
        val neededUnpadded = max(modelFrames, lastStart + genSize)
        val paddedLen = trim + neededUnpadded + trim

        var peak = 0f
        for (i in 0 until modelFrames) {
            val a = max(abs(inL[i]), abs(inR[i]))
            if (a > peak) peak = a
        }
        val preGain = if (peak.isFinite() && peak >= 1e-4f && peak < 0.707f) {
            min(32f, 0.707f / peak)
        } else {
            1f
        }
        val invPreGain = 1f / preGain

        var paddedL: FloatArray? = FloatArray(paddedLen)
        var paddedR: FloatArray? = FloatArray(paddedLen)
        for (i in 0 until modelFrames) {
            paddedL!![trim + i] = inL[i] * preGain
            paddedR!![trim + i] = inR[i] * preGain
        }
        val isInstrumentalPrimary = !config.primaryStem.equals("Vocals", ignoreCase = true)
        if (isInstrumentalPrimary) {
            inL = null
            inR = null
        }

        var accumL: FloatArray? = FloatArray(modelFrames)
        var accumR: FloatArray? = FloatArray(modelFrames)
        var weightSum: FloatArray? = FloatArray(modelFrames)
        val fadeInRamp = FloatArray(overlapFrames) { 1f }
        val fadeOutRamp = FloatArray(overlapFrames) { 1f }
        if (overlapFrames > 0) {
            val denom = (overlapFrames + 1).toDouble()
            for (i in 0 until overlapFrames) {
                val w = (0.5 * (1.0 - cos(PI * (i + 1).toDouble() / denom))).toFloat()
                fadeInRamp[i] = w
                fadeOutRamp[overlapFrames - 1 - i] = w
            }
        }

        val stft = MdxStftProcessor(config.nFft, config.hopLength, config.dimF)
        val specCount = 4 * config.dimF * config.dimT
        val inputSpec = FloatArray(specCount)
        val outputSpec = FloatArray(specCount)
        val predL = FloatArray(chunkSize)
        val predR = FloatArray(chunkSize)
        val inputShape = longArrayOf(1L, 4L, config.dimF.toLong(), config.dimT.toLong())

        onProgress(0.06f, i18n.str(R.string.ml_stem_loading))
        val env = OrtEnvironment.getEnvironment()
        OrtSession.SessionOptions().use { opts ->
            opts.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            val threads = Runtime.getRuntime().availableProcessors().coerceIn(2, 4)
            opts.setIntraOpNumThreads(threads)
            runCatching { opts.addXnnpack(emptyMap()) }

            env.createSession(modelFile.absolutePath, opts).use { session ->
                val inName = if (config.inputName in session.inputNames) {
                    config.inputName
                } else {
                    session.inputNames.first()
                }
                val outName = if (config.outputName in session.outputNames) {
                    config.outputName
                } else {
                    session.outputNames.first()
                }

                val comp = config.compensate
                val padLRef = paddedL!!
                val padRRef = paddedR!!
                val accLRef = accumL!!
                val accRRef = accumR!!
                val wSumRef = weightSum!!

                for ((idx, start) in starts.withIndex()) {
                    coroutineContext.ensureActive()
                    onProgress(
                        0.12f + 0.78f * (idx.toFloat() / chunkCount.toFloat()),
                        i18n.str(R.string.ml_stem_processing_fmt, idx + 1, chunkCount),
                    )

                    stft.forward(padLRef, padRRef, start, chunkSize, config.dimT, inputSpec)
                    OnnxTensor.createTensor(env, FloatBuffer.wrap(inputSpec), inputShape).use { tensor ->
                        session.run(mapOf(inName to tensor), setOf(outName)).use { results ->
                            val outTensor = results.get(outName).get() as OnnxTensor
                            val outBuf = outTensor.floatBuffer
                            outBuf.rewind()
                            outBuf.get(outputSpec, 0, specCount)
                        }
                    }

                    clampPredictedInstrumentalSpectrum(inputSpec, outputSpec, config.dimF, config.dimT, comp)
                    stft.inverseInto(outputSpec, config.dimT, chunkSize, predL, predR)

                    val hasFadeIn = idx > 0 && overlapFrames > 0
                    val hasFadeOut = idx + 1 < chunkCount && overlapFrames > 0
                    val validCount = min(genSize, modelFrames - start)
                    for (i in 0 until validCount) {
                        var w = 1f
                        if (hasFadeIn && i < overlapFrames) w *= fadeInRamp[i]
                        if (hasFadeOut && i >= genSize - overlapFrames) {
                            w *= fadeOutRamp[i - (genSize - overlapFrames)]
                        }
                        val pL = predL[trim + i] * comp * invPreGain
                        val pR = predR[trim + i] * comp * invPreGain
                        val dst = start + i
                        val sL = if (isInstrumentalPrimary) pL else inL!![dst] - pL
                        val sR = if (isInstrumentalPrimary) pR else inR!![dst] - pR
                        accLRef[dst] += sL * w
                        accRRef[dst] += sR * w
                        wSumRef[dst] += w
                    }
                }
            }
        }
        paddedL = null
        paddedR = null
        inL = null
        inR = null

        run {
            val accLNorm = accumL!!
            val accRNorm = accumR!!
            val wNorm = weightSum!!
            for (i in 0 until modelFrames) {
                val w = wNorm[i]
                if (w > 1e-8f) {
                    val inv = 1f / w
                    accLNorm[i] *= inv
                    accRNorm[i] *= inv
                }
            }
        }
        weightSum = null

        onProgress(0.92f, i18n.str(R.string.ml_stem_resampling))
        var outL = if (config.sampleRateHz == SINGEE_SAMPLE_RATE_HZ) {
            accumL!!
        } else {
            WavFloatIo.resampleInterleaved(accumL!!, 1, config.sampleRateHz, SINGEE_SAMPLE_RATE_HZ)
        }
        accumL = null
        if (outL.size != targetFrames) outL = outL.copyOf(targetFrames)

        var outR = if (config.sampleRateHz == SINGEE_SAMPLE_RATE_HZ) {
            accumR!!
        } else {
            WavFloatIo.resampleInterleaved(accumR!!, 1, config.sampleRateHz, SINGEE_SAMPLE_RATE_HZ)
        }
        accumR = null
        if (outR.size != targetFrames) outR = outR.copyOf(targetFrames)

        return SeparationOutput(outL, outR, targetFrames, chunkCount)
    }

    private fun clampPredictedInstrumentalSpectrum(
        inputSpec: FloatArray,
        outputSpec: FloatArray,
        dimF: Int,
        dimT: Int,
        compensate: Float,
    ) {
        val strideC = dimF * dimT
        val ceilingScale = 1.03f / max(if (compensate.isFinite()) compensate else 1f, 1f)
        val silenceFloor = 1e-5f
        for (ch in 0..1) {
            val reBase = (ch * 2) * strideC
            val imBase = reBase + strideC
            for (f in 0 until dimF) {
                val rowOff = f * dimT
                val reRow = reBase + rowOff
                val imRow = imBase + rowOff
                var mPrev = hypot(inputSpec[reRow], inputSpec[imRow])
                var mMid = mPrev
                for (t in 0 until dimT) {
                    val mNext = if (t + 1 < dimT) {
                        hypot(inputSpec[reRow + t + 1], inputSpec[imRow + t + 1])
                    } else {
                        mMid
                    }
                    val inMagEnv = max(mMid, 0.5f * max(mPrev, mNext))
                    val outRe = outputSpec[reRow + t]
                    val outIm = outputSpec[imRow + t]
                    if (!inMagEnv.isFinite() || inMagEnv < silenceFloor || !outRe.isFinite() || !outIm.isFinite()) {
                        outputSpec[reRow + t] = 0f
                        outputSpec[imRow + t] = 0f
                    } else {
                        val outMagSq = outRe * outRe + outIm * outIm
                        val maxMag = ceilingScale * inMagEnv
                        if (outMagSq > maxMag * maxMag) {
                            val scale = maxMag / sqrt(outMagSq)
                            outputSpec[reRow + t] = outRe * scale
                            outputSpec[imRow + t] = outIm * scale
                        }
                    }
                    mPrev = mMid
                    mMid = mNext
                }
            }
        }
    }
}
