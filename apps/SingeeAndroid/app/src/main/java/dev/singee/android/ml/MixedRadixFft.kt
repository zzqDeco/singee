// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ml

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Self-contained Stockham auto-sort mixed-radix complex FFT supporting arbitrary lengths
 * via radix-2/3/5 factorization (e.g. `480`, `960`, `1024`, `3072`, `6144`) with Bluestein
 * Chirp-Z fallback for prime factors > 5.
 *
 * Each instance holds reusable scratch arrays and is intended for single-thread use.
 */
internal class ComplexFftPlan(val n: Int) {
    private val factors: IntArray
    private val useBluestein: Boolean
    private val scratchRe: FloatArray
    private val scratchIm: FloatArray

    // Per-stage precomputed twiddles for Stockham iterations
    private val stageTwRe: Array<FloatArray>
    private val stageTwIm: Array<FloatArray>

    // Bluestein fallback fields (only allocated when a prime factor > 5 exists)
    private val chirpRe: FloatArray
    private val chirpIm: FloatArray
    private val chirpFftRe: FloatArray
    private val chirpFftIm: FloatArray
    private val bluWorkRe: FloatArray
    private val bluWorkIm: FloatArray
    private val bluPlan: ComplexFftPlan?

    init {
        require(n >= 1) { "FFT length must be >= 1, got $n" }
        val factored = factorRadix235(n)
        if (factored != null) {
            factors = factored
            useBluestein = false
            scratchRe = FloatArray(n)
            scratchIm = FloatArray(n)

            var lRem = n
            var lDone = 1
            stageTwRe = Array(factors.size) { stage ->
                val p = factors[stage]
                val m = p * lDone
                val tw = FloatArray((p - 1) * lDone)
                for (r in 1 until p) {
                    val base = (r - 1) * lDone
                    for (k in 0 until lDone) {
                        val angle = -2.0 * PI * (r.toLong() * k.toLong()).toDouble() / m.toDouble()
                        tw[base + k] = cos(angle).toFloat()
                    }
                }
                lRem /= p
                lDone = m
                tw
            }
            lRem = n
            lDone = 1
            stageTwIm = Array(factors.size) { stage ->
                val p = factors[stage]
                val m = p * lDone
                val tw = FloatArray((p - 1) * lDone)
                for (r in 1 until p) {
                    val base = (r - 1) * lDone
                    for (k in 0 until lDone) {
                        val angle = -2.0 * PI * (r.toLong() * k.toLong()).toDouble() / m.toDouble()
                        tw[base + k] = sin(angle).toFloat()
                    }
                }
                lRem /= p
                lDone = m
                tw
            }

            chirpRe = FloatArray(0)
            chirpIm = FloatArray(0)
            chirpFftRe = FloatArray(0)
            chirpFftIm = FloatArray(0)
            bluWorkRe = FloatArray(0)
            bluWorkIm = FloatArray(0)
            bluPlan = null
        } else {
            factors = IntArray(0)
            useBluestein = true
            scratchRe = FloatArray(0)
            scratchIm = FloatArray(0)
            stageTwRe = emptyArray()
            stageTwIm = emptyArray()

            var m = 1
            while (m < 2 * n - 1) m = m shl 1
            val plan = ComplexFftPlan(m)
            chirpRe = FloatArray(n)
            chirpIm = FloatArray(n)
            chirpFftRe = FloatArray(m)
            chirpFftIm = FloatArray(m)
            bluWorkRe = FloatArray(m)
            bluWorkIm = FloatArray(m)

            for (k in 0 until n) {
                val kk = ((k.toLong() * k.toLong()) % (2L * n.toLong())).toDouble()
                val angle = -PI * kk / n.toDouble()
                val cr = cos(angle).toFloat()
                val ci = sin(angle).toFloat()
                chirpRe[k] = cr
                chirpIm[k] = ci
                chirpFftRe[k] = cr
                chirpFftIm[k] = -ci
                if (k > 0) {
                    chirpFftRe[m - k] = cr
                    chirpFftIm[m - k] = -ci
                }
            }
            plan.forward(chirpFftRe, chirpFftIm)
            bluPlan = plan
        }
    }

    /** Computes in-place forward DFT: `X[k] = sum_m x[m] * exp(-i * 2*pi*k*m / n)`. */
    fun forward(re: FloatArray, im: FloatArray) {
        if (n <= 1) return
        if (useBluestein) {
            forwardBluestein(re, im)
            return
        }
        var srcRe = re
        var srcIm = im
        var dstRe = scratchRe
        var dstIm = scratchIm
        var lRem = n
        var lDone = 1

        for (stage in factors.indices) {
            val p = factors[stage]
            val lNext = lRem / p
            val m = p * lDone
            val twRe = stageTwRe[stage]
            val twIm = stageTwIm[stage]
            when (p) {
                2 -> radix2Stage(srcRe, srcIm, dstRe, dstIm, lNext, lDone, m, twRe, twIm)
                3 -> radix3Stage(srcRe, srcIm, dstRe, dstIm, lNext, lDone, m, twRe, twIm)
                5 -> radix5Stage(srcRe, srcIm, dstRe, dstIm, lNext, lDone, m, twRe, twIm)
            }
            val tmpR = srcRe
            srcRe = dstRe
            dstRe = tmpR
            val tmpI = srcIm
            srcIm = dstIm
            dstIm = tmpI
            lRem = lNext
            lDone = m
        }

        if (srcRe !== re) {
            System.arraycopy(srcRe, 0, re, 0, n)
            System.arraycopy(srcIm, 0, im, 0, n)
        }
    }

