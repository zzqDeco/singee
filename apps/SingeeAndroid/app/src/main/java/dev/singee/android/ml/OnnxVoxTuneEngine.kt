// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ml

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import kotlinx.coroutines.ensureActive
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.coroutines.coroutineContext

data class VoxTuneOnnxConfig(
    val windowFrames: Int = 1000,
    val overlapFrames: Int = (windowFrames / 5).coerceAtLeast(1),
    val featureDim: Int = 36,
    val controlsDim: Int = 4,
    val featuresInputName: String = "features",
    val controlsInputName: String = "controls",
    val deltaOutputName: String = "delta_cents",
    val boundaryOutputName: String = "note_boundary_probs",
    val centerDeltaOutputName: String = "note_center_delta_cents",
) {
    companion object {
        val defaultV1 = VoxTuneOnnxConfig()

        fun loadOrDefault(file: File?): VoxTuneOnnxConfig {
            if (file == null || !file.isFile) return defaultV1
            return runCatching {
                val j = JSONObject(file.readText(Charsets.UTF_8))
                val audio = j.optJSONObject("audio")
                val features = j.optJSONObject("features")
                val winFrames = if (j.has("windowFrames")) {
                    j.optInt("windowFrames", 1000)
                } else {
                    audio?.optInt("windowFrames", 1000) ?: 1000
                }
                val defaultOverlap = (winFrames / 5).coerceAtLeast(1)
                val ovFrames = if (j.has("overlapFrames")) {
                    j.optInt("overlapFrames", defaultOverlap)
                } else {
                    audio?.optInt("overlapFrames", defaultOverlap) ?: defaultOverlap
                }
                VoxTuneOnnxConfig(
                    windowFrames = winFrames,
                    overlapFrames = ovFrames,
                    featureDim = if (j.has("featureDim")) {
                        j.optInt("featureDim", 36)
                    } else {
                        features?.optInt("dim", 36) ?: 36
                    },
                    controlsDim = if (j.has("controlsDim")) {
                        j.optInt("controlsDim", 4)
                    } else {
                        features?.optInt("controlsDim", 4) ?: 4
                    },
                    featuresInputName = j.optString("featuresInputName", "features"),
                    controlsInputName = j.optString("controlsInputName", "controls"),
                    deltaOutputName = j.optString("deltaOutputName", "delta_cents"),
                    boundaryOutputName = j.optString("boundaryOutputName", "note_boundary_probs"),
                    centerDeltaOutputName = j.optString("centerDeltaOutputName", "note_center_delta_cents"),
                )
            }.getOrDefault(defaultV1)
        }
    }
}

data class VoxTuneOnnxPredictedBytes(
    val windowCount: Int,
    val deltaCentsF32Le: ByteArray,
    val noteBoundaryProbsF32Le: ByteArray,
    val noteCenterDeltaCentsF32Le: ByteArray,
)

/**
 * Thin ONNX Runtime Android runner for `pitch-voxtune` (`VoxTune v1.1 / v1.2 / v2.0`):
 * `([1, T_win, D], [1, 4])` -> `([1, T_win], [1, T_win], [1, T_win])`.
 */
