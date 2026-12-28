// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.audio

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.os.Process
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import uniffi.singee_bridge.AccompanimentMode
import uniffi.singee_bridge.AlignmentInputs
import uniffi.singee_bridge.ProjectSummary
import uniffi.singee_bridge.TakeRecorder
import uniffi.singee_bridge.computeAlignmentOffsetMs
import java.io.IOException
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread
import kotlin.math.max
import kotlin.math.min

data class AndroidAudioTelemetry(
    val vocalPeak: Float = 0f,
    val vocalRms: Float = 0f,
    val bgmPeak: Float = 0f,
    val bgmRms: Float = 0f,
    val vocalClipped: Boolean = false,
    val recordedVocalFrames: Long = 0L,
    val recordedBgmFrames: Long = 0L,
    val droppedVocalSamples: Long = 0L,
    val droppedBgmSamples: Long = 0L,
    val writerError: Boolean = false,
    val isMonitoring: Boolean = false,
    val isRecording: Boolean = false,
    val isSystemCaptureAuthorized: Boolean = false,
    val activeMode: AccompanimentMode = AccompanimentMode.SYSTEM_PASSTHROUGH,
)

/**
 * Split-track Android 10+ (API 29+) audio capture engine.
 *
 * - Vocal ear-return monitoring is strictly disabled on mobile (`liveVocalMonitoring == false`),
 *   so zero microphone loopback is ever routed to headphones/speakers.
 * - `SYSTEM_PASSTHROUGH` captures internal audio from other apps via `MediaProjection` +
 *   `AudioPlaybackCaptureConfiguration` with `excludeUid(Process.myUid())` into `bgm_raw.wav`
 *   concurrently with dry microphone capture into `vocal_raw.wav`.
 * - `FILE_PLAYBACK` plays imported local accompaniment via `AudioTrack` (scalable by pre-listening
 *   volume) while writing unmodified pre-fader stereo PCM into `bgm_raw.wav`.
 */
internal class AndroidSplitTrackEngine(private val context: Context) {
    private val stateLock = Any()
    private val running = AtomicBoolean(false)
    private val recording = AtomicBoolean(false)

    private val vocalFramesCounter = AtomicLong(0L)
    private val bgmFramesCounter = AtomicLong(0L)
    private val droppedVocalSamplesCounter = AtomicLong(0L)
    private val droppedBgmSamplesCounter = AtomicLong(0L)
    private val writerFailed = AtomicBoolean(false)
    private val firstVocalNanos = AtomicLong(0L)
    private val firstBgmNanos = AtomicLong(0L)

    @Volatile
    private var bgmPlaybackGain: Float = 1.0f

    private var activeMode: AccompanimentMode = AccompanimentMode.SYSTEM_PASSTHROUGH
    private var mediaProjection: MediaProjection? = null
    private var fileAccompaniment: DecodedAccompaniment? = null

    private var micRecord: AudioRecord? = null
    private var playbackCaptureRecord: AudioRecord? = null
    private var fileAudioTrack: AudioTrack? = null

    private var micThread: Thread? = null
    private var bgmThread: Thread? = null
    private var writerThread: Thread? = null

    private var activeRecorder: TakeRecorder? = null
    private val writeQueue = ArrayBlockingQueue<PcmWriteEvent>(256)

    private val _telemetry = MutableStateFlow(AndroidAudioTelemetry())
    val telemetry: StateFlow<AndroidAudioTelemetry> = _telemetry.asStateFlow()

    private sealed class PcmWriteEvent {
        class Vocal(val mono: FloatArray) : PcmWriteEvent()
        class Bgm(val interleavedStereo: FloatArray) : PcmWriteEvent()
        object Stop : PcmWriteEvent()
    }

    fun setMode(mode: AccompanimentMode) {
        synchronized(stateLock) {
            check(!recording.get()) { "mode is locked while recording" }
            if (mode == activeMode) return
            val wasRunning = running.get()
            if (wasRunning) {
                stopInternalLocked()
            }
            activeMode = mode
            _telemetry.update {
                it.copy(
                    activeMode = mode,
                    isMonitoring = false,
                    isRecording = false,
                    bgmPeak = 0f,
                    bgmRms = 0f,
                )
            }
        }
    }