    /** Computes in-place inverse DFT: `x[m] = (1/n) * sum_k X[k] * exp(+i * 2*pi*k*m / n)`. */
    fun inverse(re: FloatArray, im: FloatArray) {
        if (n <= 1) return
        for (i in 0 until n) im[i] = -im[i]
        forward(re, im)
        val invN = 1f / n.toFloat()
        for (i in 0 until n) {
            re[i] *= invN
            im[i] = -im[i] * invN
        }
    }

    private fun forwardBluestein(re: FloatArray, im: FloatArray) {
        val plan = bluPlan!!
        val m = plan.n
        bluWorkRe.fill(0f)
        bluWorkIm.fill(0f)
        for (k in 0 until n) {
            val xr = re[k]
            val xi = im[k]
            val cr = chirpRe[k]
            val ci = chirpIm[k]
            bluWorkRe[k] = xr * cr - xi * ci
            bluWorkIm[k] = xr * ci + xi * cr
        }
        plan.forward(bluWorkRe, bluWorkIm)
        for (i in 0 until m) {
            val ar = bluWorkRe[i]
            val ai = bluWorkIm[i]
            val br = chirpFftRe[i]
            val bi = chirpFftIm[i]
            bluWorkRe[i] = ar * br - ai * bi
            bluWorkIm[i] = ar * bi + ai * br
        }
        plan.inverse(bluWorkRe, bluWorkIm)
        for (k in 0 until n) {
            val br = bluWorkRe[k]
            val bi = bluWorkIm[k]
            val cr = chirpRe[k]
            val ci = chirpIm[k]
            re[k] = br * cr - bi * ci
            im[k] = br * ci + bi * cr
        }
    }

