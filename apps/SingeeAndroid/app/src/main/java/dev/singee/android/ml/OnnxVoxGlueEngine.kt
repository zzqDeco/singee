// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ml

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import kotlinx.coroutines.ensureActive
import org.json.JSONObject
import uniffi.singee_bridge.VoxGlueCurveInput
import java.io.File
import java.nio.FloatBuffer
import kotlin.coroutines.coroutineContext

data class VoxGlueOnnxConfig(
    val windowFrames: Int = 500,
    val inputFeatureDim: Int = 171,
    val vocalEqFrames: Int = 25,
    val inputTensorName: String = "features",
    val riderOutputName: String = "rider_db",
    val vocalEqOutputName: String = "vocal_eq_db",
    val bgmMidCutOutputName: String = "bgm_mid_cut_db",
    val globalParamsOutputName: String = "global_params",
) {
    companion object {
        val defaultV4 = VoxGlueOnnxConfig()

        fun loadOrDefault(file: File?): VoxGlueOnnxConfig {
            if (file == null || !file.isFile) return defaultV4
            return runCatching {
                val j = JSONObject(file.readText(Charsets.UTF_8))
                VoxGlueOnnxConfig(
                    windowFrames = j.optInt("windowFrames", 500),
                    inputFeatureDim = j.optInt("inputFeatureDim", 171),
                    vocalEqFrames = j.optInt("vocalEqFrames", 25),
                    inputTensorName = j.optString("inputTensorName", "features"),
                    riderOutputName = j.optString("riderOutputName", "rider_db"),
                    vocalEqOutputName = j.optString("vocalEqOutputName", "vocal_eq_db"),
                    bgmMidCutOutputName = j.optString("bgmMidCutOutputName", "bgm_mid_cut_db"),
                    globalParamsOutputName = j.optString("globalParamsOutputName", "global_params"),
                )
            }.getOrDefault(defaultV4)
        }
    }
}

/**
 * Thin ONNX Runtime Android runner for VoxGlue v4 (`[1, 500, 171]` -> 4 bounded mixing curves).
 */
object OnnxVoxGlueEngine {
    suspend fun predictCurves(
        featuresFlat: List<Float>,
        windowCount: Int,
        modelFile: File,
        configFile: File?,
        onProgress: (Float) -> Unit = {},
    ): VoxGlueCurveInput {
        val cfg = VoxGlueOnnxConfig.loadOrDefault(configFile)
        val winFrames = cfg.windowFrames
        val featDim = cfg.inputFeatureDim
        val eqFrames = cfg.vocalEqFrames
        val eqBands = 12
        val cutBands = 8
        val globalCount = 10

        require(windowCount > 0) { "Window count must be positive" }
        val perWinInput = winFrames * featDim
        require(featuresFlat.size == windowCount * perWinInput) {
            "Expected ${windowCount * perWinInput} feature floats, got ${featuresFlat.size}"
        }

        val riderAll = FloatArray(windowCount * winFrames)
        val eqAll = FloatArray(windowCount * eqFrames * eqBands)
        val cutAll = FloatArray(windowCount * winFrames * cutBands)
        val globalAll = FloatArray(windowCount * globalCount)

        val winBuf = FloatArray(perWinInput)
        val riderBuf = FloatArray(winFrames)
        val eqBuf = FloatArray(eqFrames * eqBands)
        val cutBuf = FloatArray(winFrames * cutBands)
        val globalBuf = FloatArray(globalCount)

        val inShape = longArrayOf(1L, winFrames.toLong(), featDim.toLong())
        val env = OrtEnvironment.getEnvironment()

        OrtSession.SessionOptions().use { opts ->
            opts.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            opts.setIntraOpNumThreads(2)
            runCatching { opts.addXnnpack(emptyMap()) }

            env.createSession(modelFile.absolutePath, opts).use { session ->
                val outNames = setOf(
                    cfg.riderOutputName,
                    cfg.vocalEqOutputName,
                    cfg.bgmMidCutOutputName,
                    cfg.globalParamsOutputName,
                )

                for (w in 0 until windowCount) {
                    coroutineContext.ensureActive()
                    onProgress(w.toFloat() / windowCount.toFloat())

                    val base = w * perWinInput
                    for (i in 0 until perWinInput) {
                        winBuf[i] = featuresFlat[base + i]
                    }

                    val inTensor = OnnxTensor.createTensor(env, FloatBuffer.wrap(winBuf), inShape)
                    try {
                        session.run(mapOf(cfg.inputTensorName to inTensor), outNames).use { results ->
                            val rBuf = (results.get(cfg.riderOutputName).get() as OnnxTensor).floatBuffer
                            rBuf.rewind()
                            rBuf.get(riderBuf, 0, riderBuf.size)

                            val eBuf = (results.get(cfg.vocalEqOutputName).get() as OnnxTensor).floatBuffer
                            eBuf.rewind()
                            eBuf.get(eqBuf, 0, eqBuf.size)

                            val cBuf = (results.get(cfg.bgmMidCutOutputName).get() as OnnxTensor).floatBuffer
                            cBuf.rewind()
                            cBuf.get(cutBuf, 0, cutBuf.size)

                            val gBuf = (results.get(cfg.globalParamsOutputName).get() as OnnxTensor).floatBuffer
                            gBuf.rewind()
                            gBuf.get(globalBuf, 0, globalBuf.size)
                        }
                    } finally {
                        inTensor.close()
                    }

                    System.arraycopy(riderBuf, 0, riderAll, w * winFrames, winFrames)
                    System.arraycopy(eqBuf, 0, eqAll, w * eqFrames * eqBands, eqFrames * eqBands)
                    System.arraycopy(cutBuf, 0, cutAll, w * winFrames * cutBands, winFrames * cutBands)
                    System.arraycopy(globalBuf, 0, globalAll, w * globalCount, globalCount)
                }
            }
        }

        onProgress(1f)
        return VoxGlueCurveInput(
            windowCount = windowCount.toUInt(),
            riderDbFlat = riderAll.asList(),
            vocalEqDbFlat = eqAll.asList(),
            bgmMidCutDbFlat = cutAll.asList(),
            globalParamsFlat = globalAll.asList(),
        )
    }
}
