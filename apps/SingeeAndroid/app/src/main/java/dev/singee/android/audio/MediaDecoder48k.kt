// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.audio

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import java.nio.ByteOrder
import kotlin.math.max

data class DecodedAccompaniment(
    val stereo48k: FloatArray,
    val frameCount: Int,
    val durationSeconds: Double,
)

/**
 * Decodes an imported audio or video file URI into 48 kHz interleaved stereo Float32 PCM
 * using Android's native `MediaExtractor` + `MediaCodec`.
 */
internal object MediaDecoder48k {
    private const val TIMEOUT_US = 10_000L

    fun decodeToStereo48k(context: Context, uri: Uri): DecodedAccompaniment {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(context, uri, null)
            var audioTrackIndex = -1
            var inputFormat: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val fmt = extractor.getTrackFormat(i)
                val mime = fmt.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    audioTrackIndex = i
                    inputFormat = fmt
                    break
                }
            }
            val trackFormat = inputFormat ?: throw IllegalArgumentException("no audio track found")
            val mime = trackFormat.getString(MediaFormat.KEY_MIME)
                ?: throw IllegalArgumentException("missing audio mime type")
            extractor.selectTrack(audioTrackIndex)

            var sampleRate = trackFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = trackFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var pcmEncoding = android.media.AudioFormat.ENCODING_PCM_16BIT

            val codec = MediaCodec.createDecoderByType(mime)
            try {
                codec.configure(trackFormat, null, null, 0)
                codec.start()

                val bufferInfo = MediaCodec.BufferInfo()
                var sawInputEos = false
                var sawOutputEos = false
                var capacity = max(sampleRate * max(channels, 1) * 10, 65_536)
                var pcmSamples = FloatArray(capacity)
                var sampleCount = 0

                while (!sawOutputEos) {
                    if (!sawInputEos) {
                        val inIndex = codec.dequeueInputBuffer(TIMEOUT_US)
                        if (inIndex >= 0) {
                            val inBuffer = codec.getInputBuffer(inIndex)
                            if (inBuffer != null) {
                                val readSize = extractor.readSampleData(inBuffer, 0)
                                if (readSize < 0) {
                                    codec.queueInputBuffer(
                                        inIndex,
                                        0,
                                        0,
                                        0L,
                                        MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                                    )
                                    sawInputEos = true
                                } else {
                                    codec.queueInputBuffer(
                                        inIndex,
                                        0,
                                        readSize,
                                        extractor.sampleTime,
                                        0,
                                    )
                                    extractor.advance()
                                }
                            }
                        }
                    }

                    val outIndex = codec.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                    when {
                        outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val outFmt = codec.outputFormat
                            if (outFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                                sampleRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            }
                            if (outFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                                channels = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            }
                            if (outFmt.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                                pcmEncoding = outFmt.getInteger(MediaFormat.KEY_PCM_ENCODING)
                            }
                        }

                        outIndex >= 0 -> {
                            val outBuf = codec.getOutputBuffer(outIndex)
                            if (outBuf != null && bufferInfo.size > 0) {
                                outBuf.position(bufferInfo.offset)
                                outBuf.limit(bufferInfo.offset + bufferInfo.size)
                                val slice = outBuf.slice().order(ByteOrder.LITTLE_ENDIAN)
                                val incomingCount = if (pcmEncoding == android.media.AudioFormat.ENCODING_PCM_FLOAT) {
                                    bufferInfo.size / 4
                                } else {
                                    bufferInfo.size / 2
                                }
                                if (sampleCount + incomingCount > pcmSamples.size) {
                                    capacity = max(pcmSamples.size * 2, sampleCount + incomingCount + 65_536)
                                    pcmSamples = pcmSamples.copyOf(capacity)
                                }
                                if (pcmEncoding == android.media.AudioFormat.ENCODING_PCM_FLOAT) {
                                    for (i in 0 until incomingCount) {
                                        val v = slice.float
                                        pcmSamples[sampleCount++] = if (v.isFinite()) v else 0f
                                    }
                                } else {
                                    for (i in 0 until incomingCount) {
                                        pcmSamples[sampleCount++] = slice.short.toFloat() / 32_768f
                                    }
                                }
                            }
                            codec.releaseOutputBuffer(outIndex, false)
                            if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                                sawOutputEos = true
                            }
                        }
                    }
                }

                val trimmed = pcmSamples.copyOf(sampleCount)
                val stereo = WavFloatIo.toInterleavedStereo(trimmed, max(channels, 1))
                val resampled = WavFloatIo.resampleInterleaved(stereo, 2, sampleRate, SINGEE_SAMPLE_RATE_HZ)
                val frames = resampled.size / 2
                if (frames <= 0) {
                    throw IllegalStateException("decoded audio track is empty")
                }
                return DecodedAccompaniment(
                    stereo48k = resampled,
                    frameCount = frames,
                    durationSeconds = frames.toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble(),
                )
            } finally {
                runCatching { codec.stop() }
                runCatching { codec.release() }
            }
        } finally {
            runCatching { extractor.release() }
        }
    }
}