    companion object {
        private const val SIN_2PI_3 = -0.8660254f // sin(-2pi/3)
        private const val COS_2PI_5 = 0.309017f
        private const val SIN_2PI_5 = -0.95105654f
        private const val COS_4PI_5 = -0.809017f
        private const val SIN_4PI_5 = -0.58778524f

        private fun factorRadix235(n: Int): IntArray? {
            var rem = n
            val list = ArrayList<Int>(16)
            for (p in intArrayOf(2, 3, 5)) {
                while (rem % p == 0) {
                    list.add(p)
                    rem /= p
                }
            }
            return if (rem == 1) list.toIntArray() else null
        }

        private fun radix2Stage(
            srcRe: FloatArray,
            srcIm: FloatArray,
            dstRe: FloatArray,
            dstIm: FloatArray,
            lNext: Int,
            lDone: Int,
            m: Int,
            twRe: FloatArray,
            twIm: FloatArray,
        ) {
            for (j in 0 until lNext) {
                val i0Base = j * lDone
                val i1Base = (j + lNext) * lDone
                val o0Base = j * m
                val o1Base = o0Base + lDone
                for (k in 0 until lDone) {
                    val v0r = srcRe[i0Base + k]
                    val v0i = srcIm[i0Base + k]
                    val x1r = srcRe[i1Base + k]
                    val x1i = srcIm[i1Base + k]
                    val wr = twRe[k]
                    val wi = twIm[k]
                    val v1r = x1r * wr - x1i * wi
                    val v1i = x1r * wi + x1i * wr
                    dstRe[o0Base + k] = v0r + v1r
                    dstIm[o0Base + k] = v0i + v1i
                    dstRe[o1Base + k] = v0r - v1r
                    dstIm[o1Base + k] = v0i - v1i
                }
            }
        }

        private fun radix3Stage(
            srcRe: FloatArray,
            srcIm: FloatArray,
            dstRe: FloatArray,
            dstIm: FloatArray,
            lNext: Int,
            lDone: Int,
            m: Int,
            twRe: FloatArray,
            twIm: FloatArray,
        ) {
            val l2 = lDone * 2
            for (j in 0 until lNext) {
                val i0Base = j * lDone
                val i1Base = (j + lNext) * lDone
                val i2Base = (j + 2 * lNext) * lDone
                val oBase = j * m
                for (k in 0 until lDone) {
                    val v0r = srcRe[i0Base + k]
                    val v0i = srcIm[i0Base + k]

                    val x1r = srcRe[i1Base + k]
                    val x1i = srcIm[i1Base + k]
                    val w1r = twRe[k]
                    val w1i = twIm[k]
                    val v1r = x1r * w1r - x1i * w1i
                    val v1i = x1r * w1i + x1i * w1r

                    val x2r = srcRe[i2Base + k]
                    val x2i = srcIm[i2Base + k]
                    val w2r = twRe[lDone + k]
                    val w2i = twIm[lDone + k]
                    val v2r = x2r * w2r - x2i * w2i
                    val v2i = x2r * w2i + x2i * w2r

                    val t1r = v1r + v2r
                    val t1i = v1i + v2i
                    val t2r = v0r - 0.5f * t1r
                    val t2i = v0i - 0.5f * t1i
                    val t3r = SIN_2PI_3 * (v1r - v2r)
                    val t3i = SIN_2PI_3 * (v1i - v2i)

                    dstRe[oBase + k] = v0r + t1r
                    dstIm[oBase + k] = v0i + t1i
                    dstRe[oBase + lDone + k] = t2r - t3i
                    dstIm[oBase + lDone + k] = t2i + t3r
                    dstRe[oBase + l2 + k] = t2r + t3i
                    dstIm[oBase + l2 + k] = t2i - t3r
                }
            }
        }

        private fun radix5Stage(
            srcRe: FloatArray,
            srcIm: FloatArray,
            dstRe: FloatArray,
            dstIm: FloatArray,
            lNext: Int,
            lDone: Int,
            m: Int,
            twRe: FloatArray,
            twIm: FloatArray,
        ) {
            for (j in 0 until lNext) {
                val i0Base = j * lDone
                val i1Base = (j + lNext) * lDone
                val i2Base = (j + 2 * lNext) * lDone
                val i3Base = (j + 3 * lNext) * lDone
                val i4Base = (j + 4 * lNext) * lDone
                val oBase = j * m
                for (k in 0 until lDone) {
                    val v0r = srcRe[i0Base + k]
                    val v0i = srcIm[i0Base + k]

                    val x1r = srcRe[i1Base + k]
                    val x1i = srcIm[i1Base + k]
                    val w1r = twRe[k]
                    val w1i = twIm[k]
                    val v1r = x1r * w1r - x1i * w1i
                    val v1i = x1r * w1i + x1i * w1r

                    val x2r = srcRe[i2Base + k]
                    val x2i = srcIm[i2Base + k]
                    val w2r = twRe[lDone + k]
                    val w2i = twIm[lDone + k]
                    val v2r = x2r * w2r - x2i * w2i
                    val v2i = x2r * w2i + x2i * w2r

                    val x3r = srcRe[i3Base + k]
                    val x3i = srcIm[i3Base + k]
                    val w3r = twRe[2 * lDone + k]
                    val w3i = twIm[2 * lDone + k]
                    val v3r = x3r * w3r - x3i * w3i
                    val v3i = x3r * w3i + x3i * w3r

                    val x4r = srcRe[i4Base + k]
                    val x4i = srcIm[i4Base + k]
                    val w4r = twRe[3 * lDone + k]
                    val w4i = twIm[3 * lDone + k]
                    val v4r = x4r * w4r - x4i * w4i
                    val v4i = x4r * w4i + x4i * w4r

                    val s1r = v1r + v4r
                    val s1i = v1i + v4i
                    val s2r = v2r + v3r
                    val s2i = v2i + v3i
                    val d1r = v1r - v4r
                    val d1i = v1i - v4i
                    val d2r = v2r - v3r
                    val d2i = v2i - v3i

                    dstRe[oBase + k] = v0r + s1r + s2r
                    dstIm[oBase + k] = v0i + s1i + s2i

                    val ar = v0r + COS_2PI_5 * s1r + COS_4PI_5 * s2r
                    val ai = v0i + COS_2PI_5 * s1i + COS_4PI_5 * s2i
                    val br = SIN_2PI_5 * d1r + SIN_4PI_5 * d2r
                    val bi = SIN_2PI_5 * d1i + SIN_4PI_5 * d2i
                    dstRe[oBase + lDone + k] = ar - bi
                    dstIm[oBase + lDone + k] = ai + br
                    dstRe[oBase + 4 * lDone + k] = ar + bi
                    dstIm[oBase + 4 * lDone + k] = ai - br

                    val cr = v0r + COS_4PI_5 * s1r + COS_2PI_5 * s2r
                    val ci = v0i + COS_4PI_5 * s1i + COS_2PI_5 * s2i
                    val dr = SIN_4PI_5 * d1r - SIN_2PI_5 * d2r
                    val di = SIN_4PI_5 * d1i - SIN_2PI_5 * d2i
                    dstRe[oBase + 2 * lDone + k] = cr - di
                    dstIm[oBase + 2 * lDone + k] = ci + dr
                    dstRe[oBase + 3 * lDone + k] = cr + di
                    dstIm[oBase + 3 * lDone + k] = ci - dr
                }
            }
        }
    }
}

/**
 * Half-size real-to-complex FFT matching `vDSP_DFT_zrop` / PyTorch `torch.fft.rfft`
 * for any even `nFft >= 8` (including `960` and `6144`).
 */
internal class RealFftPlan(val nFft: Int) {
    val halfN: Int = nFft / 2
    val freqBins: Int = halfN + 1
    private val cfft = ComplexFftPlan(halfN)
    private val zRe = FloatArray(halfN)
    private val zIm = FloatArray(halfN)
    private val twRe = FloatArray(halfN)
    private val twIm = FloatArray(halfN)

