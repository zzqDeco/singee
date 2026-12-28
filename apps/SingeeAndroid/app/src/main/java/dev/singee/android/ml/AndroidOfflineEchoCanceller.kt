// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ml

import dev.singee.android.R
import dev.singee.android.audio.DecodedWav
import dev.singee.android.audio.SINGEE_SAMPLE_RATE_HZ
import dev.singee.android.audio.WavFloatIo
import dev.singee.android.i18n.SingeeI18n
import kotlinx.coroutines.ensureActive
import kotlin.coroutines.coroutineContext
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt
import java.io.File

data class AndroidEchoResult(
    val detectedBleed: Boolean,
    val estimatedDelayMs: Double,
    val estimatedDelaySamples: Int,
    val peakZScore: Double,
    val erleDb: Double,
    val outputFile: File?,
)

internal data class EchoSampleResult(
    val detectedBleed: Boolean,
    val estimatedDelayMs: Double,
    val estimatedDelaySamples: Int,
    val peakZScore: Double,
    val erleDb: Double,
    val cleanedSamples: FloatArray?,
)

/**
 * Pure-Kotlin Stage 1 speaker-bleed detector and stereo-reference STFT adaptive echo canceller.
 *
 * Detects acoustic bleed via 16 kHz GCC-PHAT around `hintDelayMs`; when bleed is present,
 * estimates per-bin 2-channel complex Wiener/LS transfer functions `H_L(f), H_R(f)` and
 * subtracts speaker leakage cleanly before optional Stage 2 (`MDX-Net`) and Stage 3 (`DFNet3`).
 */
object AndroidOfflineEchoCanceller {
    private const val SAMPLE_RATE_48K = SINGEE_SAMPLE_RATE_HZ
    private const val DOWNSAMPLE = 3 // 48 kHz -> 16 kHz
    private const val MIN_FRAMES = 2_048
    private const val STFT_N = 2_048
    private const val STFT_HOP = 512
    private const val STFT_BINS = STFT_N / 2 + 1
    private const val MIN_PEAK_Z = 8.0

