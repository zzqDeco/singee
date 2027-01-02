// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ml

import android.content.Context
import android.net.Uri
import androidx.annotation.StringRes
import dev.singee.android.R
import dev.singee.android.i18n.SingeeI18n
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.coroutines.coroutineContext

data class AndroidModelPackEntry(
    val id: String,
    val version: String,
    @StringRes val displayNameRes: Int,
    @StringRes val summaryRes: Int,
    val weightsLicense: String,
    val attribution: String,
    val nonCommercialOnly: Boolean,
    val approxSizeBytes: Long,
    val downloadUrl: String?,
    val expectedSha256: String?,
    val preferredConfigFilename: String,
    val defaultConfigJson: String? = null,
) {
    fun displayName(i18n: SingeeI18n): String = i18n.str(displayNameRes)
    fun summary(i18n: SingeeI18n): String = i18n.str(summaryRes)
}

data class InstalledModelPackMeta(
    val id: String,
    val version: String,
    val sha256: String,
    val sizeBytes: Long,
    val licenseAccepted: Boolean,
    val acceptedAt: String?,
    val weightsLicense: String,
    val attribution: String,
)

sealed interface AndroidModelPackState {
    data object NotInstalled : AndroidModelPackState
    data object InstalledPendingLicense : AndroidModelPackState
    data class Ready(val modelFile: File, val configFile: File?) : AndroidModelPackState
    data class Downloading(val progress: Float) : AndroidModelPackState
    data class Failed(val message: String) : AndroidModelPackState

    val isReady: Boolean
        get() = this is Ready

    val isInstalled: Boolean
        get() = this is Ready || this is InstalledPendingLicense
}

object AndroidModelPackCatalog {
    const val STEM_VOCAL_REMOVAL_ID = "stem-mdx-inst-hq-3"
    const val VOCAL_DENOISE_ID = "denoise-dfnet3"
    const val PITCH_FCPE_ID = "pitch-fcpe"
    const val PITCH_VOXTUNE_ID = "pitch-voxtune"
    const val VOXGLUE_GENERAL_ID = "mix-voxglue-v4"
    const val VOXGLUE_DFNET3_ID = "mix-voxglue-dfnet3-v4"