    init {
        require(nFft >= 8 && nFft % 2 == 0) { "nFft must be an even integer >= 8, got $nFft" }
        for (k in 0 until halfN) {
            val angle = -2.0 * PI * k.toDouble() / nFft.toDouble()
            twRe[k] = cos(angle).toFloat()
            twIm[k] = sin(angle).toFloat()
        }
    }

    /** Forward real DFT of `timeFrame[0..nFft-1]` -> `outRe[0..halfN]`, `outIm[0..halfN]`. */
    fun forward(timeFrame: FloatArray, outRe: FloatArray, outIm: FloatArray, scale: Float = 1f) {
        for (k in 0 until halfN) {
            zRe[k] = timeFrame[k * 2]
            zIm[k] = timeFrame[k * 2 + 1]
        }
        cfft.forward(zRe, zIm)
        outRe[0] = (zRe[0] + zIm[0]) * scale
        outIm[0] = 0f
        outRe[halfN] = (zRe[0] - zIm[0]) * scale
        outIm[halfN] = 0f
        val halfScale = 0.5f * scale
        for (k in 1 until halfN) {
            val m = halfN - k
            val zkr = zRe[k]
            val zki = zIm[k]
            val zmr = zRe[m]
            val zmi = zIm[m]
            val er = zkr + zmr
            val ei = zki - zmi
            val or = zki + zmi
            val oi = zmr - zkr
            val wr = twRe[k]
            val wi = twIm[k]
            outRe[k] = (er + or * wr - oi * wi) * halfScale
            outIm[k] = (ei + or * wi + oi * wr) * halfScale
        }
    }

    /**
     * Inverse real DFT of `inRe[0..halfN]`, `inIm[0..halfN]` -> `outTime[0..nFft-1]`.
     * Set `unnormalized = true` when caller already applied `1 / nFft` during forward analysis.
     */
    fun inverse(inRe: FloatArray, inIm: FloatArray, outTime: FloatArray, unnormalized: Boolean = false) {
        zRe[0] = 0.5f * (inRe[0] + inRe[halfN])
        zIm[0] = 0.5f * (inRe[0] - inRe[halfN])
        for (k in 1 until halfN) {
            val m = halfN - k
            val xkr = inRe[k]
            val xki = inIm[k]
            val xmr = inRe[m]
            val xmi = inIm[m]
            val er = 0.5f * (xkr + xmr)
            val ei = 0.5f * (xki - xmi)
            val dr = xkr - xmr
            val di = xki + xmi
            val wr = twRe[k]
            val wi = -twIm[k] // conjugate twiddle for inverse
            val or = 0.5f * (dr * wr - di * wi)
            val oi = 0.5f * (dr * wi + di * wr)
            zRe[k] = er - oi
            zIm[k] = ei + or
        }
        cfft.inverse(zRe, zIm)
        val scale = if (unnormalized) nFft.toFloat() else 1f
        for (k in 0 until halfN) {
            outTime[k * 2] = zRe[k] * scale
            outTime[k * 2 + 1] = zIm[k] * scale
        }
    }
}

/**
 * Exact PyTorch-compatible (`center=True`, `pad_mode="reflect"`, periodic Hann window)
 * stereo STFT/iSTFT for UVR MDX-Net separation. Matches Apple `MDXSTFTProcessor`.
 */