    fun setBgmPlaybackGain(gain: Float) {
        bgmPlaybackGain = if (gain.isFinite()) gain.coerceIn(0f, 2f) else 1f
    }

    fun setMediaProjection(projection: MediaProjection?) {
        synchronized(stateLock) {
            mediaProjection = projection
            _telemetry.update {
                it.copy(isSystemCaptureAuthorized = projection != null)
            }
        }
    }

    fun hasMediaProjection(): Boolean = synchronized(stateLock) { mediaProjection != null }

    fun setLoadedAccompaniment(decoded: DecodedAccompaniment?) {
        synchronized(stateLock) {
            check(!recording.get()) { "cannot change accompaniment while recording" }
            fileAccompaniment = decoded
        }
    }

    fun hasLoadedAccompaniment(): Boolean = synchronized(stateLock) { fileAccompaniment != null }

    /**
     * Starts live metering (microphone + optional system internal audio levels) without
     * outputting any vocal ear-return to headphones.
     */
    fun startLevelPreview() {
        synchronized(stateLock) {
            if (running.get()) return
            startStreamsLocked(recorder = null)
        }
    }

    fun stopLevelPreview() {
        synchronized(stateLock) {
            if (recording.get()) return
            stopInternalLocked()
        }
    }

    /**
     * Starts split-track non-destructive capture writing `vocal_raw.wav` and optional `bgm_raw.wav`.
     */
    fun startRecording(
        parentDir: String,
        projectId: String,
        createdAt: String,
    ) {
        synchronized(stateLock) {
            check(!recording.get()) { "already recording" }
            if (running.get()) {
                stopInternalLocked()
            }
            if (activeMode == AccompanimentMode.SYSTEM_PASSTHROUGH && mediaProjection == null) {
                throw IllegalStateException("system audio capture permission not granted")
            }
            if (activeMode == AccompanimentMode.FILE_PLAYBACK && fileAccompaniment == null) {
                throw IllegalStateException("no accompaniment file loaded")
            }

            val hasBgm = activeMode == AccompanimentMode.SYSTEM_PASSTHROUGH ||
                activeMode == AccompanimentMode.FILE_PLAYBACK
            val recorder = TakeRecorder.start(
                parentDir = parentDir,
                projectId = projectId,
                createdAt = createdAt,
                mode = activeMode,
                hasBgm = hasBgm,
            )
            try {
                startStreamsLocked(recorder = recorder)
            } catch (t: Throwable) {
                runCatching { recorder.cancel() }
                stopInternalLocked()
                throw t
            }
        }
    }

    /**
     * Stops capture, flushes queued PCM frames, computes initial alignment offset via Rust core,
     * and finalizes the `.singee` bundle atomically.
     */
    fun stopRecording(): ProjectSummary? {
        val recorderToFinish: TakeRecorder?
        val modeAtStop: AccompanimentMode
        val vocalNanos: Long
        val bgmNanos: Long
        val hadBgm: Boolean
        val hadWriterError: Boolean

        synchronized(stateLock) {
            if (!recording.get()) return null
            recorderToFinish = activeRecorder
            modeAtStop = activeMode
            stopInternalLocked()
            vocalNanos = firstVocalNanos.get()
            bgmNanos = firstBgmNanos.get()
            hadBgm = bgmFramesCounter.get() > 0L
            hadWriterError = writerFailed.get()
        }

        val recorder = recorderToFinish ?: return null
        if (hadWriterError) {
            runCatching { recorder.cancel() }
            throw IOException("audio writer failed while recording")
        }
        val offsetMs = computeInitialAlignmentOffsetMs(
            mode = modeAtStop,
            hadBgm = hadBgm,
            firstVocalNanos = vocalNanos,
            firstBgmNanos = bgmNanos,
        )
        return recorder.finish(offsetMs)
    }

    fun release() {
        synchronized(stateLock) {
            val unfinished = activeRecorder
            stopInternalLocked()
            if (unfinished != null) {
                runCatching { unfinished.cancel() }
            }
            mediaProjection?.stop()
            mediaProjection = null
        }
    }

