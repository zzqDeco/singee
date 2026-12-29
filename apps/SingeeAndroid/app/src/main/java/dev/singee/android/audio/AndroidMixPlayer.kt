// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.audio

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Process
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread
import kotlin.math.exp
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToLong
import kotlin.math.sqrt
import kotlin.math.tanh

data class MixPlaybackState(
    val isPlaying: Boolean = false,
    val currentTimeSec: Double = 0.0,
    val durationSec: Double = 0.0,
)

/**
 * Synchronized 48 kHz stereo `AudioTrack` mixer previewing vocal (`vocal_polished.wav` /
 * `vocal_clean.wav` / `vocal_raw.wav`) aligned against optional `bgm_raw.wav` & `bgm_inst.wav`.
 */
internal class AndroidMixPlayer {
    private val lock = Any()
    private val playingFlag = AtomicBoolean(false)
    private val cursorFrame = AtomicLong(0L)

    @Volatile
    private var vocalGainLinear: Float = 1f

    @Volatile
    private var bgmGainLinear: Float = 1f

    @Volatile
    private var originalVocalMix: Float = 1f

    @Volatile
    private var mixGlueAmount: Float = 0f

    @Volatile
    private var alignmentOffsetMs: Double = 0.0

    @Volatile
    private var trimStartSec: Double = 0.0

    @Volatile
    private var trimEndSec: Double? = null

    private var vocalStereo: FloatArray = FloatArray(0)
    private var vocalFrames: Int = 0
    private var bgmStereo: FloatArray = FloatArray(0)
    private var bgmFrames: Int = 0
    private var bgmInstStereo: FloatArray = FloatArray(0)
    private var bgmInstFrames: Int = 0

    private var playThread: Thread? = null
    private var audioTrack: AudioTrack? = null

    private val _state = MutableStateFlow(MixPlaybackState())
    val state: StateFlow<MixPlaybackState> = _state.asStateFlow()

    fun load(
        vocalFile: File,
        bgmFile: File?,
        bgmInstFile: File? = null,
        alignmentOffsetMs: Double = 0.0,
        originalVocalMix: Float = 1f,
        mixGlue: Float = 0f,
    ): Boolean {
        val vocalDecoded = WavFloatIo.readWav(vocalFile) ?: return false
        val vocalResampled = WavFloatIo.resampleInterleaved(
            WavFloatIo.toInterleavedStereo(vocalDecoded.samples, vocalDecoded.channels),
            2,
            vocalDecoded.sampleRateHz,
            SINGEE_SAMPLE_RATE_HZ,
        )
        val bgmDecoded = bgmFile?.let { WavFloatIo.readWav(it) }
        val bgmResampled = if (bgmDecoded != null && bgmDecoded.frameCount > 0) {
            WavFloatIo.resampleInterleaved(
                WavFloatIo.toInterleavedStereo(bgmDecoded.samples, bgmDecoded.channels),
                2,
                bgmDecoded.sampleRateHz,
                SINGEE_SAMPLE_RATE_HZ,
            )
        } else {
            FloatArray(0)
        }
        val instDecoded = bgmInstFile?.let { WavFloatIo.readWav(it) }
        val instResampled = if (instDecoded != null && instDecoded.frameCount > 0) {
            WavFloatIo.resampleInterleaved(
                WavFloatIo.toInterleavedStereo(instDecoded.samples, instDecoded.channels),
                2,
                instDecoded.sampleRateHz,
                SINGEE_SAMPLE_RATE_HZ,
            )
        } else {
            FloatArray(0)
        }

        synchronized(lock) {
            stopPlaybackLocked(resetPosition = true)
            vocalStereo = vocalResampled
            vocalFrames = vocalResampled.size / 2
            bgmStereo = bgmResampled
            bgmFrames = bgmResampled.size / 2
            bgmInstStereo = instResampled
            bgmInstFrames = instResampled.size / 2
            this.alignmentOffsetMs = if (alignmentOffsetMs.isFinite()) alignmentOffsetMs else 0.0
            this.originalVocalMix = originalVocalMix.coerceIn(0f, 1f)
            this.mixGlueAmount = if (mixGlue.isFinite()) mixGlue.coerceIn(0f, 1f) else 0f
            val durationSec = totalFramesLocked().toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble()
            _state.value = MixPlaybackState(
                isPlaying = false,
                currentTimeSec = 0.0,
                durationSec = durationSec,
            )
        }
        return true
    }

    fun setMixGlue(glue: Float) {
        mixGlueAmount = if (glue.isFinite()) glue.coerceIn(0f, 1f) else 0f
    }