internal class MdxStftProcessor(
    val nFft: Int,
    val hopLength: Int,
    val dimF: Int,
) {
    private val halfN = nFft / 2
    private val freqBins = halfN + 1
    private val rfft = RealFftPlan(nFft)
    private val window = FloatArray(nFft)
    private val windowSq = FloatArray(nFft)
    private val frameBuf = FloatArray(nFft)
    private val specRe = FloatArray(freqBins)
    private val specIm = FloatArray(freqBins)

    private var padL = FloatArray(0)
    private var padR = FloatArray(0)
    private var invOutL = FloatArray(0)
    private var invOutR = FloatArray(0)
    private var cachedWinSum = FloatArray(0)
    private var cachedInvWinSum = FloatArray(0)
    private var cachedInvDimT = 0
    private var cachedInvFrameCount = 0

    init {
        require(nFft >= 8 && nFft % 2 == 0 && hopLength > 0 && dimF in 1..freqBins) {
            "Invalid MDX STFT dimensions"
        }
        val twoPiOverN = 2.0 * PI / nFft.toDouble()
        for (i in 0 until nFft) {
            val w = (0.5 * (1.0 - cos(twoPiOverN * i.toDouble()))).toFloat()
            window[i] = w
            windowSq[i] = w * w
        }
    }

    /** Computes `[1, 4, dimF, dimT]` (`L.re, L.im, R.re, R.im`) into `output`. */
    fun forward(
        left: FloatArray,
        right: FloatArray,
        offset: Int = 0,
        frameCount: Int,
        dimT: Int,
        output: FloatArray,
    ) {
        val pad = halfN
        val paddedLen = frameCount + nFft
        if (padL.size != paddedLen) {
            padL = FloatArray(paddedLen)
            padR = FloatArray(paddedLen)
        }
        reflectPad(left, offset, frameCount, pad, padL)
        reflectPad(right, offset, frameCount, pad, padR)

        val strideC = dimF * dimT
        for (ch in 0..1) {
            val reBase = (ch * 2) * strideC
            val imBase = (ch * 2 + 1) * strideC
            val padded = if (ch == 0) padL else padR
            for (t in 0 until dimT) {
                val srcOff = t * hopLength
                for (i in 0 until nFft) {
                    frameBuf[i] = padded[srcOff + i] * window[i]
                }
                rfft.forward(frameBuf, specRe, specIm, scale = 1f)
                for (k in 0 until dimF) {
                    val idx = k * dimT + t
                    output[reBase + idx] = specRe[k]
                    output[imBase + idx] = specIm[k]
                }
            }
        }
    }

    /** Reconstructs centered stereo time-domain audio of length `frameCount`. */
    fun inverseInto(
        spec: FloatArray,
        dimT: Int,
        frameCount: Int,
        outLeft: FloatArray,
        outRight: FloatArray,
    ) {
        val pad = halfN
        val paddedLen = frameCount + nFft
        if (invOutL.size != paddedLen) {
            invOutL = FloatArray(paddedLen)
            invOutR = FloatArray(paddedLen)
        } else {
            invOutL.fill(0f)
            invOutR.fill(0f)
        }

        if (cachedInvDimT != dimT || cachedInvFrameCount != frameCount || cachedInvWinSum.size != frameCount) {
            if (cachedWinSum.size != paddedLen) {
                cachedWinSum = FloatArray(paddedLen)
            } else {
                cachedWinSum.fill(0f)
            }
            for (t in 0 until dimT) {
                val start = t * hopLength
                for (i in 0 until nFft) {
                    cachedWinSum[start + i] += windowSq[i]
                }
            }
            if (cachedInvWinSum.size != frameCount) {
                cachedInvWinSum = FloatArray(frameCount)
            }
            for (i in 0 until frameCount) {
                val denom = cachedWinSum[pad + i]
                cachedInvWinSum[i] = if (denom > 1e-8f) 1f / denom else 0f
            }
            cachedInvDimT = dimT
            cachedInvFrameCount = frameCount
        }

        val strideC = dimF * dimT
        for (ch in 0..1) {
            val reBase = (ch * 2) * strideC
            val imBase = (ch * 2 + 1) * strideC
            val dst = if (ch == 0) invOutL else invOutR
            for (t in 0 until dimT) {
                for (k in 0 until dimF) {
                    val idx = k * dimT + t
                    specRe[k] = spec[reBase + idx]
                    specIm[k] = spec[imBase + idx]
                }
                for (k in dimF until freqBins) {
                    specRe[k] = 0f
                    specIm[k] = 0f
                }
                rfft.inverse(specRe, specIm, frameBuf, unnormalized = false)
                val start = t * hopLength
                for (i in 0 until nFft) {
                    dst[start + i] += frameBuf[i] * window[i]
                }
            }
        }

        for (i in 0 until frameCount) {
            val invW = cachedInvWinSum[i]
            outLeft[i] = invOutL[pad + i] * invW
            outRight[i] = invOutR[pad + i] * invW
        }
    }

    private fun reflectPad(src: FloatArray, offset: Int, count: Int, pad: Int, dst: FloatArray) {
        if (count == 0) {
            dst.fill(0f)
            return
        }
        for (i in 0 until pad) {
            dst[i] = src[offset + reflectIndex(i - pad, count)]
        }
        System.arraycopy(src, offset, dst, pad, count)
        for (i in 0 until pad) {
            dst[pad + count + i] = src[offset + reflectIndex(count + i, count)]
        }
    }

    private fun reflectIndex(i: Int, count: Int): Int {
        if (count <= 1) return 0
        val period = 2 * (count - 1)
        var idx = i % period
        if (idx < 0) idx += period
        if (idx >= count) idx = period - idx
        return idx
    }
}

/**
 * Exact `libDF`-compatible 48 kHz Vorbis-window STFT/iSTFT, causal ERB/complex feature
 * normalization, and 5-tap complex multi-frame Deep Filtering processor.
 * Matches Apple `DFNet3DSPProcessor`.
 */
internal class DfNet3DspProcessor(val config: DfNet3ModelConfig = DfNet3ModelConfig.default48k) {
    val fftSize = config.fftSize
    val hopSize = config.hopSize
    val freqBins = fftSize / 2 + 1
    private val wnorm = 1f / ((fftSize * fftSize) / (2 * hopSize)).toFloat()
    private val window = FloatArray(fftSize)
    private val bandOfBin = IntArray(freqBins)
    private val rfft = RealFftPlan(fftSize)
    private val frameBuf = FloatArray(fftSize)
    private val binRe = FloatArray(freqBins)
    private val binIm = FloatArray(freqBins)

    init {
        validate(config)
        val halfD = (fftSize / 2).toDouble()
        val halfPi = 0.5 * PI
        for (i in 0 until fftSize) {
            val s = sin(halfPi * (i.toDouble() + 0.5) / halfD)
            window[i] = sin(halfPi * s * s).toFloat()
        }
        var cursor = 0
        config.erbWidths.forEachIndexed { bandIdx, width ->
            repeat(width) {
                if (cursor < bandOfBin.size) {
                    bandOfBin[cursor] = bandIdx
                }
                cursor++
            }
        }
    }