    suspend fun cancelEcho(
        vocalWav: File,
        bgmWav: File,
        outputMono48kWav: File,
        i18n: SingeeI18n,
        hintDelayMs: Double? = null,
        preserveNaturalResidualForNeuralStage: Boolean = true,
        onProgress: (Float, String) -> Unit = { _, _ -> },
    ): AndroidEchoResult {
        coroutineContext.ensureActive()
        onProgress(0.05f, i18n.str(R.string.ml_aec_detecting))

        var decodedVocal: DecodedWav? = WavFloatIo.readWav(vocalWav)
            ?: throw IllegalStateException(i18n.str(R.string.ml_aec_err_read_vocal))
        val vocalRate = decodedVocal!!.sampleRateHz
        var vocalMono: FloatArray? = WavFloatIo.toMono(decodedVocal.samples, decodedVocal.channels)
        decodedVocal = null
        val vocal = if (vocalRate == SAMPLE_RATE_48K) {
            vocalMono!!
        } else {
            WavFloatIo.resampleInterleaved(vocalMono!!, 1, vocalRate, SAMPLE_RATE_48K)
        }
        vocalMono = null

        var decodedBgm: DecodedWav? = WavFloatIo.readWav(bgmWav)
            ?: throw IllegalStateException(i18n.str(R.string.ml_aec_err_read_bgm))
        val bgmRate = decodedBgm!!.sampleRateHz
        val bgmCh = decodedBgm.channels
        val bgmSrcFrames = decodedBgm.frameCount
        var rawBgmL: FloatArray? = FloatArray(bgmSrcFrames)
        var rawBgmR: FloatArray? = FloatArray(bgmSrcFrames)
        run {
            val bgmSamples = decodedBgm!!.samples
            if (bgmCh == 1) {
                System.arraycopy(bgmSamples, 0, rawBgmL!!, 0, bgmSrcFrames)
                System.arraycopy(bgmSamples, 0, rawBgmR!!, 0, bgmSrcFrames)
            } else if (bgmCh >= 2) {
                for (i in 0 until bgmSrcFrames) {
                    val base = i * bgmCh
                    rawBgmL!![i] = bgmSamples[base]
                    rawBgmR!![i] = bgmSamples[base + 1]
                }
            }
        }
        decodedBgm = null

        val bgmL = if (bgmRate == SAMPLE_RATE_48K) {
            rawBgmL!!
        } else {
            WavFloatIo.resampleInterleaved(rawBgmL!!, 1, bgmRate, SAMPLE_RATE_48K)
        }
        rawBgmL = null
        val bgmR = if (bgmRate == SAMPLE_RATE_48K) {
            rawBgmR!!
        } else {
            WavFloatIo.resampleInterleaved(rawBgmR!!, 1, bgmRate, SAMPLE_RATE_48K)
        }
        rawBgmR = null

        val bgmFrames = min(bgmL.size, bgmR.size)
        if (vocal.size < MIN_FRAMES || bgmFrames < MIN_FRAMES) {
            throw IllegalStateException(i18n.str(R.string.ml_aec_err_too_short))
        }

        val sampleResult = cancelEchoSamples(
            vocal = vocal,
            bgmL = bgmL,
            bgmR = bgmR,
            hintDelayMs = hintDelayMs,
            preserveNaturalResidualForNeuralStage = preserveNaturalResidualForNeuralStage,
            onProgress = { progress ->
                val message = when {
                    progress < 0.5f -> i18n.str(R.string.ml_aec_cancelling)
                    progress < 1f -> i18n.str(R.string.ml_aec_reconstructing)
                    else -> i18n.str(R.string.ml_aec_done)
                }
                onProgress(progress, message)
            },
        )

        if (!sampleResult.detectedBleed || sampleResult.cleanedSamples == null) {
            onProgress(1f, i18n.str(R.string.ml_aec_no_bleed))
            return AndroidEchoResult(
                detectedBleed = false,
                estimatedDelayMs = sampleResult.estimatedDelayMs,
                estimatedDelaySamples = sampleResult.estimatedDelaySamples,
                peakZScore = sampleResult.peakZScore,
                erleDb = 0.0,
                outputFile = null,
            )
        }

        coroutineContext.ensureActive()
        WavFloatIo.writeWavFloat32Atomic(
            targetFile = outputMono48kWav,
            channels = 1,
            sampleRateHz = SAMPLE_RATE_48K,
            interleavedSamples = sampleResult.cleanedSamples,
        )
        onProgress(1f, i18n.str(R.string.ml_aec_done))
        return AndroidEchoResult(
            detectedBleed = true,
            estimatedDelayMs = sampleResult.estimatedDelayMs,
            estimatedDelaySamples = sampleResult.estimatedDelaySamples,
            peakZScore = sampleResult.peakZScore,
            erleDb = sampleResult.erleDb,
            outputFile = outputMono48kWav,
        )
    }

    /**
     * Pure-JVM entry point operating directly on 48 kHz mono vocal and planar stereo BGM buffers,
     * enabling deterministic unit tests without Android `Context` or file I/O dependencies.
     */
    internal suspend fun cancelEchoSamples(
        vocal: FloatArray,
        bgmL: FloatArray,
        bgmR: FloatArray,
        hintDelayMs: Double? = null,
        preserveNaturalResidualForNeuralStage: Boolean = true,
        onProgress: (Float) -> Unit = {},
    ): EchoSampleResult {
        coroutineContext.ensureActive()
        val bgmFrames = min(bgmL.size, bgmR.size)
        require(vocal.size >= MIN_FRAMES && bgmFrames >= MIN_FRAMES) {
            "Audio buffers too short for offline echo cancellation"
        }

        val delay = detectBleedDelay(vocal, bgmL, bgmR, bgmFrames, hintDelayMs)
        if (!delay.detected) {
            return EchoSampleResult(
                detectedBleed = false,
                estimatedDelayMs = delay.lagSamples48 * 1000.0 / SAMPLE_RATE_48K.toDouble(),
                estimatedDelaySamples = delay.lagSamples48,
                peakZScore = delay.peakZScore,
                erleDb = 0.0,
                cleanedSamples = null,
            )
        }

        coroutineContext.ensureActive()
        onProgress(0.25f)
        val lag = delay.lagSamples48
        val cleaned = cancelStereoStftLs(
            vocal = vocal,
            refL = bgmL,
            refR = bgmR,
            refFrames = bgmFrames,
            lagSamples = lag,
            preserveResidual = preserveNaturalResidualForNeuralStage,
            onProgress = onProgress,
        )
        val erleDb = computeErleDb(vocal, cleaned.samples)
        return EchoSampleResult(
            detectedBleed = true,
            estimatedDelayMs = lag * 1000.0 / SAMPLE_RATE_48K.toDouble(),
            estimatedDelaySamples = lag,
            peakZScore = delay.peakZScore,
            erleDb = erleDb,
            cleanedSamples = cleaned.samples,
        )
    }