    fun replaceTracks(
        vocalFile: File,
        bgmFile: File?,
        bgmInstFile: File? = null,
        mixGlue: Float? = null,
    ): Boolean {
        val vocalDecoded = WavFloatIo.readWav(vocalFile) ?: return false
        val vocalResampled = WavFloatIo.resampleInterleaved(
            WavFloatIo.toInterleavedStereo(vocalDecoded.samples, vocalDecoded.channels),
            2,
            vocalDecoded.sampleRateHz,
            SINGEE_SAMPLE_RATE_HZ,
        )
        val bgmDecoded = bgmFile?.let { WavFloatIo.readWav(it) }
        val bgmResampled = if (bgmDecoded != null && bgmDecoded.frameCount > 0) {
            WavFloatIo.resampleInterleaved(
                WavFloatIo.toInterleavedStereo(bgmDecoded.samples, bgmDecoded.channels),
                2,
                bgmDecoded.sampleRateHz,
                SINGEE_SAMPLE_RATE_HZ,
            )
        } else {
            FloatArray(0)
        }
        val instDecoded = bgmInstFile?.let { WavFloatIo.readWav(it) }
        val instResampled = if (instDecoded != null && instDecoded.frameCount > 0) {
            WavFloatIo.resampleInterleaved(
                WavFloatIo.toInterleavedStereo(instDecoded.samples, instDecoded.channels),
                2,
                instDecoded.sampleRateHz,
                SINGEE_SAMPLE_RATE_HZ,
            )
        } else {
            FloatArray(0)
        }
        synchronized(lock) {
            val wasPlaying = playingFlag.get()
            val pos = cursorFrame.get()
            stopPlaybackLocked(resetPosition = false)
            vocalStereo = vocalResampled
            vocalFrames = vocalResampled.size / 2
            bgmStereo = bgmResampled
            bgmFrames = bgmResampled.size / 2
            bgmInstStereo = instResampled
            bgmInstFrames = instResampled.size / 2
            if (mixGlue != null) {
                mixGlueAmount = if (mixGlue.isFinite()) mixGlue.coerceIn(0f, 1f) else 0f
            }
            val total = totalFramesLocked()
            val clamped = pos.coerceIn(0L, total)
            cursorFrame.set(clamped)
            _state.value = MixPlaybackState(
                isPlaying = false,
                currentTimeSec = clamped.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
                durationSec = total.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
            )
            if (wasPlaying && clamped < total) {
                startPlaybackLocked()
            }
        }
        return true
    }

    fun replaceVocalTrack(vocalFile: File): Boolean {
        val vocalDecoded = WavFloatIo.readWav(vocalFile) ?: return false
        val vocalResampled = WavFloatIo.resampleInterleaved(
            WavFloatIo.toInterleavedStereo(vocalDecoded.samples, vocalDecoded.channels),
            2,
            vocalDecoded.sampleRateHz,
            SINGEE_SAMPLE_RATE_HZ,
        )
        synchronized(lock) {
            val wasPlaying = playingFlag.get()
            val pos = cursorFrame.get()
            stopPlaybackLocked(resetPosition = false)
            vocalStereo = vocalResampled
            vocalFrames = vocalResampled.size / 2
            val total = totalFramesLocked()
            val clamped = pos.coerceIn(0L, total)
            cursorFrame.set(clamped)
            _state.value = MixPlaybackState(
                isPlaying = false,
                currentTimeSec = clamped.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
                durationSec = total.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
            )
            if (wasPlaying && clamped < total) {
                startPlaybackLocked()
            }
        }
        return true
    }

    fun setGains(vocalLinear: Float, bgmLinear: Float) {
        vocalGainLinear = if (vocalLinear.isFinite()) vocalLinear.coerceIn(0f, 16f) else 0f
        bgmGainLinear = if (bgmLinear.isFinite()) bgmLinear.coerceIn(0f, 16f) else 0f
    }

    fun setAlignmentOffsetMs(offsetMs: Double) {
        synchronized(lock) {
            alignmentOffsetMs = if (offsetMs.isFinite()) offsetMs.coerceIn(-10_000.0, 10_000.0) else 0.0
            val total = totalFramesLocked()
            val clamped = cursorFrame.get().coerceIn(0L, total)
            cursorFrame.set(clamped)
            _state.value = _state.value.copy(
                currentTimeSec = clamped.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
                durationSec = total.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
            )
        }
    }

    fun setOriginalVocalMix(mix: Float) {
        originalVocalMix = if (mix.isFinite()) mix.coerceIn(0f, 1f) else 1f
    }