    internal data class SpectrumResult(val specRe: FloatArray, val specIm: FloatArray, val numFrames: Int)
    internal data class FeatureResult(val featErb: FloatArray, val featSpecRe: FloatArray, val featSpecIm: FloatArray)
    internal data class EnhancedSpectrum(val outRe: FloatArray, val outIm: FloatArray)

    fun analyzeWithLatencyPad(samples: FloatArray): SpectrumResult {
        val origLen = samples.size
        val paddedLen = ((origLen + fftSize + hopSize - 1) / hopSize) * hopSize
        val numFrames = paddedLen / hopSize
        val padded = FloatArray(paddedLen)
        if (origLen > 0) {
            System.arraycopy(samples, 0, padded, 0, origLen)
        }

        val totalTf = numFrames * freqBins
        val specRe = FloatArray(totalTf)
        val specIm = FloatArray(totalTf)
        val memLen = fftSize - hopSize
        val analysisMem = FloatArray(memLen)
        val split = memLen - hopSize

        for (t in 0 until numFrames) {
            val hopOff = t * hopSize
            for (i in 0 until memLen) {
                frameBuf[i] = analysisMem[i] * window[i]
            }
            for (i in 0 until hopSize) {
                frameBuf[memLen + i] = padded[hopOff + i] * window[memLen + i]
            }
            if (split > 0) {
                System.arraycopy(analysisMem, hopSize, analysisMem, 0, split)
            }
            System.arraycopy(padded, hopOff, analysisMem, split, hopSize)

            rfft.forward(frameBuf, binRe, binIm, scale = wnorm)
            val base = t * freqBins
            System.arraycopy(binRe, 0, specRe, base, freqBins)
            System.arraycopy(binIm, 0, specIm, base, freqBins)
        }
        return SpectrumResult(specRe, specIm, numFrames)
    }

    fun synthesizeAndTrim(
        specRe: FloatArray,
        specIm: FloatArray,
        numFrames: Int,
        origFrameCount: Int,
    ): FloatArray {
        val outLen = numFrames * hopSize
        val fullOut = FloatArray(outLen)
        val memLen = fftSize - hopSize
        val synthMem = FloatArray(memLen)
        val split = memLen - hopSize

        for (t in 0 until numFrames) {
            val base = t * freqBins
            System.arraycopy(specRe, base, binRe, 0, freqBins)
            System.arraycopy(specIm, base, binIm, 0, freqBins)
            rfft.inverse(binRe, binIm, frameBuf, unnormalized = true)
            for (i in 0 until fftSize) {
                frameBuf[i] *= window[i]
            }
            val outBase = t * hopSize
            for (i in 0 until hopSize) {
                val v = frameBuf[i] + synthMem[i]
                fullOut[outBase + i] = if (v.isFinite()) v else 0f
            }
            if (split > 0) {
                for (i in 0 until split) {
                    synthMem[i] = synthMem[i + hopSize] + frameBuf[hopSize + i]
                }
            }
            for (i in 0 until hopSize) {
                synthMem[split + i] = frameBuf[hopSize + split + i]
            }
        }

        val latencyDelay = fftSize - hopSize
        val trimmed = FloatArray(origFrameCount)
        val copyCount = max(0, min(origFrameCount, outLen - latencyDelay))
        if (copyCount > 0) {
            System.arraycopy(fullOut, latencyDelay, trimmed, 0, copyCount)
        }
        return trimmed
    }