    @SuppressLint("MissingPermission")
    private fun startStreamsLocked(recorder: TakeRecorder?) {
        writeQueue.clear()
        vocalFramesCounter.set(0L)
        bgmFramesCounter.set(0L)
        droppedVocalSamplesCounter.set(0L)
        droppedBgmSamplesCounter.set(0L)
        writerFailed.set(false)
        firstVocalNanos.set(0L)
        firstBgmNanos.set(0L)

        activeRecorder = recorder
        val isRec = recorder != null
        recording.set(isRec)
        running.set(true)

        val mic = buildMicRecord()
        micRecord = mic

        val bgmCapture: AudioRecord? = if (activeMode == AccompanimentMode.SYSTEM_PASSTHROUGH && mediaProjection != null) {
            buildPlaybackCaptureRecord(mediaProjection!!)
        } else {
            null
        }
        playbackCaptureRecord = bgmCapture

        val localTrack: AudioTrack? = if (activeMode == AccompanimentMode.FILE_PLAYBACK && isRec && fileAccompaniment != null) {
            buildFilePlaybackTrack()
        } else {
            null
        }
        fileAudioTrack = localTrack

        if (recorder != null) {
            writerThread = thread(name = "singee-android-writer", isDaemon = true) {
                drainWriteQueue(recorder)
            }
        }

        mic.startRecording()
        micThread = thread(name = "singee-android-mic", isDaemon = true) {
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
            runMicLoop(mic, isRec)
        }

        if (bgmCapture != null) {
            bgmCapture.startRecording()
            bgmThread = thread(name = "singee-android-bgm-capture", isDaemon = true) {
                Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
                runPlaybackCaptureLoop(bgmCapture, isRec)
            }
        } else if (localTrack != null && fileAccompaniment != null) {
            val decoded = fileAccompaniment!!
            localTrack.play()
            bgmThread = thread(name = "singee-android-bgm-file", isDaemon = true) {
                Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
                runFilePlaybackLoop(localTrack, decoded)
            }
        }

        _telemetry.update {
            it.copy(
                isMonitoring = true,
                isRecording = isRec,
                recordedVocalFrames = 0L,
                recordedBgmFrames = 0L,
                droppedVocalSamples = 0L,
                droppedBgmSamples = 0L,
                writerError = false,
                vocalClipped = false,
                activeMode = activeMode,
                isSystemCaptureAuthorized = mediaProjection != null,
            )
        }
    }

    private fun stopInternalLocked() {
        running.set(false)
        recording.set(false)

        runCatching { micRecord?.stop() }
        runCatching { playbackCaptureRecord?.stop() }
        runCatching { fileAudioTrack?.pause() }
        runCatching { fileAudioTrack?.flush() }
        runCatching { fileAudioTrack?.stop() }

        runCatching { micThread?.join(1_500L) }
        runCatching { bgmThread?.join(1_500L) }
        micThread = null
        bgmThread = null

        if (writerThread != null) {
            writeQueue.offer(PcmWriteEvent.Stop, 500L, TimeUnit.MILLISECONDS)
            runCatching { writerThread?.join(3_000L) }
            writerThread = null
        }

        runCatching { micRecord?.release() }
        runCatching { playbackCaptureRecord?.release() }
        runCatching { fileAudioTrack?.release() }
        micRecord = null
        playbackCaptureRecord = null
        fileAudioTrack = null
        activeRecorder = null

        _telemetry.update {
            it.copy(
                vocalPeak = 0f,
                vocalRms = 0f,
                bgmPeak = 0f,
                bgmRms = 0f,
                vocalClipped = false,
                isMonitoring = false,
                isRecording = false,
                isSystemCaptureAuthorized = mediaProjection != null,
            )
        }
    }

    @SuppressLint("MissingPermission")
    private fun buildMicRecord(): AudioRecord {
        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val supportsUnprocessed = audioManager.getProperty(AudioManager.PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED) == "true"
        val preferredSource = if (supportsUnprocessed) {
            MediaRecorder.AudioSource.UNPROCESSED
        } else {
            MediaRecorder.AudioSource.VOICE_RECOGNITION
        }
        val format = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
            .setSampleRate(SINGEE_SAMPLE_RATE_HZ)
            .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
            .build()
        val minBuf = AudioRecord.getMinBufferSize(
            SINGEE_SAMPLE_RATE_HZ,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_FLOAT,
        )
        val bufferBytes = max(minBuf * 2, 1024 * 4)

        val primary = runCatching {
            AudioRecord.Builder()
                .setAudioSource(preferredSource)
                .setAudioFormat(format)
                .setBufferSizeInBytes(bufferBytes)
                .build()
        }.getOrNull()
        if (primary != null && primary.state == AudioRecord.STATE_INITIALIZED) {
            return primary
        }
        primary?.release()

        val fallback = AudioRecord.Builder()
            .setAudioSource(MediaRecorder.AudioSource.MIC)
            .setAudioFormat(format)
            .setBufferSizeInBytes(bufferBytes)
            .build()
        check(fallback.state == AudioRecord.STATE_INITIALIZED) {
            fallback.release()
            "failed to initialize microphone AudioRecord"
        }
        return fallback
    }