    fun setTrimRange(startSec: Double, endSec: Double?) {
        synchronized(lock) {
            trimStartSec = if (startSec.isFinite()) max(0.0, startSec) else 0.0
            trimEndSec = endSec?.takeIf { it.isFinite() && it > 0.0 }
        }
    }

    private fun trimBoundsFramesLocked(total: Long): Pair<Long, Long> {
        if (total <= 0L) return 0L to 0L
        val startF = (trimStartSec * SINGEE_SAMPLE_RATE_HZ.toDouble()).roundToLong().coerceIn(0L, total)
        val rawEnd = trimEndSec?.let { (it * SINGEE_SAMPLE_RATE_HZ.toDouble()).roundToLong() } ?: total
        val endF = rawEnd.coerceIn(min(total, startF + 1L), total)
        return startF to endF
    }

    fun play() {
        synchronized(lock) {
            if (playingFlag.get()) return
            val total = totalFramesLocked()
            if (total <= 0L) return
            val (startF, endF) = trimBoundsFramesLocked(total)
            val cur = cursorFrame.get()
            if (cur < startF || cur >= endF) {
                cursorFrame.set(startF)
            }
            startPlaybackLocked()
        }
    }

    fun pause() {
        synchronized(lock) {
            stopPlaybackLocked(resetPosition = false)
        }
    }

    fun stop() {
        synchronized(lock) {
            stopPlaybackLocked(resetPosition = true)
        }
    }

    fun seek(seconds: Double) {
        synchronized(lock) {
            val total = totalFramesLocked()
            val target = if (seconds.isFinite()) {
                (seconds * SINGEE_SAMPLE_RATE_HZ.toDouble()).roundToLong().coerceIn(0L, total)
            } else {
                0L
            }
            cursorFrame.set(target)
            _state.value = _state.value.copy(
                currentTimeSec = target.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
                durationSec = total.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
            )
        }
    }

    fun unload() {
        synchronized(lock) {
            stopPlaybackLocked(resetPosition = true)
            vocalStereo = FloatArray(0)
            vocalFrames = 0
            bgmStereo = FloatArray(0)
            bgmFrames = 0
            bgmInstStereo = FloatArray(0)
            bgmInstFrames = 0
            _state.value = MixPlaybackState()
        }
    }

    fun release() {
        unload()
    }

    private fun totalFramesLocked(): Long {
        val hasBgm = bgmFrames > 0 || bgmInstFrames > 0
        if (!hasBgm) return vocalFrames.toLong()
        val offsetFrames = ((alignmentOffsetMs / 1_000.0) * SINGEE_SAMPLE_RATE_HZ.toDouble()).roundToLong()
        val vocalEnd = max(0L, vocalFrames.toLong() + offsetFrames)
        val bgmEnd = max(bgmFrames, bgmInstFrames).toLong()
        return max(vocalEnd, bgmEnd)
    }

