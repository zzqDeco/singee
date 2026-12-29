// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.audio

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.SweepGradient
import android.graphics.Typeface
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.opengl.GLUtils
import android.view.Surface
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Hardware-accelerated 1080x1080 @ 30fps MP4 exporter that renders a spinning 33-1/3 RPM
 * vinyl turntable animation with a user-chosen album cover photo paired with the exported song audio.
 *
 * Uses EGL14 + GLES20 textured quads onto `MediaCodec.createInputSurface()` with exact synthetic
 * frame timestamps via `EGLExt.eglPresentationTimeANDROID`, muxed with 48 kHz stereo AAC.
 */
object AndroidVinylVideoExporter {
    private const val WIDTH = 1080
    private const val HEIGHT = 1080
    private const val FPS = 30
    private const val VIDEO_BITRATE = 6_000_000
    private const val AUDIO_BITRATE = 192_000
    private const val DISC_DIAMETER = 740
    private const val DISC_CENTER_Y_NDC = 0.06f // slightly above frame center to leave space for title
    private const val DEGREES_PER_SECOND = 200.0 // 33-1/3 RPM = 200 deg/s clockwise

    private data class EncodedPacket(
        val data: ByteArray,
        val presentationTimeUs: Long,
        val flags: Int,
    )

    suspend fun exportVinylVideo(
        context: Context,
        audioWavFile: File,
        coverUri: Uri?,
        title: String,
        outputMp4File: File,
        onProgress: (Float) -> Unit,
    ) {
        currentCoroutineContext().ensureActive()
        val decoded = WavFloatIo.readWav(audioWavFile)
            ?: throw IllegalArgumentException("Unable to read source WAV file")
        val stereo48k = WavFloatIo.resampleInterleaved(
            WavFloatIo.toInterleavedStereo(decoded.samples, decoded.channels),
            2,
            decoded.sampleRateHz,
            SINGEE_SAMPLE_RATE_HZ,
        )
        val totalAudioFrames = stereo48k.size / 2
        if (totalAudioFrames <= 0) {
            throw IllegalArgumentException("Source WAV has zero audio frames")
        }
        val durationSec = totalAudioFrames.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble()
        val totalVideoFrames = max(1, ceil(durationSec * FPS.toDouble()).toInt())

        onProgress(0.02f)

        // 1. Pre-encode AAC audio packets (48 kHz stereo 192 kbps) so MediaMuxer receives both
        //    formats cleanly with zero codec-interleaving deadlocks.
        val (audioFormat, audioPackets) = encodeAudioToAac(stereo48k, totalAudioFrames)
        currentCoroutineContext().ensureActive()
        onProgress(0.08f)

        // 2. Decode optional album cover & pre-render 3 static GPU textures.
        val coverBitmap = decodeSquareCoverBitmap(context, coverUri, 512)
        val bgBitmap = renderBackgroundBitmap(coverBitmap, title)
        val discBitmap = renderVinylDiscBitmap(coverBitmap)
        val overlayBitmap = renderStationaryOverlayBitmap()
        coverBitmap?.recycle()

        val parentDir = outputMp4File.parentFile ?: context.filesDir
        parentDir.mkdirs()
        val tempFile = File(parentDir, ".${outputMp4File.name}.${System.nanoTime()}.tmp.mp4")

        var videoCodec: MediaCodec? = null
        var inputSurface: Surface? = null
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        var glHelper: VinylGlRenderer? = null

        try {
            val videoFormat = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, WIDTH, HEIGHT).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, VIDEO_BITRATE)
                setInteger(MediaFormat.KEY_FRAME_RATE, FPS)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
            }

            val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            videoCodec = encoder
            encoder.configure(videoFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            val surface = encoder.createInputSurface()
            inputSurface = surface
            encoder.start()

            val renderer = VinylGlRenderer(surface, bgBitmap, discBitmap, overlayBitmap)
            glHelper = renderer

            val m = MediaMuxer(tempFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = m

            var videoTrackIndex = -1
            var audioTrackIndex = -1
            var audioFlushed = false
            val bufferInfo = MediaCodec.BufferInfo()

            fun flushAudioIfReady() {
                if (!muxerStarted || audioFlushed || audioTrackIndex < 0) return
                val aInfo = MediaCodec.BufferInfo()
                for (pkt in audioPackets) {
                    val buf = ByteBuffer.wrap(pkt.data)
                    aInfo.set(0, pkt.data.size, pkt.presentationTimeUs, pkt.flags)
                    m.writeSampleData(audioTrackIndex, buf, aInfo)
                }
                audioFlushed = true
            }

            fun drainVideoEncoder(endOfStream: Boolean) {
                if (endOfStream) {
                    encoder.signalEndOfInputStream()
                }
                while (true) {
                    val outIdx = encoder.dequeueOutputBuffer(bufferInfo, if (endOfStream) 10_000L else 0L)
                    when {
                        outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                            if (!endOfStream) break
                        }
                        outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            if (!muxerStarted) {
                                videoTrackIndex = m.addTrack(encoder.outputFormat)
                                audioTrackIndex = m.addTrack(audioFormat)
                                m.start()
                                muxerStarted = true
                                flushAudioIfReady()
                            }
                        }
                        outIdx >= 0 -> {
                            val encodedBuf = encoder.getOutputBuffer(outIdx)
                            if (encodedBuf != null && bufferInfo.size > 0 &&
                                (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0
                            ) {
                                if (!muxerStarted) {
                                    videoTrackIndex = m.addTrack(encoder.outputFormat)
                                    audioTrackIndex = m.addTrack(audioFormat)
                                    m.start()
                                    muxerStarted = true
                                    flushAudioIfReady()
                                }
                                encodedBuf.position(bufferInfo.offset)
                                encodedBuf.limit(bufferInfo.offset + bufferInfo.size)
                                m.writeSampleData(videoTrackIndex, encodedBuf, bufferInfo)
                            }
                            val isEos = (bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                            encoder.releaseOutputBuffer(outIdx, false)
                            if (isEos) break
                        }
                    }
                }
            }

            val progressStep = max(1, totalVideoFrames / 60)
            for (frameIdx in 0 until totalVideoFrames) {
                if (frameIdx % 10 == 0) {
                    currentCoroutineContext().ensureActive()
                }
                val timeSec = frameIdx.toDouble() / FPS.toDouble()
                val angleRad = Math.toRadians((timeSec * DEGREES_PER_SECOND) % 360.0).toFloat()
                val ptsNs = (frameIdx.toLong() * 1_000_000_000L) / FPS.toLong()
                renderer.drawFrame(angleRad, ptsNs)
                drainVideoEncoder(endOfStream = false)

                if (frameIdx % progressStep == 0 || frameIdx == totalVideoFrames - 1) {
                    val frac = (frameIdx + 1).toFloat() / totalVideoFrames.toFloat()
                    onProgress((0.10f + frac * 0.86f).coerceIn(0.10f, 0.96f))
                }
            }

            drainVideoEncoder(endOfStream = true)
            if (!audioFlushed) {
                flushAudioIfReady()
            }

            if (muxerStarted) {
                m.stop()
                muxerStarted = false
            }
            m.release()
            muxer = null

            if (outputMp4File.exists()) {
                outputMp4File.delete()
            }
            if (!tempFile.renameTo(outputMp4File)) {
                tempFile.copyTo(outputMp4File, overwrite = true)
                tempFile.delete()
            }
            onProgress(1.0f)
        } catch (e: CancellationException) {
            tempFile.delete()
            throw e
        } catch (t: Throwable) {
            tempFile.delete()
            throw t
        } finally {
            runCatching { glHelper?.release() }
            runCatching { videoCodec?.stop() }
            runCatching { videoCodec?.release() }
            runCatching { inputSurface?.release() }
            if (muxer != null) {
                if (muxerStarted) runCatching { muxer.stop() }
                runCatching { muxer.release() }
            }
            bgBitmap.recycle()
            discBitmap.recycle()
            overlayBitmap.recycle()
        }
    }

    private suspend fun encodeAudioToAac(
        stereo48k: FloatArray,
        totalFrames: Int,
    ): Pair<MediaFormat, List<EncodedPacket>> {
        val format = MediaFormat.createAudioFormat(
            MediaFormat.MIMETYPE_AUDIO_AAC,
            SINGEE_SAMPLE_RATE_HZ,
            2,
        ).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, AUDIO_BITRATE)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16_384)
        }

        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        val packets = ArrayList<EncodedPacket>(totalFrames / 1024 + 8)
        var outputFormat: MediaFormat? = null

        try {
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec.start()

            val info = MediaCodec.BufferInfo()
            var frameCursor = 0
            var inputDone = false
            var outputDone = false

            while (!outputDone) {
                if (frameCursor % 48_000 == 0) {
                    currentCoroutineContext().ensureActive()
                }
                if (!inputDone) {
                    val inIdx = codec.dequeueInputBuffer(10_000L)
                    if (inIdx >= 0) {
                        val inBuf = codec.getInputBuffer(inIdx)!!
                        inBuf.clear()
                        if (frameCursor >= totalFrames) {
                            val ptsUs = (frameCursor.toLong() * 1_000_000L) / SINGEE_SAMPLE_RATE_HZ.toLong()
                            codec.queueInputBuffer(inIdx, 0, 0, ptsUs, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            val maxFrames = inBuf.capacity() / 4 // 2 ch * 2 bytes (PCM16)
                            val chunkFrames = min(maxFrames, totalFrames - frameCursor)
                            val ptsUs = (frameCursor.toLong() * 1_000_000L) / SINGEE_SAMPLE_RATE_HZ.toLong()
                            inBuf.order(ByteOrder.LITTLE_ENDIAN)
                            val startSample = frameCursor * 2
                            val endSample = startSample + chunkFrames * 2
                            for (i in startSample until endSample) {
                                val s = stereo48k[i].coerceIn(-1f, 1f)
                                val pcm16 = (s * 32767f).roundToInt().coerceIn(-32768, 32767).toShort()
                                inBuf.putShort(pcm16)
                            }
                            codec.queueInputBuffer(inIdx, 0, chunkFrames * 4, ptsUs, 0)
                            frameCursor += chunkFrames
                        }
                    }
                }

                while (true) {
                    val outIdx = codec.dequeueOutputBuffer(info, 5_000L)
                    when {
                        outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> break
                        outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            outputFormat = codec.outputFormat
                        }
                        outIdx >= 0 -> {
                            val outBuf = codec.getOutputBuffer(outIdx)
                            if (outBuf != null && info.size > 0 &&
                                (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0
                            ) {
                                outBuf.position(info.offset)
                                outBuf.limit(info.offset + info.size)
                                val copy = ByteArray(info.size)
                                outBuf.get(copy)
                                packets.add(EncodedPacket(copy, info.presentationTimeUs, info.flags))
                            }
                            val isEos = (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                            codec.releaseOutputBuffer(outIdx, false)
                            if (isEos) {
                                outputDone = true
                                break
                            }
                        }
                    }
                }
            }
        } finally {
            runCatching { codec.stop() }
            runCatching { codec.release() }
        }

        val resolvedFormat = outputFormat ?: throw IllegalStateException("AAC encoder did not emit output format")
        return resolvedFormat to packets
    }

    private fun decodeSquareCoverBitmap(context: Context, uri: Uri?, targetSize: Int): Bitmap? {
        if (uri == null) return null
        return runCatching {
            val source = ImageDecoder.createSource(context.contentResolver, uri)
            val decoded = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                decoder.isMutableRequired = false
                val w = info.size.width
                val h = info.size.height
                val minDim = min(w, h)
                if (minDim > targetSize * 2) {
                    val scale = (targetSize * 2).toFloat() / minDim.toFloat()
                    decoder.setTargetSize(max(1, (w * scale).roundToInt()), max(1, (h * scale).roundToInt()))
                }
            }
            val side = min(decoded.width, decoded.height)
            val left = (decoded.width - side) / 2
            val top = (decoded.height - side) / 2
            val cropped = Bitmap.createBitmap(decoded, left, top, side, side)
            if (cropped !== decoded) decoded.recycle()
            val scaled = Bitmap.createScaledBitmap(cropped, targetSize, targetSize, true)
            if (scaled !== cropped) cropped.recycle()
            scaled
        }.getOrNull()
    }

    private fun renderBackgroundBitmap(cover: Bitmap?, title: String): Bitmap {
        val bmp = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)

        if (cover != null) {
            // Fast box-filtered soft blur via tiny intermediate bitmap + filtered upscale
            val tiny = Bitmap.createScaledBitmap(cover, 36, 36, true)
            val blurred = Bitmap.createScaledBitmap(tiny, WIDTH, HEIGHT, true)
            tiny.recycle()
            canvas.drawBitmap(blurred, 0f, 0f, Paint(Paint.FILTER_BITMAP_FLAG))
            blurred.recycle()
            canvas.drawColor(Color.argb(132, 10, 10, 16))
        } else {
            val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                shader = LinearGradient(
                    0f,
                    0f,
                    WIDTH.toFloat(),
                    HEIGHT.toFloat(),
                    intArrayOf(
                        Color.rgb(38, 18, 32),
                        Color.rgb(18, 18, 28),
                        Color.rgb(10, 12, 20),
                    ),
                    floatArrayOf(0f, 0.55f, 1f),
                    Shader.TileMode.CLAMP,
                )
            }
            canvas.drawRect(0f, 0f, WIDTH.toFloat(), HEIGHT.toFloat(), bgPaint)
        }

        // Radial vignette
        val vignettePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = RadialGradient(
                WIDTH * 0.5f,
                HEIGHT * 0.47f,
                WIDTH * 0.68f,
                intArrayOf(Color.TRANSPARENT, Color.argb(150, 0, 0, 0)),
                floatArrayOf(0.35f, 1.0f),
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawRect(0f, 0f, WIDTH.toFloat(), HEIGHT.toFloat(), vignettePaint)

        // Soft drop shadow behind turntable disc
        val discCenterY = HEIGHT * (0.5f - DISC_CENTER_Y_NDC * 0.5f)
        val shadowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = RadialGradient(
                WIDTH * 0.5f,
                discCenterY + 18f,
                DISC_DIAMETER * 0.54f,
                intArrayOf(Color.argb(165, 0, 0, 0), Color.argb(95, 0, 0, 0), Color.TRANSPARENT),
                floatArrayOf(0.65f, 0.88f, 1.0f),
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawCircle(WIDTH * 0.5f, discCenterY + 18f, DISC_DIAMETER * 0.54f, shadowPaint)

        // Song title caption at bottom
        val cleanTitle = title.trim()
        if (cleanTitle.isNotEmpty()) {
            val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.argb(240, 255, 255, 255)
                textSize = 46f
                textAlign = Paint.Align.CENTER
                typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
                setShadowLayer(12f, 0f, 3f, Color.argb(170, 0, 0, 0))
            }
            val display = if (cleanTitle.length > 28) cleanTitle.take(27) + "…" else cleanTitle
            canvas.drawText(display, WIDTH * 0.5f, HEIGHT - 76f, textPaint)
        }

        return bmp
    }

    private fun renderVinylDiscBitmap(cover: Bitmap?): Bitmap {
        val bmp = Bitmap.createBitmap(DISC_DIAMETER, DISC_DIAMETER, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val cx = DISC_DIAMETER * 0.5f
        val cy = DISC_DIAMETER * 0.5f
        val radius = DISC_DIAMETER * 0.495f

        // Base vinyl LP body
        val vinylPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = RadialGradient(
                cx,
                cy,
                radius,
                intArrayOf(
                    Color.rgb(36, 36, 42),
                    Color.rgb(18, 18, 22),
                    Color.rgb(12, 12, 15),
                    Color.rgb(26, 26, 32),
                ),
                floatArrayOf(0.25f, 0.55f, 0.90f, 1.0f),
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawCircle(cx, cy, radius, vinylPaint)

        // Subtle concentric micro-grooves
        val groovePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 1.6f
        }
        for (i in 0 until 26) {
            val r = radius * (0.55f + (i / 26f) * 0.42f)
            groovePaint.color = Color.argb(if (i % 3 == 0) 24 else 11, 255, 255, 255)
            canvas.drawCircle(cx, cy, r, groovePaint)
        }

        // Outer beveled rim highlight
        val rimPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 3f
            color = Color.argb(54, 255, 255, 255)
        }
        canvas.drawCircle(cx, cy, radius - 1.5f, rimPaint)

        // Circular center album cover art
        val coverRadius = radius * 0.50f
        if (cover != null) {
            val coverDiameter = (coverRadius * 2f).roundToInt()
            val scaledCover = Bitmap.createScaledBitmap(cover, coverDiameter, coverDiameter, true)
            val shader = BitmapShader(scaledCover, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
            val matrix = Matrix().apply {
                setTranslate(cx - coverRadius, cy - coverRadius)
            }
            shader.setLocalMatrix(matrix)
            val artPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
                this.shader = shader
            }
            canvas.drawCircle(cx, cy, coverRadius, artPaint)
            scaledCover.recycle()
        } else {
            val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                shader = LinearGradient(
                    cx - coverRadius,
                    cy - coverRadius,
                    cx + coverRadius,
                    cy + coverRadius,
                    Color.rgb(235, 62, 108),
                    Color.rgb(112, 24, 72),
                    Shader.TileMode.CLAMP,
                )
            }
            canvas.drawCircle(cx, cy, coverRadius, labelPaint)

            val brandPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.argb(235, 255, 255, 255)
                textSize = 44f
                textAlign = Paint.Align.CENTER
                typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
            }
            canvas.drawText("SINGEE", cx, cy - 48f, brandPaint)

            val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE
                strokeWidth = 3f
                color = Color.argb(90, 255, 255, 255)
            }
            canvas.drawCircle(cx, cy, coverRadius * 0.82f, ringPaint)
        }

        // Crisp dark ring around album art + center spindle hole
        val artBorder = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 4f
            color = Color.argb(145, 0, 0, 0)
        }
        canvas.drawCircle(cx, cy, coverRadius, artBorder)

        val spindleR = radius * 0.078f
        val spindleFill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(30, 30, 36) }
        val spindleRing = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 3.5f
            color = Color.argb(120, 255, 255, 255)
        }
        canvas.drawCircle(cx, cy, spindleR, spindleFill)
        canvas.drawCircle(cx, cy, spindleR, spindleRing)

        return bmp
    }

    private fun renderStationaryOverlayBitmap(): Bitmap {
        val bmp = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val cx = WIDTH * 0.5f
        val discCenterY = HEIGHT * (0.5f - DISC_CENTER_Y_NDC * 0.5f)
        val discRadius = DISC_DIAMETER * 0.495f

        // Stationary anisotropic diagonal specular sheen across the spinning vinyl grooves
        val sheenPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = SweepGradient(
                cx,
                discCenterY,
                intArrayOf(
                    Color.TRANSPARENT,
                    Color.argb(42, 255, 255, 255),
                    Color.TRANSPARENT,
                    Color.TRANSPARENT,
                    Color.argb(32, 255, 255, 255),
                    Color.TRANSPARENT,
                    Color.TRANSPARENT,
                ),
                floatArrayOf(0f, 0.11f, 0.24f, 0.50f, 0.62f, 0.76f, 1f),
            )
        }
        canvas.save()
        val ringPath = Path().apply {
            addCircle(cx, discCenterY, discRadius, Path.Direction.CW)
            addCircle(cx, discCenterY, discRadius * 0.51f, Path.Direction.CCW)
            fillType = Path.FillType.EVEN_ODD
        }
        canvas.clipPath(ringPath)
        canvas.drawCircle(cx, discCenterY, discRadius, sheenPaint)
        canvas.restore()

        // Stationary turntable tonearm on top-right
        val pivotX = WIDTH * 0.855f
        val pivotY = HEIGHT * 0.150f
        val elbowX = WIDTH * 0.805f
        val elbowY = HEIGHT * 0.425f
        val headX = WIDTH * 0.715f
        val headY = HEIGHT * 0.495f

        val armPath = Path().apply {
            moveTo(pivotX, pivotY)
            lineTo(elbowX, elbowY)
            lineTo(headX, headY)
        }
        val armShadow = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
            strokeWidth = 24f
            color = Color.argb(110, 0, 0, 0)
        }
        val armMetal = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
            strokeWidth = 15f
            color = Color.rgb(220, 224, 232)
        }
        canvas.drawPath(armPath, armShadow)
        canvas.drawPath(armPath, armMetal)

        // Headshell stylus cartridge
        val headRect = RectF(headX - 24f, headY - 16f, headX + 24f, headY + 16f)
        canvas.save()
        canvas.rotate(-36f, headX, headY)
        canvas.drawRoundRect(
            headRect,
            8f,
            8f,
            Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(44, 46, 54) },
        )
        canvas.restore()

        // Tonearm pivot base
        canvas.drawCircle(
            pivotX,
            pivotY,
            56f,
            Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(52, 54, 62) },
        )
        canvas.drawCircle(
            pivotX,
            pivotY,
            56f,
            Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE
                strokeWidth = 3f
                color = Color.argb(100, 255, 255, 255)
            },
        )
        canvas.drawCircle(
            pivotX,
            pivotY,
            24f,
            Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(195, 200, 210) },
        )

        return bmp
    }

    private class VinylGlRenderer(
        surface: Surface,
        bgBitmap: Bitmap,
        discBitmap: Bitmap,
        overlayBitmap: Bitmap,
    ) {
        private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
        private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
        private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
        private var programId = 0
        private var texIds = IntArray(3)
        private var aPosLoc = 0
        private var aTexLoc = 0
        private var uScaleLoc = 0
        private var uOffsetLoc = 0
        private var uCosSinLoc = 0
        private var uTexLoc = 0

        private val quadBuffer: FloatBuffer = ByteBuffer
            .allocateDirect(4 * 4 * 4)
            .order(ByteOrder.nativeOrder())
            .asFloatBuffer()
            .apply {
                // x, y, u, v (triangle strip: TL, TR, BL, BR)
                put(
                    floatArrayOf(
                        -1f, 1f, 0f, 0f,
                        1f, 1f, 1f, 0f,
                        -1f, -1f, 0f, 1f,
                        1f, -1f, 1f, 1f,
                    ),
                )
                position(0)
            }

        init {
            eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
            val version = IntArray(2)
            check(EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) { "eglInitialize failed" }

            val attribList = intArrayOf(
                EGL14.EGL_RED_SIZE, 8,
                EGL14.EGL_GREEN_SIZE, 8,
                EGL14.EGL_BLUE_SIZE, 8,
                EGL14.EGL_ALPHA_SIZE, 8,
                EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
                0x3142, 1, // EGL_RECORDABLE_ANDROID
                EGL14.EGL_NONE,
            )
            val configs = arrayOfNulls<EGLConfig>(1)
            val numConfigs = IntArray(1)
            check(EGL14.eglChooseConfig(eglDisplay, attribList, 0, configs, 0, 1, numConfigs, 0)) {
                "eglChooseConfig failed"
            }

            val ctxAttribs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
            eglContext = EGL14.eglCreateContext(eglDisplay, configs[0], EGL14.EGL_NO_CONTEXT, ctxAttribs, 0)
            check(eglContext != EGL14.EGL_NO_CONTEXT) { "eglCreateContext failed" }

            val surfAttribs = intArrayOf(EGL14.EGL_NONE)
            eglSurface = EGL14.eglCreateWindowSurface(eglDisplay, configs[0], surface, surfAttribs, 0)
            check(eglSurface != EGL14.EGL_NO_SURFACE) { "eglCreateWindowSurface failed" }

            check(EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)) {
                "eglMakeCurrent failed"
            }

            val vs = compileShader(GLES20.GL_VERTEX_SHADER, VERTEX_SHADER)
            val fs = compileShader(GLES20.GL_FRAGMENT_SHADER, FRAGMENT_SHADER)
            programId = GLES20.glCreateProgram()
            GLES20.glAttachShader(programId, vs)
            GLES20.glAttachShader(programId, fs)
            GLES20.glLinkProgram(programId)
            GLES20.glDeleteShader(vs)
            GLES20.glDeleteShader(fs)

            aPosLoc = GLES20.glGetAttribLocation(programId, "aPos")
            aTexLoc = GLES20.glGetAttribLocation(programId, "aTex")
            uScaleLoc = GLES20.glGetUniformLocation(programId, "uScale")
            uOffsetLoc = GLES20.glGetUniformLocation(programId, "uOffset")
            uCosSinLoc = GLES20.glGetUniformLocation(programId, "uCosSin")
            uTexLoc = GLES20.glGetUniformLocation(programId, "uTex")

            GLES20.glGenTextures(3, texIds, 0)
            uploadBitmapTexture(texIds[0], bgBitmap)
            uploadBitmapTexture(texIds[1], discBitmap)
            uploadBitmapTexture(texIds[2], overlayBitmap)

            GLES20.glViewport(0, 0, WIDTH, HEIGHT)
            GLES20.glEnable(GLES20.GL_BLEND)
            // Android Bitmap uploads via GLUtils.texImage2D use premultiplied alpha
            GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE_MINUS_SRC_ALPHA)
        }

        fun drawFrame(angleRad: Float, presentationTimeNs: Long) {
            GLES20.glClearColor(0f, 0f, 0f, 1f)
            GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
            GLES20.glUseProgram(programId)

            quadBuffer.position(0)
            GLES20.glEnableVertexAttribArray(aPosLoc)
            GLES20.glVertexAttribPointer(aPosLoc, 2, GLES20.GL_FLOAT, false, 16, quadBuffer)
            quadBuffer.position(2)
            GLES20.glEnableVertexAttribArray(aTexLoc)
            GLES20.glVertexAttribPointer(aTexLoc, 2, GLES20.GL_FLOAT, false, 16, quadBuffer)

            // 1. Static full-frame blurred backdrop + title
            drawQuad(texIds[0], scale = 1f, offsetX = 0f, offsetY = 0f, cosA = 1f, sinA = 0f)

            // 2. Clockwise-spinning vinyl LP disc + circular album cover
            val discScale = DISC_DIAMETER.toFloat() / WIDTH.toFloat()
            drawQuad(
                texIds[1],
                scale = discScale,
                offsetX = 0f,
                offsetY = DISC_CENTER_Y_NDC,
                cosA = cos(angleRad),
                sinA = sin(angleRad),
            )

            // 3. Stationary diagonal specular sheen + turntable tonearm
            drawQuad(texIds[2], scale = 1f, offsetX = 0f, offsetY = 0f, cosA = 1f, sinA = 0f)

            EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, presentationTimeNs)
            EGL14.eglSwapBuffers(eglDisplay, eglSurface)
        }

        private fun drawQuad(
            texId: Int,
            scale: Float,
            offsetX: Float,
            offsetY: Float,
            cosA: Float,
            sinA: Float,
        ) {
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texId)
            GLES20.glUniform1i(uTexLoc, 0)
            GLES20.glUniform1f(uScaleLoc, scale)
            GLES20.glUniform2f(uOffsetLoc, offsetX, offsetY)
            GLES20.glUniform2f(uCosSinLoc, cosA, sinA)
            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        }

        private fun uploadBitmapTexture(texId: Int, bitmap: Bitmap) {
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texId)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
            GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bitmap, 0)
        }

        private fun compileShader(type: Int, src: String): Int {
            val id = GLES20.glCreateShader(type)
            GLES20.glShaderSource(id, src)
            GLES20.glCompileShader(id)
            return id
        }

        fun release() {
            if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
                EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)
                GLES20.glDeleteTextures(3, texIds, 0)
                if (programId != 0) {
                    GLES20.glDeleteProgram(programId)
                    programId = 0
                }
                EGL14.eglMakeCurrent(
                    eglDisplay,
                    EGL14.EGL_NO_SURFACE,
                    EGL14.EGL_NO_SURFACE,
                    EGL14.EGL_NO_CONTEXT,
                )
                if (eglSurface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(eglDisplay, eglSurface)
                if (eglContext != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(eglDisplay, eglContext)
                EGL14.eglTerminate(eglDisplay)
            }
            eglDisplay = EGL14.EGL_NO_DISPLAY
            eglContext = EGL14.EGL_NO_CONTEXT
            eglSurface = EGL14.EGL_NO_SURFACE
        }

        companion object {
            private const val VERTEX_SHADER = """
                attribute vec2 aPos;
                attribute vec2 aTex;
                uniform float uScale;
                uniform vec2 uOffset;
                uniform vec2 uCosSin;
                varying vec2 vTex;
                void main() {
                    vec2 scaled = aPos * uScale;
                    vec2 rotated = vec2(
                        scaled.x * uCosSin.x + scaled.y * uCosSin.y,
                        -scaled.x * uCosSin.y + scaled.y * uCosSin.x
                    );
                    gl_Position = vec4(rotated + uOffset, 0.0, 1.0);
                    vTex = aTex;
                }
            """

            private const val FRAGMENT_SHADER = """
                precision mediump float;
                uniform sampler2D uTex;
                varying vec2 vTex;
                void main() {
                    gl_FragColor = texture2D(uTex, vTex);
                }
            """
        }
    }
}