    @SuppressLint("MissingPermission")
    private fun buildPlaybackCaptureRecord(projection: MediaProjection): AudioRecord {
        val captureConfig = AudioPlaybackCaptureConfiguration.Builder(projection)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
            .addMatchingUsage(AudioAttributes.USAGE_GAME)
            .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
            .excludeUid(Process.myUid())
            .build()
        val format = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
            .setSampleRate(SINGEE_SAMPLE_RATE_HZ)
            .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
            .build()
        val minBuf = AudioRecord.getMinBufferSize(
            SINGEE_SAMPLE_RATE_HZ,
            AudioFormat.CHANNEL_IN_STEREO,
            AudioFormat.ENCODING_PCM_FLOAT,
        )
        val bufferBytes = max(minBuf * 2, 1024 * 2 * 4)
        val record = AudioRecord.Builder()
            .setAudioFormat(format)
            .setBufferSizeInBytes(bufferBytes)
            .setAudioPlaybackCaptureConfig(captureConfig)
            .build()
        check(record.state == AudioRecord.STATE_INITIALIZED) {
            record.release()
            "failed to initialize AudioPlaybackCapture AudioRecord"
        }
        return record
    }

    private fun buildFilePlaybackTrack(): AudioTrack {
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
        val bufferBytes = max(minBuf * 2, 1024 * 2 * 4)
        return AudioTrack.Builder()
            .setAudioAttributes(attrs)
            .setAudioFormat(format)
            .setBufferSizeInBytes(bufferBytes)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            .build()
    }

    private fun runMicLoop(record: AudioRecord, isRec: Boolean) {
        val block = FloatArray(1024)
        while (running.get()) {
            val read = record.read(block, 0, block.size, AudioRecord.READ_BLOCKING)
            if (read <= 0) continue
            val nowNs = System.nanoTime()
            if (isRec && recording.get()) {
                firstVocalNanos.compareAndSet(0L, nowNs)
                val copy = block.copyOf(read)
                if (writeQueue.offer(PcmWriteEvent.Vocal(copy))) {
                    vocalFramesCounter.addAndGet(read.toLong())
                } else {
                    droppedVocalSamplesCounter.addAndGet(read.toLong())
                }
            }
            val (peak, rms) = WavFloatIo.peakAndRms(block, read)
            _telemetry.update {
                it.copy(
                    vocalPeak = peak,
                    vocalRms = rms,
                    vocalClipped = peak >= 0.99f,
                    recordedVocalFrames = vocalFramesCounter.get(),
                    droppedVocalSamples = droppedVocalSamplesCounter.get(),
                )
            }
        }
    }

    private fun runPlaybackCaptureLoop(record: AudioRecord, isRec: Boolean) {
        val block = FloatArray(1024 * 2)
        while (running.get()) {
            val read = record.read(block, 0, block.size, AudioRecord.READ_BLOCKING)
            val even = read and -2
            if (even <= 0) continue
            val nowNs = System.nanoTime()
            if (isRec && recording.get()) {
                firstBgmNanos.compareAndSet(0L, nowNs)
                val copy = block.copyOf(even)
                if (writeQueue.offer(PcmWriteEvent.Bgm(copy))) {
                    bgmFramesCounter.addAndGet((even / 2).toLong())
                } else {
                    droppedBgmSamplesCounter.addAndGet(even.toLong())
                }
            }
            val (peak, rms) = WavFloatIo.peakAndRms(block, even)
            _telemetry.update {
                it.copy(
                    bgmPeak = peak,
                    bgmRms = rms,
                    recordedBgmFrames = bgmFramesCounter.get(),
                    droppedBgmSamples = droppedBgmSamplesCounter.get(),
                )
            }
        }
    }

