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

data class FcpeOnnxConfig(
    val windowFrames: Int = 1000,
    val melBins: Int = 128,
    val outBins: Int = 360,
    val inputTensorName: String = "mel",
    val outputTensorName: String = "pitch_probs",
) {
    companion object {
        val defaultV1 = FcpeOnnxConfig()

        fun loadOrDefault(file: File?): FcpeOnnxConfig {
            if (file == null || !file.isFile) return defaultV1
            return runCatching {
                val j = JSONObject(file.readText(Charsets.UTF_8))
                FcpeOnnxConfig(
                    windowFrames = j.optInt("windowFrames", 1000),
                    melBins = j.optInt("melBins", 128),
                    outBins = j.optInt("outBins", 360),
                    inputTensorName = j.optString("inputTensorName", "mel"),
                    outputTensorName = j.optString("outputTensorName", "pitch_probs"),
                )
            }.getOrDefault(defaultV1)
        }
    }
}

/**
 * Thin ONNX Runtime Android runner for `pitch-fcpe` (`[1, 1000, 128]` -> `[1, 1000, 360]`).
 */
object OnnxFcpeEngine {
    suspend fun predictProbsBytes(
        melF32Le: ByteArray,
        windowCount: Int,
        modelFile: File,
        configFile: File?,
        onProgress: (Float) -> Unit = {},
    ): ByteArray {
        val cfg = FcpeOnnxConfig.loadOrDefault(configFile)
        val winFrames = cfg.windowFrames
        val melBins = cfg.melBins
        val outBins = cfg.outBins

        require(winFrames > 0 && melBins > 0 && outBins > 0) {
            "FCPE config dimensions must be positive"
        }
        require(windowCount > 0) { "Window count must be positive" }
        val perWinIn = winFrames * melBins
        val perWinOut = winFrames * outBins
        require(melF32Le.size == windowCount * perWinIn * 4) {
            "Expected ${windowCount * perWinIn * 4} mel bytes, got ${melF32Le.size}"
        }

        val srcFloats = ByteBuffer.wrap(melF32Le)
            .order(ByteOrder.LITTLE_ENDIAN)
            .asFloatBuffer()
        val probsBytes = ByteArray(windowCount * perWinOut * 4)
        val probsOut = ByteBuffer.wrap(probsBytes)
            .order(ByteOrder.LITTLE_ENDIAN)
            .asFloatBuffer()

        val winBuf = FloatArray(perWinIn)
        val outBuf = FloatArray(perWinOut)
        val inShape = longArrayOf(1L, winFrames.toLong(), melBins.toLong())
        val env = OrtEnvironment.getEnvironment()

        OrtSession.SessionOptions().use { opts ->
            opts.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            opts.setIntraOpNumThreads(2)
            runCatching { opts.addXnnpack(emptyMap()) }

            env.createSession(modelFile.absolutePath, opts).use { session ->
                val outNames = setOf(cfg.outputTensorName)
                for (w in 0 until windowCount) {
                    coroutineContext.ensureActive()
                    onProgress(w.toFloat() / windowCount.toFloat())

                    srcFloats.position(w * perWinIn)
                    srcFloats.get(winBuf, 0, perWinIn)

                    val inTensor = OnnxTensor.createTensor(env, FloatBuffer.wrap(winBuf), inShape)
                    try {
                        session.run(mapOf(cfg.inputTensorName to inTensor), outNames).use { results ->
                            val oBuf = (results.get(cfg.outputTensorName).get() as OnnxTensor).floatBuffer
                            oBuf.rewind()
                            oBuf.get(outBuf, 0, perWinOut)
                            probsOut.put(outBuf)
                        }
                    } finally {
                        inTensor.close()
                    }
                }
            }
        }

        onProgress(1f)
        return probsBytes
    }
}