    val all: List<AndroidModelPackEntry> = listOf(
        AndroidModelPackEntry(
            id = STEM_VOCAL_REMOVAL_ID,
            version = "1.1.0",
            displayNameRes = R.string.model_pack_stem_name,
            summaryRes = R.string.model_pack_stem_summary,
            weightsLicense = "Upstream UVR / KUIELab MDX-Net (MIT code; verify UVR weight terms before commercial redistribution)",
            attribution = "KUIELab & Woosung Choi (MDX-Net, MIT); Anjok07 / Ultimate Vocal Remover (UVR-MDX-NET-Inst_HQ_3)",
            nonCommercialOnly = true,
            approxSizeBytes = 66_759_214L,
            downloadUrl = "https://github.com/TRvlvr/model_repo/releases/download/all_public_uvr_models/UVR-MDX-NET-Inst_HQ_3.onnx",
            expectedSha256 = "317554b07fe1ea5279a77f2b1520a41ea4b93432560c4ffd08792c30fddf9adc",
            preferredConfigFilename = "stem_config.json",
        ),
        AndroidModelPackEntry(
            id = VOCAL_DENOISE_ID,
            version = "1.0.0",
            displayNameRes = R.string.model_pack_denoise_name,
            summaryRes = R.string.model_pack_denoise_summary,
            weightsLicense = "MIT OR Apache-2.0",
            attribution = "Hendrik Schröter et al. (DeepFilterNet3, FAU Erlangen-Nürnberg, MIT OR Apache-2.0)",
            nonCommercialOnly = false,
            approxSizeBytes = 8_500_000L,
            downloadUrl = null,
            expectedSha256 = null,
            preferredConfigFilename = "dfnet3_config.json",
        ),
        AndroidModelPackEntry(
            id = PITCH_FCPE_ID,
            version = "1.0.0",
            displayNameRes = R.string.model_pack_fcpe_name,
            summaryRes = R.string.model_pack_fcpe_summary,
            weightsLicense = "MIT",
            attribution = "CNChTu (FCPE: Fast Context-based Pitch Estimation, MIT)",
            nonCommercialOnly = false,
            approxSizeBytes = 43_322_398L,
            downloadUrl = null,
            expectedSha256 = "2dea8a5ab21a866afda0108f70931baf0db7396377cd2ff360982434a9affeba",
            preferredConfigFilename = "fcpe_config.json",
        ),
        AndroidModelPackEntry(
            id = PITCH_VOXTUNE_ID,
            version = "2.3.1",
            displayNameRes = R.string.model_pack_voxtune_name,
            summaryRes = R.string.model_pack_voxtune_summary,
            weightsLicense = "CC BY-NC-SA 4.0",
            attribution = "VoxTune v2.3.1 (Apache-2.0 code); weights trained on GTSinger / OpenSinger / M4Singer / VocalSet / Vocadito (CC BY-NC-SA 4.0, non-commercial only)",
            nonCommercialOnly = true,
            approxSizeBytes = 32_136_761L,
            downloadUrl = "https://github.com/zzqDeco/singee/releases/download/model-packs-v1/pitch-voxtune-2.3.1.onnx",
            expectedSha256 = "d4b46f91edda6ed62282e1af78ad4f73e6c2a59b15ae1daff7f7b2be9f0f5544",
            preferredConfigFilename = "voxtune_config.json",
            defaultConfigJson = """{"schemaVersion":2,"packId":"pitch-voxtune","modelVersion":"2.3.1","audio":{"windowFrames":4000,"overlapFrames":800},"features":{"dim":64,"controlsDim":4}}""",
        ),
        AndroidModelPackEntry(
            id = VOXGLUE_GENERAL_ID,
            version = "0.5.0",
            displayNameRes = R.string.model_pack_voxglue_general_name,
            summaryRes = R.string.model_pack_voxglue_general_summary,
            weightsLicense = "CC BY-NC-SA 4.0",
            attribution = "VoxGlue v5.0 (Apache-2.0 code); weights trained on MUSDB18-HQ / MedleyDB / MoisesDB (CC BY-NC-SA 4.0, non-commercial only)",
            nonCommercialOnly = true,
            approxSizeBytes = 41_705_420L,
            downloadUrl = "https://github.com/zzqDeco/singee/releases/download/model-packs-v1/mix-voxglue-v4-0.5.0.onnx",
            expectedSha256 = "dfd6f982db7a508c2d799347b2316a21bda8a750f41ef0f29b075728ac914728",
            preferredConfigFilename = "voxglue_config.json",
        ),
        AndroidModelPackEntry(
            id = VOXGLUE_DFNET3_ID,
            version = "0.5.0",
            displayNameRes = R.string.model_pack_voxglue_dfnet3_name,
            summaryRes = R.string.model_pack_voxglue_dfnet3_summary,
            weightsLicense = "CC BY-NC-SA 4.0",
            attribution = "VoxGlue v5.0 (Apache-2.0 code); weights trained on MUSDB18-HQ / MedleyDB / MoisesDB with DFNet3 vocal profile (CC BY-NC-SA 4.0, non-commercial only)",
            nonCommercialOnly = true,
            approxSizeBytes = 41_705_420L,
            downloadUrl = "https://github.com/zzqDeco/singee/releases/download/model-packs-v1/mix-voxglue-dfnet3-v4-0.5.0.onnx",
            expectedSha256 = "d66f419fb86b632d92cb6d3a9228264ef1c232648bd1da6628f95d963e6fc308",
            preferredConfigFilename = "voxglue_config.json",
        ),
    )