    private fun startPlaybackLocked() {
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val format = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
            .setSampleRate(SINGEE_SAMPLE_RATE_HZ)
            .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
            .build()
        val minBuf = AudioTrack.getMinBufferSize(
            SINGEE_SAMPLE_RATE_HZ,
            AudioFormat.CHANNEL_OUT_STEREO,
            AudioFormat.ENCODING_PCM_FLOAT,
        )
        val track = AudioTrack.Builder()
            .setAudioAttributes(attrs)
            .setAudioFormat(format)
            .setBufferSizeInBytes(max(minBuf * 2, 2048 * 2 * 4))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        audioTrack = track
        playingFlag.set(true)
        track.play()

        val vData = vocalStereo
        val vFrames = vocalFrames
        val bData = bgmStereo
        val bFrames = bgmFrames
        val instData = bgmInstStereo
        val instFrames = bgmInstFrames
        val total = totalFramesLocked()

        _state.value = _state.value.copy(
            isPlaying = true,
            durationSec = total.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
        )

        playThread = thread(name = "singee-android-mix-player", isDaemon = true) {
            Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
            val blockFrames = 1024
            val outBuf = FloatArray(blockFrames * 2)
            val busAtt = exp(-1.0 / (0.0125 * SINGEE_SAMPLE_RATE_HZ.toDouble()))
            val busRel = exp(-1.0 / (0.070 * SINGEE_SAMPLE_RATE_HZ.toDouble()))
            var busEnvSq = 0.0
            while (playingFlag.get()) {
                val startFrame = cursorFrame.get()
                val trimStartF = (trimStartSec * SINGEE_SAMPLE_RATE_HZ.toDouble()).roundToLong().coerceIn(0L, total)
                val trimEndF = trimEndSec
                    ?.let { (it * SINGEE_SAMPLE_RATE_HZ.toDouble()).roundToLong().coerceIn(min(total, trimStartF + 1L), total) }
                    ?: total
                if (startFrame >= trimEndF) {
                    playingFlag.set(false)
                    cursorFrame.set(trimStartF)
                    _state.value = _state.value.copy(
                        isPlaying = false,
                        currentTimeSec = trimStartF.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
                    )
                    break
                }
                val frames = min(blockFrames.toLong(), trimEndF - startFrame).toInt()
                val vGain = vocalGainLinear
                val bGain = bgmGainLinear
                val origMix = originalVocalMix
                val hasInst = instFrames > 0
                val hasBgm = bFrames > 0 || hasInst
                val offsetMs = alignmentOffsetMs
                val glue = if (hasBgm) mixGlueAmount.toDouble().coerceIn(0.0, 1.0) else 0.0
                val makeupLin = if (glue > 1e-4) 10.0.pow((0.75 * glue) / 20.0) else 1.0
                val satBlend = 0.045 * glue

                for (i in 0 until frames) {
                    val tFrame = startFrame + i
                    var l = 0f
                    var r = 0f

                    val vIdx = WavFloatIo.vocalFrameForTimeline(tFrame, offsetMs, SINGEE_SAMPLE_RATE_HZ)
                    if (vIdx in 0L until vFrames.toLong()) {
                        val base = vIdx.toInt() * 2
                        l += vData[base] * vGain
                        r += vData[base + 1] * vGain
                    }

                    if (bGain > 0f) {
                        if (hasInst) {
                            if (tFrame < bFrames.toLong()) {
                                val base = tFrame.toInt() * 2
                                val g = bGain * origMix
                                l += bData[base] * g
                                r += bData[base + 1] * g
                            }
                            if (tFrame < instFrames.toLong()) {
                                val base = tFrame.toInt() * 2
                                val g = bGain * (1f - origMix)
                                l += instData[base] * g
                                r += instData[base + 1] * g
                            }
                        } else if (tFrame < bFrames.toLong()) {
                            val base = tFrame.toInt() * 2
                            l += bData[base] * bGain
                            r += bData[base + 1] * bGain
                        }
                    }

                    if (glue > 1e-4) {
                        val dl = l.toDouble()
                        val dr = r.toDouble()
                        val detSq = 0.5 * (dl * dl + dr * dr)
                        val c = if (detSq > busEnvSq) busAtt else busRel
                        busEnvSq = c * busEnvSq + (1.0 - c) * detSq
                        val env = max(sqrt(busEnvSq), 1e-12)
                        val overDb = 20.0 * log10(env) - (-13.5)
                        val slope = 1.0 - 1.0 / 1.65
                        val grDb = when {
                            overDb <= -3.0 -> 0.0
                            overDb < 3.0 -> {
                                val t = overDb + 3.0
                                slope * (t * t) / 12.0
                            }
                            else -> slope * overDb
                        }.coerceAtMost(2.2 * glue)
                        val gain = 10.0.pow(-grDb / 20.0) * makeupLin
                        val gl = dl * gain
                        val gr = dr * gain
                        l = (gl + satBlend * (tanh(1.15 * gl) - gl)).toFloat()
                        r = (gr + satBlend * (tanh(1.15 * gr) - gr)).toFloat()
                    }

                    outBuf[i * 2] = WavFloatIo.softLimit(l)
                    outBuf[i * 2 + 1] = WavFloatIo.softLimit(r)
                }

                track.write(outBuf, 0, frames * 2, AudioTrack.WRITE_BLOCKING)
                if (playingFlag.get()) {
                    val next = startFrame + frames
                    val advanced = cursorFrame.compareAndSet(startFrame, next)
                    val effectiveFrame = if (advanced) next else cursorFrame.get()
                    _state.update {
                        if (it.isPlaying) {
                            it.copy(currentTimeSec = effectiveFrame.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble())
                        } else {
                            it
                        }
                    }
                }
            }
        }
    }

    private fun stopPlaybackLocked(resetPosition: Boolean) {
        playingFlag.set(false)
        runCatching { audioTrack?.pause() }
        runCatching { audioTrack?.flush() }
        runCatching { audioTrack?.stop() }
        runCatching { playThread?.join(1_000L) }
        runCatching { audioTrack?.release() }
        playThread = null
        audioTrack = null
        if (resetPosition) {
            cursorFrame.set(0L)
        }
        val total = totalFramesLocked()
        _state.value = MixPlaybackState(
            isPlaying = false,
            currentTimeSec = cursorFrame.get().toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
            durationSec = total.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
        )
    }
}