    private fun runFilePlaybackLoop(track: AudioTrack, decoded: DecodedAccompaniment) {
        val stereo = decoded.stereo48k
        val totalFrames = decoded.frameCount
        val chunkFrames = 1024
        val playBuf = FloatArray(chunkFrames * 2)
        var frameCursor = 0

        while (running.get() && frameCursor < totalFrames) {
            val frames = min(chunkFrames, totalFrames - frameCursor)
            val samples = frames * 2
            val srcOffset = frameCursor * 2
            val gain = bgmPlaybackGain

            // Record pre-fader accompaniment cleanly while scaling playback output by bgmPlaybackGain.
            val rawChunk = FloatArray(samples)
            for (i in 0 until samples) {
                val s = stereo[srcOffset + i]
                rawChunk[i] = s
                playBuf[i] = WavFloatIo.softLimit(s * gain)
            }

            val nowNs = System.nanoTime()
            if (recording.get()) {
                firstBgmNanos.compareAndSet(0L, nowNs)
                if (writeQueue.offer(PcmWriteEvent.Bgm(rawChunk))) {
                    bgmFramesCounter.addAndGet(frames.toLong())
                } else {
                    droppedBgmSamplesCounter.addAndGet(samples.toLong())
                }
            }
            val (peak, rms) = WavFloatIo.peakAndRms(rawChunk, samples)
            _telemetry.update {
                it.copy(
                    bgmPeak = peak,
                    bgmRms = rms,
                    recordedBgmFrames = bgmFramesCounter.get(),
                    droppedBgmSamples = droppedBgmSamplesCounter.get(),
                )
            }

            track.write(playBuf, 0, samples, AudioTrack.WRITE_BLOCKING)
            frameCursor += frames
        }
    }

    private fun drainWriteQueue(recorder: TakeRecorder) {
        while (true) {
            val event = try {
                writeQueue.poll(200L, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                break
            }
            when (event) {
                null -> if (!running.get() && writeQueue.isEmpty()) break
                is PcmWriteEvent.Vocal -> {
                    if (!writerFailed.get()) {
                        try {
                            recorder.appendVocalPcmLeBytes(WavFloatIo.floatsToLeBytes(event.mono))
                        } catch (_: Throwable) {
                            writerFailed.set(true)
                            _telemetry.update { it.copy(writerError = true) }
                        }
                    }
                }
                is PcmWriteEvent.Bgm -> {
                    if (!writerFailed.get()) {
                        try {
                            recorder.appendBgmPcmLeBytes(WavFloatIo.floatsToLeBytes(event.interleavedStereo))
                        } catch (_: Throwable) {
                            writerFailed.set(true)
                            _telemetry.update { it.copy(writerError = true) }
                        }
                    }
                }
                PcmWriteEvent.Stop -> break
            }
        }
    }

    private fun computeInitialAlignmentOffsetMs(
        mode: AccompanimentMode,
        hadBgm: Boolean,
        firstVocalNanos: Long,
        firstBgmNanos: Long,
    ): Double {
        if (!hadBgm || mode == AccompanimentMode.EXTERNAL_MIX_VOCAL_ONLY) {
            return 0.0
        }
        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val framesPerBuf = audioManager.getProperty(AudioManager.PROPERTY_OUTPUT_FRAMES_PER_BUFFER)
            ?.toIntOrNull()
            ?.coerceIn(64, 4096)
            ?: 256
        val bufferLatencyMs = (framesPerBuf.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble()) * 1_000.0
        val estimatedInputMs = max(12.0, bufferLatencyMs * 2.0)
        val estimatedOutputMs = max(16.0, bufferLatencyMs * 2.5)
        val streamStartDeltaMs = if (firstVocalNanos > 0L && firstBgmNanos > 0L) {
            (firstVocalNanos - firstBgmNanos).toDouble() / 1_000_000.0
        } else {
            0.0
        }
        return computeAlignmentOffsetMs(
            AlignmentInputs(
                mode = mode,
                inputLatencyMs = estimatedInputMs,
                outputLatencyMs = estimatedOutputMs,
                tapToMixLatencyMs = 0.0,
                streamStartDeltaMs = streamStartDeltaMs,
            ),
        )
    }
}