    fun extractShiftedFeatures(
        specRe: FloatArray,
        specIm: FloatArray,
        numFrames: Int,
    ): FeatureResult {
        val nbErb = config.nbErb
        val nbDf = config.nbDf
        val alpha = config.normAlpha
        val oneMinusAlpha = 1f - alpha

        val meanState = FloatArray(nbErb)
        if (nbErb > 1) {
            val step = (MEAN_NORM_INIT_MAX - MEAN_NORM_INIT_MIN) / (nbErb - 1).toFloat()
            for (b in 0 until nbErb) meanState[b] = MEAN_NORM_INIT_MIN + b * step
        } else {
            meanState[0] = MEAN_NORM_INIT_MIN
        }

        val unitState = FloatArray(nbDf)
        if (nbDf > 1) {
            val step = (UNIT_NORM_INIT_MAX - UNIT_NORM_INIT_MIN) / (nbDf - 1).toFloat()
            for (f in 0 until nbDf) unitState[f] = UNIT_NORM_INIT_MIN + f * step
        } else {
            unitState[0] = UNIT_NORM_INIT_MIN
        }

        val rawErb = FloatArray(numFrames * nbErb)
        val rawSpecRe = FloatArray(numFrames * nbDf)
        val rawSpecIm = FloatArray(numFrames * nbDf)
        val widths = config.erbWidths

        for (t in 0 until numFrames) {
            val specBase = t * freqBins
            val erbBase = t * nbErb
            var binCursor = 0
            for (b in 0 until nbErb) {
                val w = widths[b]
                var bandSum = 0f
                for (j in 0 until w) {
                    val re = specRe[specBase + binCursor + j]
                    val im = specIm[specBase + binCursor + j]
                    bandSum += re * re + im * im
                }
                binCursor += w
                val avgE = bandSum / w.toFloat()
                val db = kotlin.math.log10(avgE + 1e-10f) * 10f
                val st = db * oneMinusAlpha + meanState[b] * alpha
                meanState[b] = st
                rawErb[erbBase + b] = (db - st) / 40f
            }

            val dfBase = t * nbDf
            for (f in 0 until nbDf) {
                val re = specRe[specBase + f]
                val im = specIm[specBase + f]
                val mag = hypot(re, im)
                val st = mag * oneMinusAlpha + unitState[f] * alpha
                unitState[f] = st
                val invSqrt = 1f / sqrt(max(st, 1e-20f))
                rawSpecRe[dfBase + f] = re * invSqrt
                rawSpecIm[dfBase + f] = im * invSqrt
            }
        }

        val lookahead = config.convLookahead
        if (lookahead <= 0) {
            return FeatureResult(rawErb, rawSpecRe, rawSpecIm)
        }

        val validFrames = max(0, numFrames - lookahead)
        if (validFrames > 0) {
            System.arraycopy(rawErb, lookahead * nbErb, rawErb, 0, validFrames * nbErb)
            System.arraycopy(rawSpecRe, lookahead * nbDf, rawSpecRe, 0, validFrames * nbDf)
            System.arraycopy(rawSpecIm, lookahead * nbDf, rawSpecIm, 0, validFrames * nbDf)
        }
        rawErb.fill(0f, validFrames * nbErb, rawErb.size)
        rawSpecRe.fill(0f, validFrames * nbDf, rawSpecRe.size)
        rawSpecIm.fill(0f, validFrames * nbDf, rawSpecIm.size)
        return FeatureResult(rawErb, rawSpecRe, rawSpecIm)
    }

    fun applyEnhancement(
        specRe: FloatArray,
        specIm: FloatArray,
        erbMasks: FloatArray,
        dfCoefs: FloatArray,
        numFrames: Int,
        attenuationLimitDb: Float? = null,
    ): EnhancedSpectrum {
        val nbErb = config.nbErb
        val nbDf = config.nbDf
        val dfOrder = config.dfOrder
        val dfLookahead = config.dfLookahead
        val coefStrideF = dfOrder * 2
        val coefStrideT = nbDf * coefStrideF
        val totalTf = numFrames * freqBins

        val outRe = FloatArray(totalTf)
        val outIm = FloatArray(totalTf)
        val startOffset = -(dfOrder - 1 - dfLookahead)

        for (t in 0 until numFrames) {
            val outBase = t * freqBins
            val maskBase = t * nbErb
            val coefBaseT = t * coefStrideT

            for (f in 0 until nbDf) {
                var sumRe = 0f
                var sumIm = 0f
                val cBase = coefBaseT + f * coefStrideF
                for (o in 0 until dfOrder) {
                    val srcT = t + startOffset + o
                    if (srcT < 0 || srcT >= numFrames) continue
                    val sIdx = srcT * freqBins + f
                    val sr = specRe[sIdx]
                    val si = specIm[sIdx]
                    val cr = dfCoefs[cBase + o * 2]
                    val ci = dfCoefs[cBase + o * 2 + 1]
                    sumRe += sr * cr - si * ci
                    sumIm += sr * ci + si * cr
                }
                outRe[outBase + f] = if (sumRe.isFinite()) sumRe else 0f
                outIm[outBase + f] = if (sumIm.isFinite()) sumIm else 0f
            }

            for (f in nbDf until freqBins) {
                val gain = erbMasks[maskBase + bandOfBin[f]]
                val safeG = if (gain.isFinite()) gain.coerceIn(0f, 1f) else 0f
                val nr = specRe[outBase + f] * safeG
                val ni = specIm[outBase + f] * safeG
                outRe[outBase + f] = if (nr.isFinite()) nr else 0f
                outIm[outBase + f] = if (ni.isFinite()) ni else 0f
            }
        }

        if (attenuationLimitDb != null && attenuationLimitDb.isFinite() && kotlin.math.abs(attenuationLimitDb) > 0f) {
            val lim = 10.0.pow((-kotlin.math.abs(attenuationLimitDb) / 20f).toDouble()).toFloat()
            val oneMinusLim = 1f - lim
            for (i in 0 until totalTf) {
                outRe[i] = specRe[i] * lim + outRe[i] * oneMinusLim
                outIm[i] = specIm[i] * lim + outIm[i] * oneMinusLim
            }
        }

        return EnhancedSpectrum(outRe, outIm)
    }