    private data class DelayEstimate(val detected: Boolean, val lagSamples48: Int, val peakZScore: Double)

    private fun detectBleedDelay(
        vocal: FloatArray,
        bgmL: FloatArray,
        bgmR: FloatArray,
        bgmFrames: Int,
        hintDelayMs: Double?,
    ): DelayEstimate {
        val vLen = vocal.size / DOWNSAMPLE
        val bLen = bgmFrames / DOWNSAMPLE
        val minLen = min(vLen, bLen)
        val winLen = min(minLen, 16_000 * 12) // up to 12 s
        if (winLen < 2_048) {
            return DelayEstimate(false, 0, 0.0)
        }

        var fftLen = 1
        while (fftLen < winLen * 2) fftLen = fftLen shl 1
        fftLen = min(fftLen, 262_144) // cap memory (~2 MB)
        val usedLen = min(winLen, fftLen / 2)

        val v16Re = FloatArray(fftLen)
        val v16Im = FloatArray(fftLen)
        val b16Re = FloatArray(fftLen)
        val b16Im = FloatArray(fftLen)
        for (i in 0 until usedLen) {
            val base = i * DOWNSAMPLE
            v16Re[i] = (vocal[base] + vocal[base + 1] + vocal[base + 2]) / 3f
            val m0 = 0.5f * (bgmL[base] + bgmR[base])
            val m1 = 0.5f * (bgmL[base + 1] + bgmR[base + 1])
            val m2 = 0.5f * (bgmL[base + 2] + bgmR[base + 2])
            b16Re[i] = (m0 + m1 + m2) / 3f
        }

        val fft = ComplexFftPlan(fftLen)
        fft.forward(v16Re, v16Im)
        fft.forward(b16Re, b16Im)
        for (k in 0 until fftLen) {
            val vr = v16Re[k]
            val vi = v16Im[k]
            val br = b16Re[k]
            val bi = b16Im[k]
            // Cross-spectrum V * conj(B)
            val cr = vr * br + vi * bi
            val ci = vi * br - vr * bi
            val mag = hypot(cr, ci) + 1e-6f
            v16Re[k] = cr / mag
            v16Im[k] = ci / mag
        }
        fft.inverse(v16Re, v16Im)

        val centerLag16 = if (hintDelayMs != null && hintDelayMs.isFinite()) {
            (hintDelayMs * 16.0).roundToInt()
        } else {
            0
        }
        val halfSearch = 16_000 / 2 // ±500 ms around hint
        val minLag = (centerLag16 - halfSearch).coerceIn(-usedLen / 2, usedLen / 2)
        val maxLag = (centerLag16 + halfSearch).coerceIn(-usedLen / 2, usedLen / 2)

        var bestVal = -1f
        var bestLag = 0
        var sumAbs = 0.0
        var sumSq = 0.0
        var count = 0
        for (lag in minLag..maxLag) {
            val idx = if (lag >= 0) lag else fftLen + lag
            val valAbs = abs(v16Re[idx])
            sumAbs += valAbs
            sumSq += valAbs.toDouble() * valAbs.toDouble()
            count++
            if (valAbs > bestVal) {
                bestVal = valAbs
                bestLag = lag
            }
        }
        if (count < 16) return DelayEstimate(false, 0, 0.0)
        val mean = sumAbs / count.toDouble()
        val variance = max(1e-12, sumSq / count.toDouble() - mean * mean)
        val zScore = (bestVal.toDouble() - mean) / sqrt(variance)
        return DelayEstimate(
            detected = zScore >= MIN_PEAK_Z,
            lagSamples48 = bestLag * DOWNSAMPLE,
            peakZScore = zScore,
        )
    }

