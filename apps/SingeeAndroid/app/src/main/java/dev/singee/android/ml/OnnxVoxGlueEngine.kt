// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ml

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import kotlinx.coroutines.ensureActive
import org.json.JSONObject
import uniffi.singee_bridge.VoxGlueCurveInput
import uniffi.singee_bridge.VoxGlueCurveInputBytes
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.coroutines.coroutineContext

data class VoxGlueOnnxConfig(
    val windowFrames: Int = 500,
    val inputFeatureDim: Int = 171,
    val vocalEqFrames: Int = 25,
    val numGlobalParams: Int = 13,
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
                    numGlobalParams = j.optInt("numGlobalParams", 13),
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
        var globalCount = cfg.numGlobalParams

        require(globalCount == 10 || globalCount == 13) {
            "VoxGlue numGlobalParams must be 10 (v4) or 13 (v5), got $globalCount"
        }
        require(windowCount > 0) { "Window count must be positive" }
        val perWinInput = winFrames * featDim
        require(featuresFlat.size == windowCount * perWinInput) {
            "Expected ${windowCount * perWinInput} feature floats, got ${featuresFlat.size}"
        }

        val riderAll = FloatArray(windowCount * winFrames)
        val eqAll = FloatArray(windowCount * eqFrames * eqBands)
        val cutAll = FloatArray(windowCount * winFrames * cutBands)
        var globalAll = FloatArray(0)

        val winBuf = FloatArray(perWinInput)
        val riderBuf = FloatArray(winFrames)
        val eqBuf = FloatArray(eqFrames * eqBands)
        val cutBuf = FloatArray(winFrames * cutBands)
        var globalBuf = FloatArray(0)

        val inShape = longArrayOf(1L, winFrames.toLong(), featDim.toLong())
        val env = OrtEnvironment.getEnvironment()

        OrtSession.SessionOptions().use { opts ->
            opts.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            opts.setIntraOpNumThreads(2)
            runCatching { opts.addXnnpack(emptyMap()) }

            env.createSession(modelFile.absolutePath, opts).use { session ->
                val detectedGlobals = (session.outputInfo[cfg.globalParamsOutputName]?.info as? ai.onnxruntime.TensorInfo)
                    ?.shape?.lastOrNull()?.toInt()
                    ?.takeIf { it == 10 || it == 13 }
                if (detectedGlobals != null) globalCount = detectedGlobals
                globalAll = FloatArray(windowCount * globalCount)
                globalBuf = FloatArray(globalCount)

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

    /**
     * Zero-boxing byte-buffer inference path consuming packed little-endian IEEE-754 `f32`
     * features and emitting packed little-endian IEEE-754 `f32` automation curves.
     */
    suspend fun predictCurvesBytes(
        featuresF32Le: ByteArray,
        windowCount: Int,
        modelFile: File,
        configFile: File?,
        onProgress: (Float) -> Unit = {},
    ): VoxGlueCurveInputBytes {
        val cfg = VoxGlueOnnxConfig.loadOrDefault(configFile)
        val winFrames = cfg.windowFrames
        val featDim = cfg.inputFeatureDim
        val eqFrames = cfg.vocalEqFrames
        val eqBands = 12
        val cutBands = 8
        var globalCount = cfg.numGlobalParams

        require(globalCount == 10 || globalCount == 13) {
            "VoxGlue numGlobalParams must be 10 (v4) or 13 (v5), got $globalCount"
        }
        require(windowCount > 0) { "Window count must be positive" }
        val perWinInput = winFrames * featDim
        val expectedBytes = windowCount * perWinInput * 4
        require(featuresF32Le.size == expectedBytes) {
            "Expected $expectedBytes feature bytes, got ${featuresF32Le.size}"
        }

        val srcFloats = ByteBuffer.wrap(featuresF32Le)
            .order(ByteOrder.LITTLE_ENDIAN)
            .asFloatBuffer()

        val riderBytes = ByteArray(windowCount * winFrames * 4)
        val eqBytes = ByteArray(windowCount * eqFrames * eqBands * 4)
        val cutBytes = ByteArray(windowCount * winFrames * cutBands * 4)
        var globalBytes = ByteArray(0)

        val riderOut = ByteBuffer.wrap(riderBytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        val eqOut = ByteBuffer.wrap(eqBytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        val cutOut = ByteBuffer.wrap(cutBytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        var globalOut = FloatBuffer.allocate(0)

        val winBuf = FloatArray(perWinInput)
        val riderBuf = FloatArray(winFrames)
        val eqBuf = FloatArray(eqFrames * eqBands)
        val cutBuf = FloatArray(winFrames * cutBands)
        var globalBuf = FloatArray(0)

        val inShape = longArrayOf(1L, winFrames.toLong(), featDim.toLong())
        val env = OrtEnvironment.getEnvironment()

        OrtSession.SessionOptions().use { opts ->
            opts.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            opts.setIntraOpNumThreads(2)
            runCatching { opts.addXnnpack(emptyMap()) }

            env.createSession(modelFile.absolutePath, opts).use { session ->
                val detectedGlobals = (session.outputInfo[cfg.globalParamsOutputName]?.info as? ai.onnxruntime.TensorInfo)
                    ?.shape?.lastOrNull()?.toInt()
                    ?.takeIf { it == 10 || it == 13 }
                if (detectedGlobals != null) globalCount = detectedGlobals
                globalBytes = ByteArray(windowCount * globalCount * 4)
                globalOut = ByteBuffer.wrap(globalBytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
                globalBuf = FloatArray(globalCount)

                val outNames = setOf(
                    cfg.riderOutputName,
                    cfg.vocalEqOutputName,
                    cfg.bgmMidCutOutputName,
                    cfg.globalParamsOutputName,
                )

                for (w in 0 until windowCount) {
                    coroutineContext.ensureActive()
                    onProgress(w.toFloat() / windowCount.toFloat())

                    srcFloats.position(w * perWinInput)
                    srcFloats.get(winBuf, 0, perWinInput)

                    val inTensor = OnnxTensor.createTensor(env, FloatBuffer.wrap(winBuf), inShape)
                    try {
                        session.run(mapOf(cfg.inputTensorName to inTensor), outNames).use { results ->
                            val rBuf = (results.get(cfg.riderOutputName).get() as OnnxTensor).floatBuffer
                            rBuf.rewind()
                            rBuf.get(riderBuf, 0, riderBuf.size)
                            riderOut.put(riderBuf)

                            val eBuf = (results.get(cfg.vocalEqOutputName).get() as OnnxTensor).floatBuffer
                            eBuf.rewind()
                            eBuf.get(eqBuf, 0, eqBuf.size)
                            eqOut.put(eqBuf)

                            val cBuf = (results.get(cfg.bgmMidCutOutputName).get() as OnnxTensor).floatBuffer
                            cBuf.rewind()
                            cBuf.get(cutBuf, 0, cutBuf.size)
                            cutOut.put(cutBuf)

                            val gBuf = (results.get(cfg.globalParamsOutputName).get() as OnnxTensor).floatBuffer
                            gBuf.rewind()
                            gBuf.get(globalBuf, 0, globalBuf.size)
                            globalOut.put(globalBuf)
                        }
                    } finally {
                        inTensor.close()
                    }
                }
            }
        }

        onProgress(1f)
        return VoxGlueCurveInputBytes(
            windowCount = windowCount.toUInt(),
            riderDbF32Le = riderBytes,
            vocalEqDbF32Le = eqBytes,
            bgmMidCutDbF32Le = cutBytes,
            globalParamsF32Le = globalBytes,
        )
    }
}