object OnnxVoxTuneEngine {
    suspend fun predictPitchBytes(
        featuresF32Le: ByteArray,
        controlsF32Le: ByteArray,
        windowCount: Int,
        modelFile: File,
        configFile: File?,
        onProgress: (Float) -> Unit = {},
    ): VoxTuneOnnxPredictedBytes {
        val cfg = VoxTuneOnnxConfig.loadOrDefault(configFile)
        val winFrames = cfg.windowFrames
        val featureDim = cfg.featureDim
        val controlsDim = cfg.controlsDim

        require(winFrames > 0 && featureDim > 0 && controlsDim > 0) {
            "VoxTune config dimensions must be positive"
        }
        require(windowCount > 0) { "Window count must be positive" }
        val perWinIn = winFrames * featureDim
        require(featuresF32Le.size == windowCount * perWinIn * 4) {
            "Expected ${windowCount * perWinIn * 4} feature bytes, got ${featuresF32Le.size}"
        }
        require(controlsF32Le.size == controlsDim * 4) {
            "Expected ${controlsDim * 4} controls bytes, got ${controlsF32Le.size}"
        }

        val srcFloats = ByteBuffer.wrap(featuresF32Le)
            .order(ByteOrder.LITTLE_ENDIAN)
            .asFloatBuffer()
        val controlsFloats = FloatArray(controlsDim)
        ByteBuffer.wrap(controlsF32Le)
            .order(ByteOrder.LITTLE_ENDIAN)
            .asFloatBuffer()
            .get(controlsFloats, 0, controlsDim)

        val outBytesTotal = windowCount * winFrames * 4
        val deltaBytes = ByteArray(outBytesTotal)
        val boundaryBytes = ByteArray(outBytesTotal)
        val centerBytes = ByteArray(outBytesTotal)

        val deltaOut = ByteBuffer.wrap(deltaBytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        val boundaryOut = ByteBuffer.wrap(boundaryBytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        val centerOut = ByteBuffer.wrap(centerBytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()

        val winBuf = FloatArray(perWinIn)
        val deltaBuf = FloatArray(winFrames)
        val boundaryBuf = FloatArray(winFrames)
        val centerBuf = FloatArray(winFrames)
        val featShape = longArrayOf(1L, winFrames.toLong(), featureDim.toLong())
        val ctrlShape = longArrayOf(1L, controlsDim.toLong())
        val env = OrtEnvironment.getEnvironment()

        OrtSession.SessionOptions().use { opts ->
            opts.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            opts.setIntraOpNumThreads(2)
            runCatching { opts.addXnnpack(emptyMap()) }

            env.createSession(modelFile.absolutePath, opts).use { session ->
                val outNames = setOf(
                    cfg.deltaOutputName,
                    cfg.boundaryOutputName,
                    cfg.centerDeltaOutputName,
                )
                val ctrlTensor = OnnxTensor.createTensor(env, FloatBuffer.wrap(controlsFloats), ctrlShape)
                try {
                    for (w in 0 until windowCount) {
                        coroutineContext.ensureActive()
                        onProgress(w.toFloat() / windowCount.toFloat())

                        srcFloats.position(w * perWinIn)
                        srcFloats.get(winBuf, 0, perWinIn)

                        val featTensor = OnnxTensor.createTensor(env, FloatBuffer.wrap(winBuf), featShape)
                        try {
                            val inputs = mapOf(
                                cfg.featuresInputName to featTensor,
                                cfg.controlsInputName to ctrlTensor,
                            )
                            session.run(inputs, outNames).use { results ->
                                val dBuf = (results.get(cfg.deltaOutputName).get() as OnnxTensor).floatBuffer
                                dBuf.rewind()
                                dBuf.get(deltaBuf, 0, winFrames)
                                deltaOut.put(deltaBuf)

                                val bBuf = (results.get(cfg.boundaryOutputName).get() as OnnxTensor).floatBuffer
                                bBuf.rewind()
                                bBuf.get(boundaryBuf, 0, winFrames)
                                boundaryOut.put(boundaryBuf)

                                val cBuf = (results.get(cfg.centerDeltaOutputName).get() as OnnxTensor).floatBuffer
                                cBuf.rewind()
                                cBuf.get(centerBuf, 0, winFrames)
                                centerOut.put(centerBuf)
                            }
                        } finally {
                            featTensor.close()
                        }
                    }
                } finally {
                    ctrlTensor.close()
                }
            }
        }

        onProgress(1f)
        return VoxTuneOnnxPredictedBytes(
            windowCount = windowCount,
            deltaCentsF32Le = deltaBytes,
            noteBoundaryProbsF32Le = boundaryBytes,
            noteCenterDeltaCentsF32Le = centerBytes,
        )
    }
}