    private data class CancelBuffer(val samples: FloatArray)

    private suspend fun cancelStereoStftLs(
        vocal: FloatArray,
        refL: FloatArray,
        refR: FloatArray,
        refFrames: Int,
        lagSamples: Int,
        preserveResidual: Boolean,
        onProgress: (Float) -> Unit,
    ): CancelBuffer {
        val n = vocal.size
        val numFrames = max(1, (n + STFT_HOP - 1) / STFT_HOP)
        val rfft = RealFftPlan(STFT_N)
        val window = FloatArray(STFT_N) { i ->
            (0.5 * (1.0 - cos(2.0 * PI * i.toDouble() / STFT_N.toDouble()))).toFloat()
        }
        val frame = FloatArray(STFT_N)

        val yRe = FloatArray(STFT_BINS)
        val yIm = FloatArray(STFT_BINS)
        val lRe = FloatArray(STFT_BINS)
        val lIm = FloatArray(STFT_BINS)
        val rRe = FloatArray(STFT_BINS)
        val rIm = FloatArray(STFT_BINS)

        // Accumulate 2x2 Hermitian normal equations: Rxx * h = rxy per bin
        val rLL = DoubleArray(STFT_BINS)
        val rRR = DoubleArray(STFT_BINS)
        val rLRRe = DoubleArray(STFT_BINS)
        val rLRIm = DoubleArray(STFT_BINS)
        val pYLRe = DoubleArray(STFT_BINS)
        val pYLIm = DoubleArray(STFT_BINS)
        val pYRRe = DoubleArray(STFT_BINS)
        val pYRIm = DoubleArray(STFT_BINS)

        // Pass 1: estimate global stereo acoustic transfer function H_L(f), H_R(f)
        for (t in 0 until numFrames) {
            if (t % 128 == 0) coroutineContext.ensureActive()
            val start = t * STFT_HOP - STFT_N / 2
            fillWindowed(vocal, start, window, frame)
            rfft.forward(frame, yRe, yIm)
            fillWindowedShifted(refL, refFrames, start, lagSamples, n, window, frame)
            rfft.forward(frame, lRe, lIm)
            fillWindowedShifted(refR, refFrames, start, lagSamples, n, window, frame)
            rfft.forward(frame, rRe, rIm)

            for (k in 0 until STFT_BINS) {
                val lr = lRe[k].toDouble()
                val li = lIm[k].toDouble()
                val rr = rRe[k].toDouble()
                val ri = rIm[k].toDouble()
                val yr = yRe[k].toDouble()
                val yi = yIm[k].toDouble()

                rLL[k] += lr * lr + li * li
                rRR[k] += rr * rr + ri * ri
                rLRRe[k] += lr * rr + li * ri
                rLRIm[k] += lr * ri - li * rr
                pYLRe[k] += lr * yr + li * yi
                pYLIm[k] += lr * yi - li * yr
                pYRRe[k] += rr * yr + ri * yi
                pYRIm[k] += rr * yi - ri * yr
            }
        }

        val hLRe = FloatArray(STFT_BINS)
        val hLIm = FloatArray(STFT_BINS)
        val hRRe = FloatArray(STFT_BINS)
        val hRIm = FloatArray(STFT_BINS)
        for (k in 0 until STFT_BINS) {
            val reg = 1e-4 * max(rLL[k] + rRR[k], 1.0)
            val a = rLL[k] + reg
            val d = rRR[k] + reg
            val br = rLRRe[k]
            val bi = rLRIm[k]
            val det = a * d - (br * br + bi * bi)
            if (det > 1e-12) {
                val invDet = 1.0 / det
                val p1r = pYLRe[k]
                val p1i = pYLIm[k]
                val p2r = pYRRe[k]
                val p2i = pYRIm[k]
                hLRe[k] = ((d * p1r - (br * p2r - bi * p2i)) * invDet).toFloat()
                hLIm[k] = ((d * p1i - (br * p2i + bi * p2r)) * invDet).toFloat()
                hRRe[k] = ((a * p2r - (br * p1r + bi * p1i)) * invDet).toFloat()
                hRIm[k] = ((a * p2i - (br * p1i - bi * p1r)) * invDet).toFloat()
            }
        }

        // Pass 2: subtract H_L * L + H_R * R and overlap-add back to time domain
        onProgress(0.65f)
        val out = FloatArray(n)
        val winSum = FloatArray(n)
        val eRe = FloatArray(STFT_BINS)
        val eIm = FloatArray(STFT_BINS)

        for (t in 0 until numFrames) {
            if (t % 128 == 0) coroutineContext.ensureActive()
            val start = t * STFT_HOP - STFT_N / 2
            fillWindowed(vocal, start, window, frame)
            rfft.forward(frame, yRe, yIm)
            fillWindowedShifted(refL, refFrames, start, lagSamples, n, window, frame)
            rfft.forward(frame, lRe, lIm)
            fillWindowedShifted(refR, refFrames, start, lagSamples, n, window, frame)
            rfft.forward(frame, rRe, rIm)

            for (k in 0 until STFT_BINS) {
                val estRe = hLRe[k] * lRe[k] - hLIm[k] * lIm[k] + hRRe[k] * rRe[k] - hRIm[k] * rIm[k]
                val estIm = hLRe[k] * lIm[k] + hLIm[k] * lRe[k] + hRRe[k] * rIm[k] + hRIm[k] * rRe[k]
                var dr = yRe[k] - estRe
                var di = yIm[k] - estIm
                if (!preserveResidual) {
                    val yPow = yRe[k] * yRe[k] + yIm[k] * yIm[k] + 1e-12f
                    val ePow = estRe * estRe + estIm * estIm
                    val g = ((yPow - 0.85f * ePow) / yPow).coerceIn(0.08f, 1f)
                    dr *= g
                    di *= g
                }
                eRe[k] = dr
                eIm[k] = di
            }
            rfft.inverse(eRe, eIm, frame, unnormalized = false)
            for (i in 0 until STFT_N) {
                val idx = start + i
                if (idx in 0 until n) {
                    val w = window[i]
                    out[idx] += frame[i] * w
                    winSum[idx] += w * w
                }
            }
        }
        for (i in 0 until n) {
            if (winSum[i] > 1e-6f) out[i] /= winSum[i]
        }
        return CancelBuffer(out)
    }