    /**
     * In-place equivalent of [applyEnhancement] using a tiny `(backLook + 1) * nbDf` circular
     * staging buffer (~2.3 KB) so low-frequency deep-filter taps read unmodified past frames while
     * eliminating full-track output spectrum allocation (~115 MB on 5-minute 48 kHz recordings).
     */
    fun applyEnhancementInPlace(
        specRe: FloatArray,
        specIm: FloatArray,
        erbMasks: FloatArray,
        dfCoefs: FloatArray,
        numFrames: Int,
        attenuationLimitDb: Float? = null,
    ) {
        if (numFrames <= 0) return
        val nbErb = config.nbErb
        val nbDf = config.nbDf
        val dfOrder = config.dfOrder
        val dfLookahead = config.dfLookahead
        val coefStrideF = dfOrder * 2
        val coefStrideT = nbDf * coefStrideF
        val startOffset = -(dfOrder - 1 - dfLookahead)
        val backLook = max(0, -startOffset)
        val ringSlots = backLook + 1
        val stageRe = FloatArray(ringSlots * nbDf)
        val stageIm = FloatArray(ringSlots * nbDf)

        val useAttenLimit = attenuationLimitDb != null &&
            attenuationLimitDb.isFinite() &&
            kotlin.math.abs(attenuationLimitDb) > 0f
        val lim = if (useAttenLimit) {
            10.0.pow((-kotlin.math.abs(attenuationLimitDb!!) / 20f).toDouble()).toFloat()
        } else {
            0f
        }
        val oneMinusLim = 1f - lim

        for (t in 0 until numFrames) {
            val outBase = t * freqBins
            val maskBase = t * nbErb
            val coefBaseT = t * coefStrideT
            val stageBase = (t % ringSlots) * nbDf

            for (f in 0 until nbDf) {
                var sumRe = 0f
                var sumIm = 0f
                val cBase = coefBaseT + f * coefStrideF
                for (o in 0 until dfOrder) {
                    val srcT = t + startOffset + o
                    if (srcT < 0 || srcT >= numFrames) continue
                    val sIdx = srcT * freqBins + f
                    val sr = specRe[sIdx]
                    val si = specIm[sIdx]
                    val cr = dfCoefs[cBase + o * 2]
                    val ci = dfCoefs[cBase + o * 2 + 1]
                    sumRe += sr * cr - si * ci
                    sumIm += sr * ci + si * cr
                }
                var er = if (sumRe.isFinite()) sumRe else 0f
                var ei = if (sumIm.isFinite()) sumIm else 0f
                if (useAttenLimit) {
                    er = specRe[outBase + f] * lim + er * oneMinusLim
                    ei = specIm[outBase + f] * lim + ei * oneMinusLim
                }
                stageRe[stageBase + f] = er
                stageIm[stageBase + f] = ei
            }

            if (t >= backLook) {
                val flushT = t - backLook
                val flushBase = (flushT % ringSlots) * nbDf
                System.arraycopy(stageRe, flushBase, specRe, flushT * freqBins, nbDf)
                System.arraycopy(stageIm, flushBase, specIm, flushT * freqBins, nbDf)
            }

            for (f in nbDf until freqBins) {
                val gain = erbMasks[maskBase + bandOfBin[f]]
                val safeG = if (gain.isFinite()) gain.coerceIn(0f, 1f) else 0f
                val origRe = specRe[outBase + f]
                val origIm = specIm[outBase + f]
                val nr = origRe * safeG
                val ni = origIm * safeG
                var er = if (nr.isFinite()) nr else 0f
                var ei = if (ni.isFinite()) ni else 0f
                if (useAttenLimit) {
                    er = origRe * lim + er * oneMinusLim
                    ei = origIm * lim + ei * oneMinusLim
                }
                specRe[outBase + f] = er
                specIm[outBase + f] = ei
            }
        }

        val firstUnflushed = max(0, numFrames - backLook)
        for (flushT in firstUnflushed until numFrames) {
            val flushBase = (flushT % ringSlots) * nbDf
            System.arraycopy(stageRe, flushBase, specRe, flushT * freqBins, nbDf)
            System.arraycopy(stageIm, flushBase, specIm, flushT * freqBins, nbDf)
        }
    }

    companion object {
        private const val MEAN_NORM_INIT_MIN = -60f
        private const val MEAN_NORM_INIT_MAX = -90f
        private const val UNIT_NORM_INIT_MIN = 0.001f
        private const val UNIT_NORM_INIT_MAX = 0.0001f

        fun validate(config: DfNet3ModelConfig) {
            require(config.sampleRateHz > 0) { "sampleRateHz must be positive" }
            require(config.fftSize >= 8 && config.fftSize % 2 == 0) { "fftSize must be even >= 8" }
            require(config.hopSize > 0 && config.hopSize * 2 <= config.fftSize && config.fftSize % config.hopSize == 0) {
                "hopSize must divide fftSize with >= 50% overlap"
            }
            val expectedBins = config.fftSize / 2 + 1
            require(config.nbErb > 0 && config.erbWidths.size == config.nbErb) { "erbWidths size mismatch" }
            require(config.erbWidths.all { it > 0 } && config.erbWidths.sum() == expectedBins) {
                "erbWidths must sum to fftSize/2 + 1"
            }
            require(config.nbDf in 1..expectedBins) { "nbDf out of range" }
            require(config.dfOrder >= 1 && config.dfLookahead in 0 until config.dfOrder) {
                "dfOrder / dfLookahead invalid"
            }
            require(config.convLookahead >= 0 && config.chunkFrames >= 1) { "chunkFrames invalid" }
            require(config.normAlpha.isFinite() && config.normAlpha > 0f && config.normAlpha < 1f) {
                "normAlpha invalid"
            }
        }
    }
}