    fun entry(id: String): AndroidModelPackEntry? = all.firstOrNull { it.id == id }
}

/**
 * Manages optional on-device `.onnx` model packs under `filesDir/models/<packId>/` with
 * SHA-256 integrity checks, atomic file replacement, and explicit license acceptance.
 */
class AndroidModelPackManager(
    private val context: Context,
    private val i18n: SingeeI18n = SingeeI18n(context.applicationContext),
) {
    private val baseDir: File = File(context.filesDir, "models").apply { mkdirs() }

    fun packDirectory(id: String): File = File(baseDir, id)

    fun stagingDirectory(id: String): File? {
        val ext = context.getExternalFilesDir(null) ?: return null
        return File(ext, "Models/$id")
    }

    fun metadata(id: String): InstalledModelPackMeta? {
        if (!isValidPackId(id)) return null
        val file = File(packDirectory(id), META_FILENAME)
        if (!file.isFile) return null
        return readMeta(file)
    }

    fun status(id: String): AndroidModelPackState {
        if (!isValidPackId(id)) return AndroidModelPackState.NotInstalled
        val dir = packDirectory(id)
        val modelFile = File(dir, MODEL_FILENAME)
        if (!modelFile.isFile || modelFile.length() <= 0L) {
            return AndroidModelPackState.NotInstalled
        }
        val meta = metadata(id)
        return if (meta != null && meta.licenseAccepted) {
            val configFile = resolveConfigFile(dir, id)
            AndroidModelPackState.Ready(modelFile = modelFile, configFile = configFile)
        } else {
            AndroidModelPackState.InstalledPendingLicense
        }
    }

    fun acceptLicense(id: String): AndroidModelPackState {
        require(isValidPackId(id)) { i18n.str(R.string.model_err_unknown_pack) }
        val dir = packDirectory(id)
        val modelFile = File(dir, MODEL_FILENAME)
        if (!modelFile.isFile || modelFile.length() <= 0L) {
            throw IllegalStateException(i18n.str(R.string.model_err_file_missing))
        }
        val existing = metadata(id)
        val catalog = AndroidModelPackCatalog.entry(id)
        val (sha, size) = if (existing != null && existing.sha256.length == 64 && existing.sizeBytes > 0L) {
            existing.sha256 to existing.sizeBytes
        } else {
            sha256AndSize(modelFile)
        }
        val updated = InstalledModelPackMeta(
            id = id,
            version = existing?.version ?: catalog?.version ?: "1.0.0",
            sha256 = sha,
            sizeBytes = size,
            licenseAccepted = true,
            acceptedAt = nowIsoUtc(),
            weightsLicense = existing?.weightsLicense ?: catalog?.weightsLicense.orEmpty(),
            attribution = existing?.attribution ?: catalog?.attribution.orEmpty(),
        )
        writeMetaAtomic(File(dir, META_FILENAME), updated)
        return AndroidModelPackState.Ready(modelFile = modelFile, configFile = resolveConfigFile(dir, id))
    }

    fun removePack(id: String) {
        if (!isValidPackId(id)) return
        val dir = packDirectory(id)
        if (dir.exists()) {
            dir.deleteRecursively()
        }
    }

    suspend fun downloadPack(
        entry: AndroidModelPackEntry,
        onProgress: (Float) -> Unit,
    ): AndroidModelPackState = withContext(Dispatchers.IO) {
        val urlStr = entry.downloadUrl ?: throw IllegalStateException(i18n.str(R.string.model_err_no_direct_url))
        if (!urlStr.startsWith("https://", ignoreCase = true)) {
            throw IllegalArgumentException(i18n.str(R.string.model_err_https_only))
        }
        val dir = packDirectory(entry.id).apply { mkdirs() }
        val tmpFile = File(dir, ".model.download.${System.nanoTime()}.tmp")
        var currentUrl = urlStr
        var redirects = 0
        var conn: HttpURLConnection? = null
        try {
            while (true) {
                coroutineContext.ensureActive()
                conn = (URL(currentUrl).openConnection() as HttpURLConnection).apply {
                    instanceFollowRedirects = false
                    connectTimeout = 20_000
                    readTimeout = 30_000
                    requestMethod = "GET"
                    setRequestProperty("User-Agent", "SingeeAndroid/0.3.0")
                }
                val code = conn.responseCode
                if (code in 301..308) {
                    val loc = conn.getHeaderField("Location")
                        ?: throw IllegalStateException(i18n.str(R.string.model_err_redirect_missing_location))
                    conn.disconnect()
                    conn = null
                    if (++redirects > 6) throw IllegalStateException(i18n.str(R.string.model_err_too_many_redirects))
                    currentUrl = if (loc.startsWith("https://", ignoreCase = true)) loc else {
                        URL(URL(currentUrl), loc).toString()
                    }
                    if (!currentUrl.startsWith("https://", ignoreCase = true)) {
                        throw IllegalStateException(i18n.str(R.string.model_err_redirect_non_https))
                    }
                    continue
                }
                if (code != HttpURLConnection.HTTP_OK) {
                    throw IllegalStateException(i18n.str(R.string.model_err_http_status_fmt, code))
                }
                break
            }

            val totalBytes = conn.contentLengthLong.takeIf { it > 0L } ?: entry.approxSizeBytes
            val digest = MessageDigest.getInstance("SHA-256")
            var downloaded = 0L
            var lastReported = -1f
            conn.inputStream.use { input ->
                FileOutputStream(tmpFile).use { fos ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        coroutineContext.ensureActive()
                        val read = input.read(buf)
                        if (read <= 0) break
                        fos.write(buf, 0, read)
                        digest.update(buf, 0, read)
                        downloaded += read
                        val progress = if (totalBytes > 0L) {
                            (downloaded.toFloat() / totalBytes.toFloat()).coerceIn(0f, 0.99f)
                        } else {
                            0f
                        }
                        if (progress - lastReported >= 0.01f || lastReported < 0f) {
                            lastReported = progress
                            onProgress(progress)
                        }
                    }
                    fos.flush()
                    fos.fd.sync()
                }
            }

            val actualSha = digest.digest().joinToString("") { "%02x".format(it) }
            val expected = entry.expectedSha256
            if (!expected.isNullOrBlank() && !actualSha.equals(expected, ignoreCase = true)) {
                throw IllegalStateException(i18n.str(R.string.model_err_sha256_mismatch))
            }

            val modelFile = File(dir, MODEL_FILENAME)
            atomicReplace(tmpFile, modelFile)

            entry.defaultConfigJson?.let { cfgJson ->
                writeTextAtomic(File(dir, entry.preferredConfigFilename), cfgJson + "\n")
            }

            val meta = InstalledModelPackMeta(
                id = entry.id,
                version = entry.version,
                sha256 = actualSha,
                sizeBytes = downloaded,
                licenseAccepted = false,
                acceptedAt = null,
                weightsLicense = entry.weightsLicense,
                attribution = entry.attribution,
            )
            writeMetaAtomic(File(dir, META_FILENAME), meta)
            onProgress(1f)
            AndroidModelPackState.InstalledPendingLicense
        } catch (e: CancellationException) {
            throw e
        } finally {
            conn?.disconnect()
            if (tmpFile.exists()) tmpFile.delete()
        }
    }

    suspend fun importLocalOnnx(
        uri: Uri,
        entry: AndroidModelPackEntry,
    ): AndroidModelPackState = withContext(Dispatchers.IO) {
        val dir = packDirectory(entry.id).apply { mkdirs() }
        val tmpFile = File(dir, ".model.import.${System.nanoTime()}.tmp")
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            var totalBytes = 0L
            val input = context.contentResolver.openInputStream(uri)
                ?: throw IllegalStateException(i18n.str(R.string.model_err_open_failed))
            input.use { src ->
                FileOutputStream(tmpFile).use { fos ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        coroutineContext.ensureActive()
                        val n = src.read(buf)
                        if (n <= 0) break
                        fos.write(buf, 0, n)
                        digest.update(buf, 0, n)
                        totalBytes += n
                    }
                    fos.flush()
                    fos.fd.sync()
                }
            }
            if (totalBytes < 1024L) {
                throw IllegalStateException(i18n.str(R.string.model_err_file_too_small))
            }
            val actualSha = digest.digest().joinToString("") { "%02x".format(it) }
            val modelFile = File(dir, MODEL_FILENAME)
            atomicReplace(tmpFile, modelFile)

            val cfgFile = File(dir, entry.preferredConfigFilename)
            if (entry.defaultConfigJson != null && !cfgFile.isFile) {
                writeTextAtomic(cfgFile, entry.defaultConfigJson + "\n")
            }

            val meta = InstalledModelPackMeta(
                id = entry.id,
                version = entry.version,
                sha256 = actualSha,
                sizeBytes = totalBytes,
                licenseAccepted = false,
                acceptedAt = null,
                weightsLicense = entry.weightsLicense,
                attribution = entry.attribution,
            )
            writeMetaAtomic(File(dir, META_FILENAME), meta)
            AndroidModelPackState.InstalledPendingLicense
        } finally {
            if (tmpFile.exists()) tmpFile.delete()
        }
    }

    /**
     * Scans `getExternalFilesDir(null)/Models/<packId>/` for pre-staged ONNX packs pushed via
     * `adb push` or copied by the user, imports them atomically into private app storage,
     * preserves `licenseAccepted` from staged `pack_meta.json` when matching `id`, and cleans
     * up the staged `.onnx` after successful import.
     */
    suspend fun scanExternalStaging(): Int = withContext(Dispatchers.IO) {
        var importedCount = 0
        for (entry in AndroidModelPackCatalog.all) {
            val stageDir = stagingDirectory(entry.id) ?: continue
            if (!stageDir.isDirectory) continue
            val preferred = File(stageDir, MODEL_FILENAME)
            val stagedOnnx = when {
                preferred.isFile && preferred.length() > 1024L -> preferred
                else -> stageDir.listFiles()
                    ?.firstOrNull { it.isFile && it.extension.equals("onnx", ignoreCase = true) && it.length() > 1024L }
            } ?: continue

            val dstDir = packDirectory(entry.id).apply { mkdirs() }
            val tmpModel = File(dstDir, ".model.stage.${System.nanoTime()}.tmp")
            val copyOk = runCatching {
                val (sha, size) = copyWithSha256(stagedOnnx, tmpModel)
                atomicReplace(tmpModel, File(dstDir, MODEL_FILENAME))

                val stagedCfg = File(stageDir, entry.preferredConfigFilename)
                if (stagedCfg.isFile && stagedCfg.length() > 0L) {
                    val tmpCfg = File(dstDir, ".${entry.preferredConfigFilename}.${System.nanoTime()}.tmp")
                    stagedCfg.copyTo(tmpCfg, overwrite = true)
                    atomicReplace(tmpCfg, File(dstDir, entry.preferredConfigFilename))
                }

                val stagedMetaFile = File(stageDir, META_FILENAME)
                val stagedMeta = if (stagedMetaFile.isFile) readMeta(stagedMetaFile) else null
                val accept = stagedMeta != null && stagedMeta.id == entry.id && stagedMeta.licenseAccepted
                val meta = InstalledModelPackMeta(
                    id = entry.id,
                    version = stagedMeta?.version ?: entry.version,
                    sha256 = sha,
                    sizeBytes = size,
                    licenseAccepted = accept,
                    acceptedAt = if (accept) (stagedMeta?.acceptedAt ?: nowIsoUtc()) else null,
                    weightsLicense = stagedMeta?.weightsLicense ?: entry.weightsLicense,
                    attribution = stagedMeta?.attribution ?: entry.attribution,
                )
                writeMetaAtomic(File(dstDir, META_FILENAME), meta)
                stagedOnnx.delete()
                importedCount++
            }.isSuccess
            if (!copyOk && tmpModel.exists()) {
                tmpModel.delete()
            }
        }
        importedCount
    }

    private fun resolveConfigFile(dir: File, id: String): File? {
        val entry = AndroidModelPackCatalog.entry(id) ?: return null
        val preferred = File(dir, entry.preferredConfigFilename)
        if (preferred.isFile && preferred.length() > 0L) return preferred
        return null
    }

    companion object {
        const val MODEL_FILENAME = "model.onnx"
        const val META_FILENAME = "pack_meta.json"
        private val VALID_ID = Regex("^[a-z0-9][a-z0-9-]{1,63}$")

        fun isValidPackId(id: String): Boolean = VALID_ID.matches(id)

        private fun copyWithSha256(src: File, dst: File): Pair<String, Long> {
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            FileInputStream(src).use { input ->
                FileOutputStream(dst).use { fos ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        fos.write(buf, 0, n)
                        digest.update(buf, 0, n)
                        total += n
                    }
                    fos.flush()
                    fos.fd.sync()
                }
            }
            val hex = digest.digest().joinToString("") { "%02x".format(it) }
            return hex to total
        }

        private fun sha256AndSize(file: File): Pair<String, Long> {
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            FileInputStream(file).use { input ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    digest.update(buf, 0, n)
                    total += n
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) } to total
        }

        private fun readMeta(file: File): InstalledModelPackMeta? = runCatching {
            val json = JSONObject(file.readText(Charsets.UTF_8))
            InstalledModelPackMeta(
                id = json.getString("id"),
                version = json.optString("version", "1.0.0"),
                sha256 = json.optString("sha256", ""),
                sizeBytes = json.optLong("sizeBytes", 0L),
                licenseAccepted = json.optBoolean("licenseAccepted", false),
                acceptedAt = if (json.isNull("acceptedAt")) null else json.optString("acceptedAt"),
                weightsLicense = json.optString("weightsLicense", ""),
                attribution = json.optString("attribution", ""),
            )
        }.getOrNull()

        private fun writeMetaAtomic(target: File, meta: InstalledModelPackMeta) {
            val json = JSONObject().apply {
                put("id", meta.id)
                put("version", meta.version)
                put("sha256", meta.sha256)
                put("sizeBytes", meta.sizeBytes)
                put("licenseAccepted", meta.licenseAccepted)
                if (meta.acceptedAt != null) put("acceptedAt", meta.acceptedAt) else put("acceptedAt", JSONObject.NULL)
                put("weightsLicense", meta.weightsLicense)
                put("attribution", meta.attribution)
            }
            writeTextAtomic(target, json.toString(2) + "\n")
        }

        private fun writeTextAtomic(target: File, content: String) {
            val tmp = File(target.parentFile, ".${target.name}.${System.nanoTime()}.tmp")
            try {
                FileOutputStream(tmp).use { fos ->
                    fos.write(content.toByteArray(Charsets.UTF_8))
                    fos.flush()
                    fos.fd.sync()
                }
                atomicReplace(tmp, target)
            } finally {
                if (tmp.exists()) tmp.delete()
            }
        }

        private fun atomicReplace(src: File, dst: File) {
            try {
                Files.move(
                    src.toPath(),
                    dst.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE,
                )
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(src.toPath(), dst.toPath(), StandardCopyOption.REPLACE_EXISTING)
            }
        }

        private fun nowIsoUtc(): String {
            val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
            fmt.timeZone = TimeZone.getTimeZone("UTC")
            return fmt.format(Date())
        }
    }
}