    private fun fillWindowed(src: FloatArray, start: Int, win: FloatArray, dst: FloatArray) {
        val len = src.size
        for (i in 0 until STFT_N) {
            val idx = start + i
            dst[i] = if (idx in 0 until len) src[idx] * win[i] else 0f
        }
    }

    private fun fillWindowedShifted(
        src: FloatArray,
        srcLen: Int,
        start: Int,
        lagSamples: Int,
        timelineLen: Int,
        win: FloatArray,
        dst: FloatArray,
    ) {
        for (i in 0 until STFT_N) {
            val tIdx = start + i
            val srcIdx = tIdx - lagSamples
            dst[i] = if (tIdx in 0 until timelineLen && srcIdx in 0 until srcLen) {
                src[srcIdx] * win[i]
            } else {
                0f
            }
        }
    }

    private fun computeErleDb(before: FloatArray, after: FloatArray): Double {
        var eBefore = 0.0
        var eAfter = 0.0
        val n = min(before.size, after.size)
        for (i in 0 until n) {
            val b = before[i].toDouble()
            val a = after[i].toDouble()
            eBefore += b * b
            eAfter += a * a
        }
        if (eBefore <= 1e-12 || eAfter <= 1e-12) return 0.0
        return (10.0 * log10(eBefore / eAfter)).coerceIn(0.0, 40.0)
    }
}
