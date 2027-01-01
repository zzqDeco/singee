// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.annotation.StringRes
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import dev.singee.android.R
import dev.singee.android.audio.AndroidAudioTelemetry
import dev.singee.android.audio.AndroidMixPlayer
import dev.singee.android.audio.AndroidVinylVideoExporter
import dev.singee.android.audio.MediaDecoder48k
import dev.singee.android.audio.MixPlaybackState
import dev.singee.android.audio.SINGEE_SAMPLE_RATE_HZ
import dev.singee.android.audio.SingeeCaptureService
import dev.singee.android.audio.WavFloatIo
import dev.singee.android.i18n.AppLanguage
import dev.singee.android.i18n.SingeeI18n
import dev.singee.android.ml.AndroidModelPackCatalog
import dev.singee.android.ml.AndroidModelPackEntry
import dev.singee.android.ml.AndroidModelPackManager
import dev.singee.android.ml.AndroidModelPackState
import dev.singee.android.ml.AndroidOfflineEchoCanceller
import dev.singee.android.ml.InstalledModelPackMeta
import dev.singee.android.ml.OnnxDeepFilterNet3Enhancer
import dev.singee.android.ml.OnnxStemSeparator
import dev.singee.android.ml.OnnxFcpeEngine
import dev.singee.android.ml.OnnxVoxGlueEngine
import dev.singee.android.ml.OnnxVoxTuneEngine
import dev.singee.android.ml.VoxTuneOnnxConfig
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.singee_bridge.AccompanimentMode
import uniffi.singee_bridge.BridgeException
import uniffi.singee_bridge.ExportRequest
import uniffi.singee_bridge.MusicalScale
import uniffi.singee_bridge.NoteEdit
import uniffi.singee_bridge.NoteEditMode
import uniffi.singee_bridge.PlatformCapabilities
import uniffi.singee_bridge.ProjectSummary
import uniffi.singee_bridge.RecordingState
import uniffi.singee_bridge.TargetPlatform
import uniffi.singee_bridge.VocalPolishConfig
import uniffi.singee_bridge.VocalPolishPreset
import uniffi.singee_bridge.VocalPolishResult
import uniffi.singee_bridge.VoxTuneCurveInputBytes
import uniffi.singee_bridge.commitProjectFcpeF0Bytes
import uniffi.singee_bridge.commitProjectVoxtuneCurveBytes
import uniffi.singee_bridge.coreVersion
import uniffi.singee_bridge.exportMixWav
import uniffi.singee_bridge.listProjects
import uniffi.singee_bridge.loadProject
import uniffi.singee_bridge.platformCapabilities
import uniffi.singee_bridge.prepareProjectFcpeJobBytes
import uniffi.singee_bridge.prepareProjectVoxglueJobBytes
import uniffi.singee_bridge.prepareProjectVoxtuneJobBytesV2
import uniffi.singee_bridge.presetDefaultVocalPolishConfig
import uniffi.singee_bridge.renameProject
import uniffi.singee_bridge.renderProjectVocalPolish
import uniffi.singee_bridge.renderProjectVoxgluePolishBytes
import uniffi.singee_bridge.saveProjectMix
import uniffi.singee_bridge.saveProjectTrim
import uniffi.singee_bridge.saveProjectVocalPolishState
import uniffi.singee_bridge.validateModeSwitch
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.math.abs
import kotlin.math.round

enum class AndroidWorkspaceTab(@StringRes val labelRes: Int) {
    RECORD(R.string.nav_record),
    PROJECTS(R.string.nav_projects),
    SETTINGS(R.string.nav_settings),
}

enum class AndroidSoloTrack {
    NONE,
    VOCAL,
    BGM,
}

data class AndroidModelPackUiItem(
    val entry: AndroidModelPackEntry,
    val state: AndroidModelPackState,
    val metadata: InstalledModelPackMeta? = null,
)

data class SingeeUiState(
    val activeTab: AndroidWorkspaceTab = AndroidWorkspaceTab.RECORD,
    val appLanguage: AppLanguage = AppLanguage.SYSTEM,
    val appearanceMode: AppearanceMode = AppearanceMode.SYSTEM,
    val defaultPolishPreset: VocalPolishPreset = VocalPolishPreset.POP_KTV,
    val coreVersion: String = "0.8.0",
    val modelPacks: List<AndroidModelPackUiItem> = emptyList(),
    val pendingLicensePackCount: Int = 0,
    val echoUseAiResidualCleanup: Boolean = true,
    val projectsStorageBytes: Long = 0L,
    val modelsStorageBytes: Long = 0L,
    val availableModes: List<AccompanimentMode> = listOf(
        AccompanimentMode.SYSTEM_PASSTHROUGH,
        AccompanimentMode.FILE_PLAYBACK,
        AccompanimentMode.EXTERNAL_MIX_VOCAL_ONLY,
    ),
    val selectedMode: AccompanimentMode = AccompanimentMode.SYSTEM_PASSTHROUGH,
    val supportsLiveVocalMonitoring: Boolean = false,
    val telemetry: AndroidAudioTelemetry = AndroidAudioTelemetry(),
    val vocalWaveHistory: List<Float> = List(72) { 0f },
    val bgmWaveHistory: List<Float> = List(72) { 0f },
    val loadedFileName: String? = null,
    val loadedFileDurationSec: Double? = null,
    val bgmPlaybackGain: Float = 1.0f,
    val isLoadingFile: Boolean = false,
    val isFinishingRecording: Boolean = false,
    val projects: List<ProjectSummary> = emptyList(),
    val selectedProjectId: String? = null,
    val editingProjectId: String? = null,
    val playback: MixPlaybackState = MixPlaybackState(),
    val editorVocalPeaks: List<Float> = emptyList(),
    val editorBgmPeaks: List<Float> = emptyList(),
    val mixVocalGainDb: Double = 0.0,
    val mixBgmGainDb: Double = 0.0,
    val mixAlignmentOffsetMs: Double = 0.0,
    val mixOriginalVocalMix: Double = 1.0,
    val mixUseCleanVocal: Boolean = false,
    val mixVocalMuted: Boolean = false,
    val mixBgmMuted: Boolean = false,
    val soloTrack: AndroidSoloTrack = AndroidSoloTrack.NONE,
    val mixTrimStartSec: Double = 0.0,
    val mixTrimEndSec: Double? = null,
    val polishConfig: VocalPolishConfig? = null,
    val isComparingDryVocal: Boolean = false,
    val isSeparatingStem: Boolean = false,
    val isExtractingCleanVocal: Boolean = false,
    val aiJobProgress: Float = 0f,
    val aiJobStatusText: String = "",
    val isPolishing: Boolean = false,
    val polishResult: VocalPolishResult? = null,
    val isExporting: Boolean = false,
    val isExportingVinyl: Boolean = false,
    val vinylExportProgress: Float = 0f,
    val lastVinylExportPath: String? = null,
    val lastExportPath: String? = null,
    val lastExportDurationMs: Long? = null,
    val lastExportSummary: String? = null,
    val bannerMessage: String? = null,
    val bannerIsError: Boolean = false,
) {
    val selectedProject: ProjectSummary?
        get() = selectedProjectId?.let { id -> projects.firstOrNull { it.projectId == id } }

    val isBusyProcessingAi: Boolean
        get() = isSeparatingStem || isExtractingCleanVocal || isPolishing || isExporting || isExportingVinyl

    fun effectiveTrimEndSec(durationSec: Double): Double {
        val dur = durationSec.coerceAtLeast(0.0)
        val raw = mixTrimEndSec ?: return dur
        if (!raw.isFinite() || raw <= 0.0) return dur
        return raw.coerceIn(minOf(dur, mixTrimStartSec + 0.2), dur)
    }

    fun hasActiveTrim(durationSec: Double): Boolean {
        val dur = durationSec.coerceAtLeast(0.0)
        if (dur <= 0.25) return false
        return mixTrimStartSec > 0.05 || effectiveTrimEndSec(dur) < dur - 0.05
    }

    val stemPackReady: Boolean
        get() = modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.STEM_VOCAL_REMOVAL_ID }?.state?.isReady == true

    val denoisePackReady: Boolean
        get() = modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.VOCAL_DENOISE_ID }?.state?.isReady == true

    val fcpePackReady: Boolean
        get() = modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.PITCH_FCPE_ID }?.state?.isReady == true

    val voxtunePackReady: Boolean
        get() = modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.PITCH_VOXTUNE_ID }?.state?.isReady == true

    val readyCapabilityCount: Int
        get() {
            val stem = if (stemPackReady) 1 else 0
            val denoise = if (denoisePackReady) 1 else 0
            val fcpe = if (fcpePackReady) 1 else 0
            val voxtune = if (voxtunePackReady) 1 else 0
            val vgGen = modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.VOXGLUE_GENERAL_ID }?.state?.isReady == true
            val vgDf = modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.VOXGLUE_DFNET3_ID }?.state?.isReady == true
            return stem + denoise + fcpe + voxtune + (if (vgGen && vgDf) 1 else 0)
        }
}

internal fun supportedAndroidModes(caps: PlatformCapabilities): List<AccompanimentMode> {
    val list = mutableListOf<AccompanimentMode>()
    if (caps.systemPassthrough) list.add(AccompanimentMode.SYSTEM_PASSTHROUGH)
    if (caps.filePlayback) list.add(AccompanimentMode.FILE_PLAYBACK)
    if (caps.externalMixVocalOnly) list.add(AccompanimentMode.EXTERNAL_MIX_VOCAL_ONLY)
    return list.ifEmpty { listOf(AccompanimentMode.FILE_PLAYBACK) }
}

class SingeeViewModel(application: Application) : AndroidViewModel(application) {
    val i18n = SingeeI18n(application)
    private val prefs = application.getSharedPreferences("singee_prefs", Context.MODE_PRIVATE)
    private val projectsDir = File(application.filesDir, "projects").apply { mkdirs() }
    private val exportsDir = File(application.filesDir, "exports").apply { mkdirs() }
    private val modelsDir = File(application.filesDir, "models").apply { mkdirs() }
    private val mixPlayer = AndroidMixPlayer()
    private val modelPackManager = AndroidModelPackManager(application, i18n)
    private val inferenceMutex = Mutex()
    private val downloadJobs = mutableMapOf<String, Job>()

    private var captureService: SingeeCaptureService? = null
    private var telemetryJob: Job? = null
    private var waveSamplerJob: Job? = null
    private var waveformPeaksJob: Job? = null
    private var polishJob: Job? = null
    private var polishDebounceJob: Job? = null
    private var aiJob: Job? = null
    private var trimSaveDebounceJob: Job? = null
    private var vinylExportJob: Job? = null
    private var bannerDismissJob: Job? = null
    private var storageUsageJob: Job? = null
    private var pendingRecordAfterProjection = false

    private val _uiState = MutableStateFlow(SingeeUiState())
    val uiState: StateFlow<SingeeUiState> = _uiState.asStateFlow()

    init {
        val caps = platformCapabilities(TargetPlatform.ANDROID)
        val modes = supportedAndroidModes(caps)
        val savedAppearance = prefs.getString("appearance_mode", null)?.let { name ->
            AppearanceMode.entries.firstOrNull { it.name == name }
        } ?: AppearanceMode.SYSTEM
        val savedPreset = prefs.getString("default_polish_preset", null)?.let { name ->
            VocalPolishPreset.entries.firstOrNull { it.name == name && it != VocalPolishPreset.CUSTOM }
        } ?: VocalPolishPreset.POP_KTV
        val savedEchoAi = prefs.getBoolean("echo_use_ai_residual_cleanup", true)
        val defaultPolish = presetDefaultVocalPolishConfig(savedPreset).copy(enabled = false)
        _uiState.update {
            it.copy(
                appLanguage = i18n.currentLanguage(),
                appearanceMode = savedAppearance,
                defaultPolishPreset = savedPreset,
                echoUseAiResidualCleanup = savedEchoAi,
                coreVersion = coreVersion(),
                availableModes = modes,
                selectedMode = modes.first(),
                supportsLiveVocalMonitoring = caps.liveVocalMonitoring,
                polishConfig = defaultPolish,
            )
        }

        viewModelScope.launch {
            mixPlayer.state.collect { playbackState ->
                _uiState.update { it.copy(playback = playbackState) }
            }
        }
        refreshModelPackStates()
        viewModelScope.launch {
            val imported = modelPackManager.scanExternalStaging()
            if (imported > 0) {
                refreshModelPackStates()
                setInfo(i18n.str(R.string.msg_staging_auto_imported_fmt, imported))
            }
        }
        reloadProjects()
        refreshStorageUsage()
    }

    override fun onCleared() {
        telemetryJob?.cancel()
        waveSamplerJob?.cancel()
        waveformPeaksJob?.cancel()
        polishJob?.cancel()
        polishDebounceJob?.cancel()
        aiJob?.cancel()
        trimSaveDebounceJob?.cancel()
        vinylExportJob?.cancel()
        downloadJobs.values.forEach { it.cancel() }
        downloadJobs.clear()
        bannerDismissJob?.cancel()
        storageUsageJob?.cancel()
        mixPlayer.release()
        super.onCleared()
    }

    private inline fun <T> runCatchingCancellable(block: () -> T): Result<T> {
        return try {
            Result.success(block())
        } catch (e: CancellationException) {
            throw e
        } catch (t: Throwable) {
            Result.failure(t)
        }
    }

    fun attachService(service: SingeeCaptureService) {
        captureService = service
        service.setI18n(i18n)
        service.setProjectionRevokedListener {
            viewModelScope.launch {
                val state = _uiState.value
                if (state.telemetry.isRecording && state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH) {
                    stopRecording()
                    setInfo(i18n.str(R.string.msg_projection_revoked_saved))
                } else {
                    setInfo(i18n.str(R.string.msg_projection_revoked))
                }
            }
        }
        val liveSnap = service.telemetry.value
        if (liveSnap.isRecording || liveSnap.isMonitoring) {
            _uiState.update { it.copy(selectedMode = liveSnap.activeMode, telemetry = liveSnap) }
        } else if (liveSnap.activeMode != _uiState.value.selectedMode) {
            runCatching { service.setMode(_uiState.value.selectedMode) }
        }
        service.setBgmPlaybackGain(_uiState.value.bgmPlaybackGain)

        telemetryJob?.cancel()
        telemetryJob = viewModelScope.launch {
            service.telemetry.collect { snap ->
                _uiState.update { it.copy(telemetry = snap) }
            }
        }
        startWaveSampler()
    }

    fun detachService() {
        captureService?.setProjectionRevokedListener(null)
        captureService = null
        telemetryJob?.cancel()
        telemetryJob = null
    }

    fun localizedContext(base: Context = getApplication()): Context = i18n.localizedContext(base)

    fun setAppLanguage(language: AppLanguage) {
        if (language == _uiState.value.appLanguage) return
        i18n.setLanguage(language)
        captureService?.refreshNotificationLocalization()
        bannerDismissJob?.cancel()
        bannerDismissJob = null
        _uiState.update { cur ->
            cur.copy(
                appLanguage = language,
                lastExportSummary = cur.lastExportDurationMs?.let { durMs ->
                    i18n.str(R.string.export_summary_wav_fmt, formatDurationMs(durMs))
                },
                bannerMessage = null,
                bannerIsError = false,
            )
        }
        refreshModelPackStates()
    }

    fun setAppearanceMode(mode: AppearanceMode) {
        prefs.edit().putString("appearance_mode", mode.name).apply()
        _uiState.update { it.copy(appearanceMode = mode) }
    }

    fun setDefaultPolishPreset(preset: VocalPolishPreset) {
        prefs.edit().putString("default_polish_preset", preset.name).apply()
        _uiState.update { it.copy(defaultPolishPreset = preset) }
    }

    fun setEchoUseAiResidualCleanup(enabled: Boolean) {
        prefs.edit().putBoolean("echo_use_ai_residual_cleanup", enabled).apply()
        _uiState.update { it.copy(echoUseAiResidualCleanup = enabled) }
    }

    // MARK: - On-Device ONNX Model Packs

    fun refreshModelPackStates() {
        val items = AndroidModelPackCatalog.all.map { entry ->
            val currentDownload = downloadJobs[entry.id]
            val existingItem = _uiState.value.modelPacks.firstOrNull { it.entry.id == entry.id }
            val state = if (currentDownload != null && currentDownload.isActive && existingItem?.state is AndroidModelPackState.Downloading) {
                existingItem.state
            } else {
                modelPackManager.status(entry.id)
            }
            AndroidModelPackUiItem(
                entry = entry,
                state = state,
                metadata = modelPackManager.metadata(entry.id),
            )
        }
        val pending = items.count { it.state is AndroidModelPackState.InstalledPendingLicense }
        _uiState.update { it.copy(modelPacks = items, pendingLicensePackCount = pending) }
        refreshStorageUsage()
    }

    fun refreshStorageUsage() {
        storageUsageJob?.cancel()
        storageUsageJob = viewModelScope.launch {
            val (projBytes, modBytes) = withContext(Dispatchers.IO) {
                directoryBytes(projectsDir) to directoryBytes(modelsDir)
            }
            _uiState.update {
                it.copy(
                    projectsStorageBytes = projBytes,
                    modelsStorageBytes = modBytes,
                )
            }
        }
    }

    private fun directoryBytes(root: File): Long {
        if (!root.exists()) return 0L
        return runCatching {
            root.walkTopDown().filter { it.isFile }.sumOf { it.length().coerceAtLeast(0L) }
        }.getOrDefault(0L)
    }

    fun downloadAllAvailableModelPacks() {
        val current = _uiState.value.modelPacks
        for (item in current) {
            if (item.entry.downloadUrl != null && !item.state.isInstalled) {
                downloadModelPack(item.entry.id)
            }
        }
    }

    fun acceptModelPackLicenses(packIds: List<String>) {
        val pendingIds = packIds.filter { id ->
            _uiState.value.modelPacks.firstOrNull { it.entry.id == id }?.state is AndroidModelPackState.InstalledPendingLicense
        }
        if (pendingIds.isEmpty()) return
        runCatching {
            for (id in pendingIds) {
                modelPackManager.acceptLicense(id)
            }
        }.onSuccess {
            refreshModelPackStates()
            val label = if (pendingIds.size == 1) {
                AndroidModelPackCatalog.entry(pendingIds.first())?.displayName(i18n) ?: pendingIds.first()
            } else if (pendingIds.all { it == AndroidModelPackCatalog.VOXGLUE_GENERAL_ID || it == AndroidModelPackCatalog.VOXGLUE_DFNET3_ID }) {
                i18n.str(R.string.settings_voxglue_bundle_name)
            } else {
                i18n.str(R.string.settings_section_offline_ai)
            }
            setInfo(i18n.str(R.string.msg_model_enabled_fmt, label))
        }.onFailure { err ->
            val detail = err.message ?: i18n.str(R.string.msg_retry)
            setError(i18n.str(R.string.msg_model_enable_failed_fmt, detail))
        }
    }

    fun removeModelPacks(packIds: List<String>) {
        if (_uiState.value.isSeparatingStem || _uiState.value.isExtractingCleanVocal) {
            setError(i18n.str(R.string.msg_model_busy_remove))
            return
        }
        for (id in packIds) {
            modelPackManager.removePack(id)
        }
        refreshModelPackStates()
        setInfo(i18n.str(R.string.msg_model_removed))
    }

    fun rescanStagingModels() {
        viewModelScope.launch {
            val imported = modelPackManager.scanExternalStaging()
            refreshModelPackStates()
            if (imported > 0) {
                setInfo(i18n.str(R.string.msg_staging_imported_fmt, imported))
            } else {
                setInfo(i18n.str(R.string.msg_staging_none_found))
            }
        }
    }

    fun downloadModelPack(packId: String) {
        val entry = AndroidModelPackCatalog.entry(packId) ?: return
        if (downloadJobs[packId]?.isActive == true) return
        updateModelPackItemState(packId, AndroidModelPackState.Downloading(0f))
        val job = viewModelScope.launch {
            try {
                val nextState = modelPackManager.downloadPack(entry) { progress ->
                    updateModelPackItemState(packId, AndroidModelPackState.Downloading(progress))
                }
                updateModelPackItemState(packId, nextState)
                refreshModelPackStates()
                setInfo(i18n.str(R.string.msg_model_downloaded_fmt, entry.displayName(i18n)))
            } catch (_: CancellationException) {
                refreshModelPackStates()
                setInfo(i18n.str(R.string.msg_model_download_cancelled_fmt, entry.displayName(i18n)))
            } catch (e: Throwable) {
                val failMsg = e.message ?: i18n.str(R.string.msg_model_download_failed_fallback)
                updateModelPackItemState(packId, AndroidModelPackState.Failed(failMsg))
                val detail = e.message ?: i18n.str(R.string.msg_model_download_failed_retry)
                setError(i18n.str(R.string.msg_model_download_failed_fmt, detail))
            } finally {
                downloadJobs.remove(packId)
            }
        }
        downloadJobs[packId] = job
    }

    fun cancelModelPackDownload(packId: String) {
        downloadJobs[packId]?.cancel()
    }

    fun importModelPackFromUri(packId: String, uri: Uri) {
        val entry = AndroidModelPackCatalog.entry(packId) ?: return
        if (_uiState.value.isSeparatingStem || _uiState.value.isExtractingCleanVocal) {
            setError(i18n.str(R.string.msg_model_busy_import))
            return
        }
        viewModelScope.launch {
            runCatchingCancellable { modelPackManager.importLocalOnnx(uri, entry) }
                .onSuccess {
                    refreshModelPackStates()
                    setInfo(i18n.str(R.string.msg_model_imported_fmt, entry.displayName(i18n)))
                }
                .onFailure { err ->
                    val detail = err.message ?: i18n.str(R.string.msg_model_invalid_file)
                    setError(i18n.str(R.string.msg_model_import_failed_fmt, detail))
                }
        }
    }

    fun acceptModelPackLicense(packId: String) {
        runCatching { modelPackManager.acceptLicense(packId) }
            .onSuccess {
                refreshModelPackStates()
                val title = AndroidModelPackCatalog.entry(packId)?.displayName(i18n) ?: packId
                setInfo(i18n.str(R.string.msg_model_enabled_fmt, title))
            }
            .onFailure { err ->
                val detail = err.message ?: i18n.str(R.string.msg_retry)
                setError(i18n.str(R.string.msg_model_enable_failed_fmt, detail))
            }
    }

    fun removeModelPack(packId: String) {
        if (_uiState.value.isSeparatingStem || _uiState.value.isExtractingCleanVocal) {
            setError(i18n.str(R.string.msg_model_busy_remove))
            return
        }
        modelPackManager.removePack(packId)
        refreshModelPackStates()
        setInfo(i18n.str(R.string.msg_model_removed))
    }

    private fun updateModelPackItemState(packId: String, nextState: AndroidModelPackState) {
        _uiState.update { cur ->
            val updated = cur.modelPacks.map { item ->
                if (item.entry.id == packId) item.copy(state = nextState) else item
            }
            val pending = updated.count { it.state is AndroidModelPackState.InstalledPendingLicense }
            cur.copy(modelPacks = updated, pendingLicensePackCount = pending)
        }
    }

    fun selectTab(tab: AndroidWorkspaceTab) {
        if (_uiState.value.activeTab == AndroidWorkspaceTab.PROJECTS && tab != AndroidWorkspaceTab.PROJECTS) {
            mixPlayer.unload()
            _uiState.update { it.copy(editingProjectId = null) }
        }
        if (tab != AndroidWorkspaceTab.RECORD && !_uiState.value.telemetry.isRecording) {
            captureService?.stopLevelPreview()
        }
        if (tab == AndroidWorkspaceTab.SETTINGS) {
            refreshModelPackStates()
            refreshStorageUsage()
            viewModelScope.launch {
                val imported = modelPackManager.scanExternalStaging()
                if (imported > 0) {
                    refreshModelPackStates()
                    setInfo(i18n.str(R.string.msg_staging_auto_imported_fmt, imported))
                }
            }
        }
        _uiState.update { it.copy(activeTab = tab) }
    }

    fun openProjectEditor(projectId: String) {
        selectProject(projectId)
        _uiState.update { it.copy(editingProjectId = projectId) }
    }

    fun closeProjectEditor() {
        mixPlayer.unload()
        _uiState.update { it.copy(editingProjectId = null) }
    }

    fun dismissBanner() {
        bannerDismissJob?.cancel()
        bannerDismissJob = null
        _uiState.update { it.copy(bannerMessage = null, bannerIsError = false) }
    }

    fun switchMode(nextMode: AccompanimentMode) {
        val current = _uiState.value
        if (nextMode == current.selectedMode) return
        val recState = when {
            current.telemetry.isRecording -> RecordingState.RECORDING
            current.telemetry.isMonitoring -> RecordingState.MONITORING
            else -> RecordingState.IDLE
        }
        try {
            validateModeSwitch(
                platform = TargetPlatform.ANDROID,
                currentMode = current.selectedMode,
                recordingState = recState,
                nextMode = nextMode,
                selfProcessExcluded = true,
            )
            captureService?.setMode(nextMode)
            _uiState.update {
                it.copy(
                    selectedMode = nextMode,
                    vocalWaveHistory = List(72) { 0f },
                    bgmWaveHistory = List(72) { 0f },
                    bannerMessage = null,
                    bannerIsError = false,
                )
            }
        } catch (e: BridgeException) {
            setError(describeBridgeException(e))
        } catch (_: Throwable) {
            setError(i18n.str(R.string.msg_mode_switch_failed))
        }
    }

    fun onMediaProjectionResult(resultCode: Int, data: Intent?) {
        val wasPendingRecord = pendingRecordAfterProjection
        pendingRecordAfterProjection = false
        val service = captureService
        if (service == null || data == null) {
            setError(i18n.str(R.string.msg_projection_denied))
            return
        }
        val ok = runCatching { service.attachMediaProjection(resultCode, data) }.getOrDefault(false)
        if (ok) {
            if (wasPendingRecord && !_uiState.value.telemetry.isRecording) {
                startRecordingInternal(service)
            } else {
                setInfo(i18n.str(R.string.msg_projection_ready))
            }
        } else {
            setError(i18n.str(R.string.msg_projection_start_failed))
        }
    }

    fun revokeMediaProjection() {
        if (_uiState.value.telemetry.isRecording) {
            setError(i18n.str(R.string.msg_projection_locked_recording))
            return
        }
        captureService?.clearMediaProjection()
        setInfo(i18n.str(R.string.msg_projection_stopped))
    }

    fun importAccompaniment(uri: Uri) {
        if (_uiState.value.telemetry.isRecording) {
            setError(i18n.str(R.string.msg_import_bgm_locked_recording))
            return
        }
        val appContext = getApplication<Application>()
        _uiState.update { it.copy(isLoadingFile = true, bannerMessage = null, bannerIsError = false) }
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatchingCancellable {
                    val decoded = MediaDecoder48k.decodeToStereo48k(appContext, uri)
                    val displayName = resolveDisplayName(appContext, uri)
                        ?: i18n.str(R.string.msg_imported_bgm_default_name)
                    decoded to displayName
                }
            }
            result.onSuccess { (decoded, name) ->
                captureService?.setLoadedAccompaniment(decoded)
                _uiState.update {
                    it.copy(
                        isLoadingFile = false,
                        loadedFileName = name,
                        loadedFileDurationSec = decoded.durationSeconds,
                    )
                }
                if (_uiState.value.selectedMode != AccompanimentMode.FILE_PLAYBACK) {
                    switchMode(AccompanimentMode.FILE_PLAYBACK)
                }
                setInfo(i18n.str(R.string.msg_bgm_loaded_fmt, formatDurationSec(decoded.durationSeconds)))
            }.onFailure {
                _uiState.update { it.copy(isLoadingFile = false) }
                setError(i18n.str(R.string.msg_bgm_decode_failed))
            }
        }
    }

    fun setBgmPlaybackGain(gain: Float) {
        val clamped = gain.coerceIn(0f, 2f)
        captureService?.setBgmPlaybackGain(clamped)
        _uiState.update { it.copy(bgmPlaybackGain = clamped) }
    }

    fun toggleLevelPreview() {
        val service = captureService ?: return
        val snap = _uiState.value.telemetry
        if (snap.isRecording) return
        if (snap.isMonitoring) {
            service.stopLevelPreview()
        } else {
            mixPlayer.pause()
            runCatching { service.startLevelPreview() }
                .onFailure { setError(i18n.str(R.string.msg_mic_preview_failed)) }
        }
    }

    fun toggleRecording(onNeedMediaProjection: () -> Unit) {
        val snap = _uiState.value.telemetry
        if (snap.isRecording) {
            stopRecording()
            return
        }
        val service = captureService
        if (service == null) {
            setError(i18n.str(R.string.msg_service_not_ready))
            return
        }
        val mode = _uiState.value.selectedMode
        if (mode == AccompanimentMode.SYSTEM_PASSTHROUGH && !service.hasMediaProjection()) {
            pendingRecordAfterProjection = true
            onNeedMediaProjection()
            return
        }
        if (mode == AccompanimentMode.FILE_PLAYBACK && !service.hasLoadedAccompaniment()) {
            setError(i18n.str(R.string.msg_need_bgm_before_record))
            return
        }

        startRecordingInternal(service)
    }

    private fun startRecordingInternal(service: SingeeCaptureService) {
        mixPlayer.pause()
        val projectId = makeUniqueProjectId()
        val createdAt = currentIso8601Utc()
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatchingCancellable {
                    service.startRecording(
                        parentDir = projectsDir.absolutePath,
                        projectId = projectId,
                        createdAt = createdAt,
                    )
                }
            }
            res.onSuccess {
                dismissBanner()
            }.onFailure {
                setError(i18n.str(R.string.msg_start_recording_failed))
            }
        }
    }

    fun stopRecording() {
        val service = captureService ?: return
        if (_uiState.value.isFinishingRecording) return
        _uiState.update { it.copy(isFinishingRecording = true) }
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatchingCancellable { service.stopRecording() }
            }
            _uiState.update { it.copy(isFinishingRecording = false) }
            res.onSuccess { summary ->
                if (summary != null) {
                    reloadProjects(selectingId = summary.projectId)
                    _uiState.update {
                        it.copy(
                            activeTab = AndroidWorkspaceTab.PROJECTS,
                            editingProjectId = summary.projectId,
                        )
                    }
                    val msg = if (summary.hasBgm) {
                        i18n.str(R.string.msg_recording_saved_split_fmt, formatSignedMs(summary.alignmentOffsetMs))
                    } else {
                        i18n.str(R.string.msg_recording_saved_vocal)
                    }
                    setInfo(msg)
                }
            }.onFailure {
                setError(i18n.str(R.string.msg_recording_save_failed))
            }
        }
    }

    // MARK: - Projects & Mix

    fun reloadProjects(selectingId: String? = null) {
        viewModelScope.launch {
            val loaded = withContext(Dispatchers.IO) {
                runCatchingCancellable { listProjects(projectsDir.absolutePath) }
            }
            loaded.onSuccess { list ->
                val targetId = selectingId ?: _uiState.value.selectedProjectId
                val nextSelected = when {
                    targetId != null && list.any { it.projectId == targetId } -> targetId
                    list.isNotEmpty() -> list.first().projectId
                    else -> null
                }
                _uiState.update { it.copy(projects = list) }
                selectProject(nextSelected)
            }.onFailure {
                setError(i18n.str(R.string.msg_load_projects_failed))
            }
        }
    }

    fun selectProject(projectId: String?) {
        val switchingProject = projectId != _uiState.value.selectedProjectId
        polishJob?.cancel()
        polishDebounceJob?.cancel()
        trimSaveDebounceJob?.cancel()
        if (switchingProject) {
            aiJob?.cancel()
            aiJob = null
            vinylExportJob?.cancel()
            vinylExportJob = null
            _uiState.update {
                it.copy(
                    isSeparatingStem = false,
                    isExtractingCleanVocal = false,
                    isPolishing = false,
                    isExportingVinyl = false,
                    vinylExportProgress = 0f,
                    aiJobProgress = 0f,
                    aiJobStatusText = "",
                )
            }
        }
        mixPlayer.unload()
        val project = projectId?.let { id -> _uiState.value.projects.firstOrNull { it.projectId == id } }
        if (project == null) {
            _uiState.update {
                it.copy(
                    selectedProjectId = null,
                    editorVocalPeaks = emptyList(),
                    editorBgmPeaks = emptyList(),
                    mixVocalGainDb = 0.0,
                    mixBgmGainDb = 0.0,
                    mixAlignmentOffsetMs = 0.0,
                    mixOriginalVocalMix = 1.0,
                    mixUseCleanVocal = false,
                    mixVocalMuted = false,
                    mixBgmMuted = false,
                    soloTrack = AndroidSoloTrack.NONE,
                    mixTrimStartSec = 0.0,
                    mixTrimEndSec = null,
                    isComparingDryVocal = false,
                    polishResult = null,
                    lastExportPath = null,
                    lastExportDurationMs = null,
                    lastExportSummary = null,
                    lastVinylExportPath = null,
                )
            }
            return
        }

        val trimStartSec = (project.trimStartMs / 1_000.0).coerceAtLeast(0.0)
        val trimEndSec = project.trimEndMs?.let { (it / 1_000.0).coerceAtLeast(0.0) }
        _uiState.update {
            it.copy(
                selectedProjectId = project.projectId,
                mixVocalGainDb = project.vocalGainDb,
                mixBgmGainDb = project.bgmGainDb,
                mixAlignmentOffsetMs = project.alignmentOffsetMs,
                mixOriginalVocalMix = project.originalVocalMix.coerceIn(0.0, 1.0),
                mixUseCleanVocal = project.useCleanVocal && project.hasCleanVocal,
                mixVocalMuted = false,
                mixBgmMuted = false,
                soloTrack = AndroidSoloTrack.NONE,
                mixTrimStartSec = trimStartSec,
                mixTrimEndSec = trimEndSec,
                polishConfig = project.polishConfig,
                isComparingDryVocal = false,
                polishResult = null,
                lastExportPath = null,
                lastExportDurationMs = null,
                lastExportSummary = null,
                lastVinylExportPath = null,
            )
        }
        mixPlayer.setTrimRange(trimStartSec, trimEndSec)
        loadSelectedProjectIntoPlayer(project)
    }

    private fun refreshEditorWaveforms(project: ProjectSummary) {
        waveformPeaksJob?.cancel()
        val bundleDir = File(project.bundlePath)
        val comparingDry = _uiState.value.isComparingDryVocal
        val vocalFile = activeVocalFile(bundleDir, project, comparingDry)
        val (bgmFile, _, _) = activeBgmFiles(bundleDir, project, comparingDry)
        val targetId = project.projectId
        waveformPeaksJob = viewModelScope.launch {
            val (vPeaks, bPeaks) = withContext(Dispatchers.IO) {
                val vp = WavFloatIo.extractWaveformPeaks(vocalFile, 108)
                val bp = if (project.hasBgm && bgmFile != null) {
                    WavFloatIo.extractWaveformPeaks(bgmFile, 108)
                } else {
                    emptyList()
                }
                vp to bp
            }
            if (_uiState.value.selectedProjectId == targetId) {
                _uiState.update { it.copy(editorVocalPeaks = vPeaks, editorBgmPeaks = bPeaks) }
            }
        }
    }

    private fun loadSelectedProjectIntoPlayer(project: ProjectSummary) {
        val bundleDir = File(project.bundlePath)
        val state = _uiState.value
        val vocalFile = activeVocalFile(bundleDir, project, state.isComparingDryVocal)
        val (bgmFile, bgmInstFile, mixGlue) = activeBgmFiles(bundleDir, project, state.isComparingDryVocal)
        refreshEditorWaveforms(project)
        viewModelScope.launch(Dispatchers.IO) {
            mixPlayer.load(
                vocalFile = vocalFile,
                bgmFile = bgmFile,
                bgmInstFile = bgmInstFile,
                alignmentOffsetMs = project.alignmentOffsetMs,
                originalVocalMix = project.originalVocalMix.toFloat(),
                mixGlue = mixGlue,
            )
            applyMixGains()
        }
    }

    private fun activeBgmFiles(
        bundleDir: File,
        project: ProjectSummary,
        comparingDry: Boolean,
    ): Triple<File?, File?, Float> {
        if (!project.hasBgm) return Triple(null, null, 0f)
        val rawFile = File(bundleDir, "bgm_raw.wav")
        val instFile = if (project.hasBgmInstrumental) {
            File(bundleDir, "render_cache/bgm_inst.wav")
        } else {
            null
        }
        val glue = project.polishConfig.mixGlue
        val useGlued = !comparingDry && project.usePolishedVocal && project.hasPolishedVocal && glue > 0.001f
        if (!useGlued) return Triple(rawFile, instFile, 0f)
        val gluedRaw = File(bundleDir, "render_cache/bgm_raw_glued.wav")
        val effRaw = if (gluedRaw.isFile && gluedRaw.length() > 44L) gluedRaw else rawFile
        val effInst = instFile?.let {
            val gluedInst = File(bundleDir, "render_cache/bgm_inst_glued.wav")
            if (gluedInst.isFile && gluedInst.length() > 44L) gluedInst else it
        }
        return Triple(effRaw, effInst, glue)
    }

    private fun activeVocalFile(
        bundleDir: File,
        project: ProjectSummary,
        comparingDry: Boolean,
    ): File {
        if (!comparingDry && project.usePolishedVocal && project.hasPolishedVocal) {
            val polished = File(bundleDir, "render_cache/vocal_polished.wav")
            if (polished.isFile && polished.length() > 44L) return polished
        }
        if (project.useCleanVocal && project.hasCleanVocal) {
            val clean = File(bundleDir, "render_cache/vocal_clean.wav")
            if (clean.isFile && clean.length() > 44L) return clean
        }
        return File(bundleDir, "vocal_raw.wav")
    }

    fun togglePlayback() {
        if (_uiState.value.playback.isPlaying) {
            mixPlayer.pause()
        } else {
            if (_uiState.value.telemetry.isRecording) {
                setError(i18n.str(R.string.msg_playback_blocked_recording))
                return
            }
            captureService?.stopLevelPreview()
            applyMixGains()
            mixPlayer.play()
        }
    }

    fun stopPlayback() {
        mixPlayer.stop()
    }

    fun seekPlayback(seconds: Double) {
        mixPlayer.seek(seconds)
    }

    fun updateTrimRange(startSec: Double, endSec: Double?, commit: Boolean) {
        val project = _uiState.value.selectedProject ?: return
        val fallbackDur = maxOf(project.vocalDurationMs, project.bgmDurationMs).toDouble() / 1_000.0
        val dur = maxOf(_uiState.value.playback.durationSec, fallbackDur)
        if (dur <= 0.2) return
        val minSpan = minOf(0.25, dur)
        val clampedStart = (if (startSec.isFinite()) startSec else 0.0).coerceIn(0.0, (dur - minSpan).coerceAtLeast(0.0))
        val clampedEnd = endSec?.let { raw ->
            val safe = if (raw.isFinite()) raw else dur
            safe.coerceIn(minOf(dur, clampedStart + minSpan), dur)
        }
        val normalizedStart = if (clampedStart <= 0.01) 0.0 else clampedStart
        val normalizedEnd = if (clampedEnd != null && clampedEnd < dur - 0.01) clampedEnd else null

        _uiState.update {
            it.copy(
                mixTrimStartSec = normalizedStart,
                mixTrimEndSec = normalizedEnd,
            )
        }
        mixPlayer.setTrimRange(normalizedStart, normalizedEnd)

        val effectiveEnd = normalizedEnd ?: dur
        val curTime = _uiState.value.playback.currentTimeSec
        if (curTime < normalizedStart || curTime > effectiveEnd) {
            mixPlayer.seek(normalizedStart)
        }

        trimSaveDebounceJob?.cancel()
        if (commit) {
            persistSelectedProjectTrim(project.bundlePath, normalizedStart, normalizedEnd)
        } else {
            trimSaveDebounceJob = viewModelScope.launch {
                delay(300L)
                persistSelectedProjectTrim(project.bundlePath, normalizedStart, normalizedEnd)
            }
        }
    }

    fun resetTrimRange() {
        updateTrimRange(startSec = 0.0, endSec = null, commit = true)
    }

    fun previewTrimRange() {
        mixPlayer.seek(_uiState.value.mixTrimStartSec)
        if (!_uiState.value.playback.isPlaying) {
            togglePlayback()
        }
    }

    private fun persistSelectedProjectTrim(bundlePath: String, startSec: Double, endSec: Double?) {
        val startMs = round(startSec * 1_000.0).coerceAtLeast(0.0)
        val endMs = endSec?.let { round(it * 1_000.0).coerceAtLeast(startMs + 200.0) }
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatchingCancellable {
                    saveProjectTrim(
                        bundlePath = bundlePath,
                        trimStartMs = startMs,
                        trimEndMs = endMs,
                    )
                }
            }
            res.onSuccess { updated ->
                replaceProjectInState(updated)
            }
        }
    }

    fun updateMixVocalGainDb(db: Double) {
        val rounded = round(db.coerceIn(-24.0, 18.0) * 2.0) / 2.0
        _uiState.update { it.copy(mixVocalGainDb = rounded) }
        applyMixGains()
    }

    fun updateMixBgmGainDb(db: Double) {
        val rounded = round(db.coerceIn(-24.0, 18.0) * 2.0) / 2.0
        _uiState.update { it.copy(mixBgmGainDb = rounded) }
        applyMixGains()
    }

    fun updateMixAlignmentOffsetMs(ms: Double) {
        val clamped = round(ms.coerceIn(-600.0, 600.0))
        _uiState.update { it.copy(mixAlignmentOffsetMs = clamped) }
        mixPlayer.setAlignmentOffsetMs(clamped)
    }

    fun updateMixOriginalVocalMix(value: Double) {
        val clamped = value.coerceIn(0.0, 1.0)
        _uiState.update { it.copy(mixOriginalVocalMix = clamped) }
        mixPlayer.setOriginalVocalMix(clamped.toFloat())
    }

    fun updateMixUseCleanVocal(useClean: Boolean) {
        val project = _uiState.value.selectedProject ?: return
        if (useClean && !project.hasCleanVocal) return
        _uiState.update { it.copy(mixUseCleanVocal = useClean) }
        viewModelScope.launch {
            val s = _uiState.value
            val res = withContext(Dispatchers.IO) {
                runCatchingCancellable {
                    saveProjectMix(
                        bundlePath = project.bundlePath,
                        vocalGainDb = s.mixVocalGainDb,
                        bgmGainDb = s.mixBgmGainDb,
                        alignmentOffsetMs = s.mixAlignmentOffsetMs,
                        originalVocalMix = s.mixOriginalVocalMix,
                        useCleanVocal = useClean,
                    )
                }
            }
            res.onSuccess { updated ->
                replaceProjectInState(updated)
                if (_uiState.value.selectedProjectId == updated.projectId) {
                    val bundleDir = File(updated.bundlePath)
                    val vocalFile = activeVocalFile(bundleDir, updated, _uiState.value.isComparingDryVocal)
                    val (bgmFile, bgmInstFile, mixGlue) = activeBgmFiles(bundleDir, updated, _uiState.value.isComparingDryVocal)
                    withContext(Dispatchers.IO) { mixPlayer.replaceTracks(vocalFile, bgmFile, bgmInstFile, mixGlue) }
                    if (_uiState.value.polishConfig?.enabled == true) {
                        renderVocalPolish(debounced = false)
                    }
                }
            }
        }
    }

    // MARK: - Offline ONNX AI Processing (Stem Separation & 3-Stage Clean Vocal)

    fun cancelActiveAiJob() {
        aiJob?.cancel()
        aiJob = null
        _uiState.update {
            it.copy(
                isSeparatingStem = false,
                isExtractingCleanVocal = false,
                isPolishing = false,
                aiJobProgress = 0f,
                aiJobStatusText = "",
            )
        }
        val cur = _uiState.value
        if (cur.editingProjectId != null) {
            cur.selectedProject?.let { loadSelectedProjectIntoPlayer(it) }
        }
        setInfo(i18n.str(R.string.msg_ai_job_cancelled))
    }

    fun separateSelectedProjectBgm() {
        val project = _uiState.value.selectedProject ?: return
        if (!project.hasBgm || _uiState.value.isSeparatingStem || _uiState.value.isExtractingCleanVocal) return
        val stemState = modelPackManager.status(AndroidModelPackCatalog.STEM_VOCAL_REMOVAL_ID)
        if (stemState !is AndroidModelPackState.Ready) {
            setError(i18n.str(R.string.msg_stem_model_required))
            return
        }
        mixPlayer.unload()
        aiJob?.cancel()
        aiJob = viewModelScope.launch {
            _uiState.update {
                it.copy(
                    isSeparatingStem = true,
                    aiJobProgress = 0.02f,
                    aiJobStatusText = i18n.str(R.string.msg_ai_preparing_stem),
                )
            }
            try {
                val updated = runStemSeparationInternal(project, stemState)
                replaceProjectInState(updated)
                if (_uiState.value.selectedProjectId == updated.projectId) {
                    _uiState.update { it.copy(mixOriginalVocalMix = 0.0) }
                    reloadActiveTracks(updated)
                    setInfo(i18n.str(R.string.msg_stem_separation_done))
                    if (_uiState.value.polishConfig?.enabled == true) {
                        renderVocalPolish(debounced = false)
                    }
                }
            } catch (_: CancellationException) {
                // handled cleanly
            } catch (err: Throwable) {
                if (_uiState.value.selectedProjectId == project.projectId) {
                    _uiState.value.selectedProject?.let { loadSelectedProjectIntoPlayer(it) }
                }
                val detail = err.message ?: i18n.str(R.string.msg_retry)
                setError(i18n.str(R.string.msg_stem_separation_failed_fmt, detail))
            } finally {
                _uiState.update { it.copy(isSeparatingStem = false, aiJobProgress = 0f, aiJobStatusText = "") }
                aiJob = null
            }
        }
    }

    fun extractCleanVocalForSelectedProject() {
        val project = _uiState.value.selectedProject ?: return
        if (_uiState.value.isSeparatingStem || _uiState.value.isExtractingCleanVocal) return
        val denoiseState = modelPackManager.status(AndroidModelPackCatalog.VOCAL_DENOISE_ID) as? AndroidModelPackState.Ready
        if (!project.hasBgm && denoiseState == null) {
            setError(i18n.str(R.string.msg_denoise_model_required))
            return
        }
        mixPlayer.unload()
        aiJob?.cancel()
        aiJob = viewModelScope.launch {
            _uiState.update {
                it.copy(
                    isExtractingCleanVocal = true,
                    aiJobProgress = 0.02f,
                    aiJobStatusText = i18n.str(R.string.msg_ai_preparing_clean_vocal),
                )
            }
            try {
                val outcome = runCleanVocalInternal(project)
                if (outcome.project != null) {
                    replaceProjectInState(outcome.project)
                    if (_uiState.value.selectedProjectId == outcome.project.projectId) {
                        _uiState.update { it.copy(mixUseCleanVocal = true) }
                        reloadActiveTracks(outcome.project)
                        setInfo(outcome.summary)
                        if (_uiState.value.polishConfig?.enabled == true) {
                            renderVocalPolish(debounced = false)
                        }
                    }
                } else if (_uiState.value.selectedProjectId == project.projectId) {
                    _uiState.value.selectedProject?.let { loadSelectedProjectIntoPlayer(it) }
                    setInfo(outcome.summary)
                }
            } catch (_: CancellationException) {
                // handled cleanly
            } catch (err: Throwable) {
                if (_uiState.value.selectedProjectId == project.projectId) {
                    _uiState.value.selectedProject?.let { loadSelectedProjectIntoPlayer(it) }
                }
                val detail = err.message ?: i18n.str(R.string.msg_retry)
                setError(i18n.str(R.string.msg_clean_vocal_failed_fmt, detail))
            } finally {
                _uiState.update { it.copy(isExtractingCleanVocal = false, aiJobProgress = 0f, aiJobStatusText = "") }
                aiJob = null
            }
        }
    }

    fun runOneClickOptimizeSelectedProject() {
        val initial = _uiState.value.selectedProject ?: return
        if (_uiState.value.isSeparatingStem || _uiState.value.isExtractingCleanVocal || _uiState.value.isPolishing) return
        mixPlayer.unload()
        aiJob?.cancel()
        aiJob = viewModelScope.launch {
            try {
                var current = initial
                val stemState = modelPackManager.status(AndroidModelPackCatalog.STEM_VOCAL_REMOVAL_ID) as? AndroidModelPackState.Ready
                val denoiseState = modelPackManager.status(AndroidModelPackCatalog.VOCAL_DENOISE_ID) as? AndroidModelPackState.Ready

                if (current.hasBgm && !current.hasBgmInstrumental && stemState != null) {
                    _uiState.update {
                        it.copy(
                            isSeparatingStem = true,
                            aiJobProgress = 0.02f,
                            aiJobStatusText = i18n.str(R.string.msg_ai_step1_stem),
                        )
                    }
                    current = runStemSeparationInternal(current, stemState)
                    replaceProjectInState(current)
                    if (_uiState.value.selectedProjectId == current.projectId) {
                        _uiState.update { it.copy(isSeparatingStem = false, mixOriginalVocalMix = 0.0) }
                    } else {
                        _uiState.update { it.copy(isSeparatingStem = false) }
                    }
                }

                if (!current.hasCleanVocal && (denoiseState != null || current.hasBgm)) {
                    _uiState.update {
                        it.copy(
                            isExtractingCleanVocal = true,
                            aiJobProgress = 0.02f,
                            aiJobStatusText = i18n.str(R.string.msg_ai_step2_clean),
                        )
                    }
                    val cleanOut = runCleanVocalInternal(current)
                    if (cleanOut.project != null) {
                        current = cleanOut.project
                        replaceProjectInState(current)
                        if (_uiState.value.selectedProjectId == current.projectId) {
                            _uiState.update { it.copy(mixUseCleanVocal = true) }
                        }
                    }
                    _uiState.update { it.copy(isExtractingCleanVocal = false) }
                }

                if (_uiState.value.selectedProjectId != current.projectId) return@launch

                _uiState.update {
                    it.copy(
                        aiJobProgress = 0.9f,
                        aiJobStatusText = i18n.str(R.string.msg_ai_step3_polish),
                    )
                }
                val basePreset = _uiState.value.defaultPolishPreset
                val existingCfg = _uiState.value.polishConfig ?: current.polishConfig
                val polishCfg = if (existingCfg.enabled) existingCfg else presetDefaultVocalPolishConfig(basePreset).copy(enabled = true)
                _uiState.update { it.copy(isPolishing = true, polishConfig = polishCfg) }
                val polishRes = renderPolishWithOptionalVoxGlue(
                    project = current,
                    config = polishCfg,
                    useCleanVocal = current.hasCleanVocal && _uiState.value.mixUseCleanVocal,
                )
                val vGain = polishRes.recommendedVocalGainDb
                val bGain = if (polishRes.summary.hasBgm) polishRes.recommendedBgmGainDb else polishRes.summary.bgmGainDb
                val saved = withContext(Dispatchers.IO) {
                    saveProjectMix(
                        bundlePath = polishRes.summary.bundlePath,
                        vocalGainDb = vGain,
                        bgmGainDb = bGain,
                        alignmentOffsetMs = _uiState.value.mixAlignmentOffsetMs,
                        originalVocalMix = if (polishRes.summary.hasBgmInstrumental) 0.0 else _uiState.value.mixOriginalVocalMix,
                        useCleanVocal = polishRes.summary.hasCleanVocal && _uiState.value.mixUseCleanVocal,
                    )
                }
                replaceProjectInState(saved)
                if (_uiState.value.selectedProjectId == saved.projectId) {
                    _uiState.update {
                        it.copy(
                            isPolishing = false,
                            polishConfig = saved.polishConfig,
                            polishResult = polishRes,
                            mixVocalGainDb = saved.vocalGainDb,
                            mixBgmGainDb = saved.bgmGainDb,
                            mixOriginalVocalMix = saved.originalVocalMix,
                            mixUseCleanVocal = saved.useCleanVocal,
                            isComparingDryVocal = false,
                        )
                    }
                    reloadActiveTracks(saved)
                    setInfo(i18n.str(R.string.msg_one_click_optimize_done))
                } else {
                    _uiState.update { it.copy(isPolishing = false) }
                }
            } catch (_: CancellationException) {
                // handled cleanly
            } catch (err: Throwable) {
                if (_uiState.value.selectedProjectId == initial.projectId) {
                    _uiState.value.selectedProject?.let { loadSelectedProjectIntoPlayer(it) }
                }
                val detail = err.message ?: i18n.str(R.string.msg_retry)
                setError(i18n.str(R.string.msg_one_click_optimize_failed_fmt, detail))
            } finally {
                _uiState.update {
                    it.copy(
                        isSeparatingStem = false,
                        isExtractingCleanVocal = false,
                        isPolishing = false,
                        aiJobProgress = 0f,
                        aiJobStatusText = "",
                    )
                }
                aiJob = null
            }
        }
    }

    private suspend fun runStemSeparationInternal(
        project: ProjectSummary,
        stemState: AndroidModelPackState.Ready,
    ): ProjectSummary = inferenceMutex.withLock {
        val bundleDir = File(project.bundlePath)
        val bgmRaw = File(bundleDir, "bgm_raw.wav")
        val renderCache = File(bundleDir, "render_cache").apply { mkdirs() }
        val outputFile = File(renderCache, "bgm_inst.wav")
        withContext(Dispatchers.IO) {
            OnnxStemSeparator.separateInstrumental(
                inputWav = bgmRaw,
                outputStereo48kWav = outputFile,
                modelFile = stemState.modelFile,
                configFile = stemState.configFile,
                i18n = i18n,
            ) { p, msg ->
                _uiState.update { it.copy(aiJobProgress = p, aiJobStatusText = msg) }
            }
            val reloaded = loadProject(project.bundlePath)
            saveProjectMix(
                bundlePath = project.bundlePath,
                vocalGainDb = _uiState.value.mixVocalGainDb,
                bgmGainDb = _uiState.value.mixBgmGainDb,
                alignmentOffsetMs = _uiState.value.mixAlignmentOffsetMs,
                originalVocalMix = 0.0,
                useCleanVocal = reloaded.useCleanVocal,
            )
        }
    }

    private data class CleanVocalOutcome(val project: ProjectSummary?, val summary: String)

    private suspend fun runCleanVocalInternal(project: ProjectSummary): CleanVocalOutcome = inferenceMutex.withLock {
        val bundleDir = File(project.bundlePath)
        val vocalRaw = File(bundleDir, "vocal_raw.wav")
        val bgmRaw = File(bundleDir, "bgm_raw.wav")
        val renderCache = File(bundleDir, "render_cache").apply { mkdirs() }
        val outputFile = File(renderCache, "vocal_clean.wav")
        val tmpAec = File(renderCache, ".vocal_aec.${System.nanoTime()}.wav")
        val tmpMdx = File(renderCache, ".vocal_mdx.${System.nanoTime()}.wav")

        val useAiResidual = _uiState.value.echoUseAiResidualCleanup
        val stemState = if (useAiResidual) {
            modelPackManager.status(AndroidModelPackCatalog.STEM_VOCAL_REMOVAL_ID) as? AndroidModelPackState.Ready
        } else null
        val denoiseState = if (useAiResidual || !project.hasBgm) {
            modelPackManager.status(AndroidModelPackCatalog.VOCAL_DENOISE_ID) as? AndroidModelPackState.Ready
        } else null

        return@withLock withContext(Dispatchers.IO) {
            try {
                // Case A: vocal-only recording -> direct DeepFilterNet3
                if (!project.hasBgm) {
                    val df = denoiseState ?: return@withContext CleanVocalOutcome(
                        null,
                        i18n.str(R.string.msg_enable_dfnet3_first),
                    )
                    OnnxDeepFilterNet3Enhancer.enhanceVocal(
                        inputMonoWav = vocalRaw,
                        outputMono48kWav = outputFile,
                        modelFile = df.modelFile,
                        configFile = df.configFile,
                        i18n = i18n,
                    ) { p, msg ->
                        _uiState.update { it.copy(aiJobProgress = p, aiJobStatusText = msg) }
                    }
                    val saved = saveProjectMix(
                        bundlePath = project.bundlePath,
                        vocalGainDb = _uiState.value.mixVocalGainDb,
                        bgmGainDb = _uiState.value.mixBgmGainDb,
                        alignmentOffsetMs = _uiState.value.mixAlignmentOffsetMs,
                        originalVocalMix = _uiState.value.mixOriginalVocalMix,
                        useCleanVocal = true,
                    )
                    return@withContext CleanVocalOutcome(saved, i18n.str(R.string.msg_clean_vocal_dfnet_done))
                }

                // Case B: accompaniment recording -> Stage 1 AEC
                val hasNeural = stemState != null || denoiseState != null
                val stage1Out = if (hasNeural) tmpAec else outputFile
                val aecRes = AndroidOfflineEchoCanceller.cancelEcho(
                    vocalWav = vocalRaw,
                    bgmWav = bgmRaw,
                    outputMono48kWav = stage1Out,
                    i18n = i18n,
                    hintDelayMs = -project.alignmentOffsetMs,
                    preserveNaturalResidualForNeuralStage = hasNeural,
                ) { p, msg ->
                    val scaled = p * if (hasNeural) 0.30f else 1f
                    _uiState.update { it.copy(aiJobProgress = scaled, aiJobStatusText = msg) }
                }

                if (!aecRes.detectedBleed) {
                    if (denoiseState != null) {
                        OnnxDeepFilterNet3Enhancer.enhanceVocal(
                            inputMonoWav = vocalRaw,
                            outputMono48kWav = outputFile,
                            modelFile = denoiseState.modelFile,
                            configFile = denoiseState.configFile,
                            i18n = i18n,
                        ) { p, msg ->
                            val scaled = 0.25f + p * 0.75f
                            _uiState.update { it.copy(aiJobProgress = scaled, aiJobStatusText = msg) }
                        }
                        val saved = saveProjectMix(
                            bundlePath = project.bundlePath,
                            vocalGainDb = _uiState.value.mixVocalGainDb,
                            bgmGainDb = _uiState.value.mixBgmGainDb,
                            alignmentOffsetMs = _uiState.value.mixAlignmentOffsetMs,
                            originalVocalMix = _uiState.value.mixOriginalVocalMix,
                            useCleanVocal = true,
                        )
                        return@withContext CleanVocalOutcome(saved, i18n.str(R.string.msg_clean_vocal_no_bleed_dfnet_done))
                    }
                    val zText = String.format(Locale.US, "%.1f", aecRes.peakZScore)
                    return@withContext CleanVocalOutcome(
                        null,
                        i18n.str(R.string.msg_clean_vocal_no_bleed_kept_fmt, zText),
                    )
                }

                var currentFile = tmpAec
                val stagesUsed = mutableListOf(i18n.str(R.string.stage_aec))

                // Stage 2: ONNX MDX-Net removes residual accompaniment bleed
                if (stemState != null) {
                    val dest = if (denoiseState != null) tmpMdx else outputFile
                    OnnxStemSeparator.extractVocalRemovingInstrumental(
                        inputWav = currentFile,
                        outputMono48kWav = dest,
                        modelFile = stemState.modelFile,
                        configFile = stemState.configFile,
                        i18n = i18n,
                    ) { p, msg ->
                        val base = 0.30f
                        val span = if (denoiseState != null) 0.42f else 0.70f
                        _uiState.update { it.copy(aiJobProgress = base + p * span, aiJobStatusText = msg) }
                    }
                    currentFile = dest
                    stagesUsed.add(i18n.str(R.string.stage_mdx_residual))
                }

                // Stage 3: ONNX DeepFilterNet3 48 kHz denoise
                if (denoiseState != null) {
                    OnnxDeepFilterNet3Enhancer.enhanceVocal(
                        inputMonoWav = currentFile,
                        outputMono48kWav = outputFile,
                        modelFile = denoiseState.modelFile,
                        configFile = denoiseState.configFile,
                        i18n = i18n,
                    ) { p, msg ->
                        val base = if (stemState != null) 0.72f else 0.30f
                        _uiState.update { it.copy(aiJobProgress = base + p * (1f - base), aiJobStatusText = msg) }
                    }
                    currentFile = outputFile
                    stagesUsed.add(i18n.str(R.string.stage_dfnet3))
                }

                if (currentFile != outputFile && currentFile.isFile) {
                    currentFile.copyTo(outputFile, overwrite = true)
                }

                val saved = saveProjectMix(
                    bundlePath = project.bundlePath,
                    vocalGainDb = _uiState.value.mixVocalGainDb,
                    bgmGainDb = _uiState.value.mixBgmGainDb,
                    alignmentOffsetMs = _uiState.value.mixAlignmentOffsetMs,
                    originalVocalMix = _uiState.value.mixOriginalVocalMix,
                    useCleanVocal = true,
                )
                CleanVocalOutcome(
                    saved,
                    i18n.str(R.string.msg_clean_vocal_stages_done_fmt, stagesUsed.joinToString(" → ")),
                )
            } finally {
                tmpAec.delete()
                tmpMdx.delete()
            }
        }
    }

    private suspend fun reloadActiveTracks(project: ProjectSummary) {
        val bundleDir = File(project.bundlePath)
        val comparingDry = _uiState.value.isComparingDryVocal
        val vocalFile = activeVocalFile(bundleDir, project, comparingDry)
        val (bgmFile, bgmInstFile, mixGlue) = activeBgmFiles(bundleDir, project, comparingDry)
        refreshEditorWaveforms(project)
        withContext(Dispatchers.IO) {
            mixPlayer.replaceTracks(vocalFile, bgmFile, bgmInstFile, mixGlue)
            mixPlayer.setOriginalVocalMix(_uiState.value.mixOriginalVocalMix.toFloat())
        }
    }

    fun commitMixChangesSilently(refreshPolishIfAlignedChanged: Boolean = false) {
        val project = _uiState.value.selectedProject ?: return
        val s = _uiState.value
        val prevAlignment = project.alignmentOffsetMs
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatchingCancellable {
                    saveProjectMix(
                        bundlePath = project.bundlePath,
                        vocalGainDb = s.mixVocalGainDb,
                        bgmGainDb = s.mixBgmGainDb,
                        alignmentOffsetMs = s.mixAlignmentOffsetMs,
                        originalVocalMix = s.mixOriginalVocalMix,
                        useCleanVocal = s.mixUseCleanVocal && project.hasCleanVocal,
                    )
                }
            }
            res.onSuccess { updated ->
                replaceProjectInState(updated)
                if (refreshPolishIfAlignedChanged &&
                    _uiState.value.polishConfig?.enabled == true &&
                    abs(updated.alignmentOffsetMs - prevAlignment) >= 0.5
                ) {
                    renderVocalPolish(debounced = true)
                }
            }
        }
    }

    fun toggleVocalMute() {
        _uiState.update { it.copy(mixVocalMuted = !it.mixVocalMuted) }
        applyMixGains()
    }

    fun toggleBgmMute() {
        _uiState.update { it.copy(mixBgmMuted = !it.mixBgmMuted) }
        applyMixGains()
    }

    fun toggleSolo(track: AndroidSoloTrack) {
        _uiState.update { it.copy(soloTrack = if (it.soloTrack == track) AndroidSoloTrack.NONE else track) }
        applyMixGains()
    }

    private fun applyMixGains() {
        val s = _uiState.value
        val hasBgm = s.selectedProject?.hasBgm == true
        val vocalAudible = when (s.soloTrack) {
            AndroidSoloTrack.NONE -> !s.mixVocalMuted
            AndroidSoloTrack.VOCAL -> true
            AndroidSoloTrack.BGM -> false
        }
        val bgmAudible = hasBgm && when (s.soloTrack) {
            AndroidSoloTrack.NONE -> !s.mixBgmMuted
            AndroidSoloTrack.VOCAL -> false
            AndroidSoloTrack.BGM -> true
        }
        val vLin = if (vocalAudible) WavFloatIo.dbToLinear(s.mixVocalGainDb) else 0f
        val bLin = if (bgmAudible) WavFloatIo.dbToLinear(s.mixBgmGainDb) else 0f
        mixPlayer.setGains(vLin, bLin)
    }

    fun saveSelectedMix() {
        val project = _uiState.value.selectedProject ?: return
        val s = _uiState.value
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatchingCancellable {
                    saveProjectMix(
                        bundlePath = project.bundlePath,
                        vocalGainDb = s.mixVocalGainDb,
                        bgmGainDb = s.mixBgmGainDb,
                        alignmentOffsetMs = s.mixAlignmentOffsetMs,
                        originalVocalMix = s.mixOriginalVocalMix,
                        useCleanVocal = s.mixUseCleanVocal && project.hasCleanVocal,
                    )
                }
            }
            res.onSuccess { updated ->
                replaceProjectInState(updated)
                setInfo(i18n.str(R.string.msg_mix_saved))
            }.onFailure { err ->
                setError(
                    if (err is BridgeException) describeBridgeException(err) else i18n.str(R.string.msg_mix_save_failed),
                )
            }
        }
    }

    fun renameSelectedProject(newName: String) {
        val project = _uiState.value.selectedProject ?: return
        val trimmed = newName.trim()
        if (trimmed.isEmpty()) {
            setError(i18n.str(R.string.msg_rename_empty))
            return
        }
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatchingCancellable { renameProject(project.bundlePath, trimmed) }
            }
            res.onSuccess { updated ->
                replaceProjectInState(updated)
                setInfo(i18n.str(R.string.msg_rename_done))
            }.onFailure { err ->
                setError(
                    if (err is BridgeException) describeBridgeException(err) else i18n.str(R.string.msg_rename_failed),
                )
            }
        }
    }

    fun deleteSelectedProject() {
        val project = _uiState.value.selectedProject ?: return
        polishJob?.cancel()
        polishDebounceJob?.cancel()
        aiJob?.cancel()
        aiJob = null
        _uiState.update {
            it.copy(
                isSeparatingStem = false,
                isExtractingCleanVocal = false,
                isPolishing = false,
                aiJobProgress = 0f,
                aiJobStatusText = "",
            )
        }
        mixPlayer.unload()
        viewModelScope.launch {
            val deleted = withContext(Dispatchers.IO) {
                File(project.bundlePath).deleteRecursively()
            }
            if (deleted) {
                _uiState.update { it.copy(editingProjectId = null) }
                reloadProjects()
                setInfo(i18n.str(R.string.msg_delete_done))
            } else {
                setError(i18n.str(R.string.msg_delete_failed))
            }
        }
    }

    // MARK: - Vocal Engine v2 Auto-Tune & Studio Polish

    fun selectPolishPreset(preset: VocalPolishPreset?) {
        val project = _uiState.value.selectedProject ?: return
        if (preset == null) {
            val base = (_uiState.value.polishConfig ?: project.polishConfig).copy(enabled = false)
            _uiState.update { it.copy(polishConfig = base, isComparingDryVocal = false) }
            persistPolishToggle(project, base)
            return
        }
        val current = _uiState.value.polishConfig ?: project.polishConfig
        val updated = presetDefaultVocalPolishConfig(preset).copy(
            enabled = true,
            keyRoot = current.keyRoot,
            scale = current.scale,
            keyManual = current.keyManual,
            noteEdits = current.noteEdits,
        )
        _uiState.update { it.copy(polishConfig = updated, isComparingDryVocal = false) }
        renderVocalPolish(debounced = false)
    }

    fun updatePolishSlider(transform: (VocalPolishConfig) -> VocalPolishConfig) {
        val current = _uiState.value.polishConfig ?: return
        val updated = transform(current).copy(enabled = true, preset = VocalPolishPreset.CUSTOM)
        _uiState.update { it.copy(polishConfig = updated, isComparingDryVocal = false) }
        renderVocalPolish(debounced = true)
    }

    fun updatePolishKey(keyRoot: UByte?, scale: MusicalScale, manual: Boolean) {
        val current = _uiState.value.polishConfig ?: return
        val updated = current.copy(
            enabled = true,
            keyRoot = keyRoot,
            scale = scale,
            keyManual = manual,
        )
        _uiState.update { it.copy(polishConfig = updated, isComparingDryVocal = false) }
        renderVocalPolish(debounced = false)
    }

    fun updateNoteEdit(noteId: UInt, semitoneOffset: Int, mode: NoteEditMode) {
        val current = _uiState.value.polishConfig ?: return
        val clamped = semitoneOffset.coerceIn(-24, 24)
        val filtered = current.noteEdits.filterNot { it.noteId == noteId }.toMutableList()
        if (clamped != 0 || mode != NoteEditMode.AUTO) {
            filtered.add(NoteEdit(noteId = noteId, semitoneOffset = clamped, mode = mode))
        }
        val updated = current.copy(enabled = true, noteEdits = filtered)
        _uiState.update { it.copy(polishConfig = updated, isComparingDryVocal = false) }
        renderVocalPolish(debounced = true)
    }

    fun resetAllNoteEdits() {
        val current = _uiState.value.polishConfig ?: return
        val updated = current.copy(noteEdits = emptyList())
        _uiState.update { it.copy(polishConfig = updated) }
        if (updated.enabled) {
            renderVocalPolish(debounced = false)
        }
    }

    fun toggleDryCompare() {
        val project = _uiState.value.selectedProject ?: return
        val next = !_uiState.value.isComparingDryVocal
        _uiState.update { it.copy(isComparingDryVocal = next) }
        val bundleDir = File(project.bundlePath)
        val file = activeVocalFile(bundleDir, project, next)
        val (bgmFile, bgmInstFile, mixGlue) = activeBgmFiles(bundleDir, project, next)
        viewModelScope.launch(Dispatchers.IO) {
            mixPlayer.replaceTracks(file, bgmFile, bgmInstFile, mixGlue)
        }
    }

    fun applyAutoBalance() {
        val res = _uiState.value.polishResult ?: return
        updateMixVocalGainDb(res.recommendedVocalGainDb)
        if (_uiState.value.selectedProject?.hasBgm == true) {
            updateMixBgmGainDb(res.recommendedBgmGainDb)
        }
        setInfo(i18n.str(R.string.msg_auto_balance_applied_fmt, formatSignedDb(res.recommendedVocalGainDb)))
    }

    fun ensureNotesAnalyzedForEditor() {
        if (_uiState.value.polishResult != null || _uiState.value.isPolishing) return
        val current = _uiState.value.polishConfig ?: return
        if (!current.enabled) {
            _uiState.update { it.copy(polishConfig = current.copy(enabled = true)) }
        }
        renderVocalPolish(debounced = false)
    }

    private fun persistPolishToggle(project: ProjectSummary, config: VocalPolishConfig) {
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatchingCancellable { saveProjectVocalPolishState(project.bundlePath, config) }
            }
            res.onSuccess { updated ->
                replaceProjectInState(updated)
                if (_uiState.value.selectedProjectId == updated.projectId) {
                    val bundleDir = File(updated.bundlePath)
                    val file = activeVocalFile(bundleDir, updated, false)
                    val (bgmFile, bgmInstFile, mixGlue) = activeBgmFiles(bundleDir, updated, false)
                    withContext(Dispatchers.IO) { mixPlayer.replaceTracks(file, bgmFile, bgmInstFile, mixGlue) }
                }
            }
        }
    }

    private fun preferredReadyVoxGluePack(useCleanVocal: Boolean): AndroidModelPackState.Ready? {
        val ids = if (useCleanVocal) {
            listOf(
                AndroidModelPackCatalog.VOXGLUE_DFNET3_ID,
                AndroidModelPackCatalog.VOXGLUE_GENERAL_ID,
            )
        } else {
            listOf(
                AndroidModelPackCatalog.VOXGLUE_GENERAL_ID,
                AndroidModelPackCatalog.VOXGLUE_DFNET3_ID,
            )
        }
        for (id in ids) {
            val state = modelPackManager.status(id)
            if (state is AndroidModelPackState.Ready) return state
        }
        return null
    }

    private suspend fun renderPolishWithOptionalVoxGlue(
        project: ProjectSummary,
        config: VocalPolishConfig,
        useCleanVocal: Boolean,
    ): VocalPolishResult {
        val fcpeReady = if (config.enabled) {
            modelPackManager.status(AndroidModelPackCatalog.PITCH_FCPE_ID) as? AndroidModelPackState.Ready
        } else {
            null
        }
        if (fcpeReady != null) {
            try {
                val job = withContext(Dispatchers.IO) {
                    prepareProjectFcpeJobBytes(
                        bundlePath = project.bundlePath,
                        useCleanVocal = useCleanVocal,
                    )
                }
                if (job.vocalWindowCount > 0u || job.refWindowCount > 0u) {
                    var vocalProbs = ByteArray(0)
                    var refProbs = ByteArray(0)
                    if (job.vocalWindowCount > 0u) {
                        vocalProbs = inferenceMutex.withLock {
                            withContext(Dispatchers.IO) {
                                OnnxFcpeEngine.predictProbsBytes(
                                    melF32Le = job.vocalMelF32Le,
                                    windowCount = job.vocalWindowCount.toInt(),
                                    modelFile = fcpeReady.modelFile,
                                    configFile = fcpeReady.configFile,
                                )
                            }
                        }
                    }
                    if (job.refWindowCount > 0u) {
                        refProbs = inferenceMutex.withLock {
                            withContext(Dispatchers.IO) {
                                OnnxFcpeEngine.predictProbsBytes(
                                    melF32Le = job.refMelF32Le,
                                    windowCount = job.refWindowCount.toInt(),
                                    modelFile = fcpeReady.modelFile,
                                    configFile = fcpeReady.configFile,
                                )
                            }
                        }
                    }
                    withContext(Dispatchers.IO) {
                        commitProjectFcpeF0Bytes(
                            bundlePath = project.bundlePath,
                            useCleanVocal = useCleanVocal,
                            vocalWindowCount = job.vocalWindowCount,
                            vocalProbsF32Le = vocalProbs,
                            refWindowCount = job.refWindowCount,
                            refProbsF32Le = refProbs,
                        )
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Throwable) {
                // Gracefully fall back to built-in YIN-Viterbi F0 tracking.
            }
        }
        val voxtuneReady = if (config.enabled) {
            modelPackManager.status(AndroidModelPackCatalog.PITCH_VOXTUNE_ID) as? AndroidModelPackState.Ready
        } else {
            null
        }
        if (voxtuneReady != null) {
            try {
                val vtCfg = VoxTuneOnnxConfig.loadOrDefault(voxtuneReady.configFile)
                val vtJob = withContext(Dispatchers.IO) {
                    prepareProjectVoxtuneJobBytesV2(
                        bundlePath = project.bundlePath,
                        config = config,
                        keySegments = emptyList(),
                        useCleanVocal = useCleanVocal,
                        requestedFeatureDim = vtCfg.featureDim.toUInt(),
                        requestedWindowFrames = vtCfg.windowFrames.toUInt(),
                        requestedOverlapFrames = vtCfg.overlapFrames.toUInt(),
                    )
                }
                if (vtJob.windowCount > 0u) {
                    val vtPred = inferenceMutex.withLock {
                        withContext(Dispatchers.IO) {
                            OnnxVoxTuneEngine.predictPitchBytes(
                                featuresF32Le = vtJob.featuresF32Le,
                                controlsF32Le = vtJob.controlsF32Le,
                                windowCount = vtJob.windowCount.toInt(),
                                modelFile = voxtuneReady.modelFile,
                                configFile = voxtuneReady.configFile,
                            )
                        }
                    }
                    withContext(Dispatchers.IO) {
                        commitProjectVoxtuneCurveBytes(
                            bundlePath = project.bundlePath,
                            config = config,
                            keySegments = emptyList(),
                            useCleanVocal = useCleanVocal,
                            curves = VoxTuneCurveInputBytes(
                                windowCount = vtPred.windowCount.toUInt(),
                                deltaCentsF32Le = vtPred.deltaCentsF32Le,
                                noteBoundaryProbsF32Le = vtPred.noteBoundaryProbsF32Le,
                                noteCenterDeltaCentsF32Le = vtPred.noteCenterDeltaCentsF32Le,
                            ),
                        )
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Throwable) {
                // Gracefully fall back to built-in pure-DSP pitch curve planner.
            }
        }
        val voxglueReady = if (
            project.hasBgm &&
            config.enabled &&
            config.mixGlue > 0.0001f &&
            project.sampleRateHz == SINGEE_SAMPLE_RATE_HZ.toUInt()
        ) {
            preferredReadyVoxGluePack(useCleanVocal)
        } else {
            null
        }
        if (voxglueReady != null) {
            try {
                val prepared = withContext(Dispatchers.IO) {
                    prepareProjectVoxglueJobBytes(
                        bundlePath = project.bundlePath,
                        config = config,
                        keySegments = emptyList(),
                        bgmLufsDb = null,
                        useCleanVocal = useCleanVocal,
                    )
                }
                if (prepared.windowCount > 0u) {
                    val curves = inferenceMutex.withLock {
                        withContext(Dispatchers.IO) {
                            OnnxVoxGlueEngine.predictCurvesBytes(
                                featuresF32Le = prepared.featuresF32Le,
                                windowCount = prepared.windowCount.toInt(),
                                modelFile = voxglueReady.modelFile,
                                configFile = voxglueReady.configFile,
                            )
                        }
                    }
                    return withContext(Dispatchers.IO) {
                        renderProjectVoxgluePolishBytes(
                            bundlePath = project.bundlePath,
                            config = config,
                            keySegments = emptyList(),
                            bgmLufsDb = null,
                            useCleanVocal = useCleanVocal,
                            curves = curves,
                        )
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Throwable) {
                // Gracefully fall back to built-in pure-DSP studio vocal chain.
            }
        }
        return withContext(Dispatchers.IO) {
            renderProjectVocalPolish(
                bundlePath = project.bundlePath,
                config = config,
                keySegments = emptyList(),
                bgmLufsDb = null,
                useCleanVocal = useCleanVocal,
            )
        }
    }

    private fun renderVocalPolish(debounced: Boolean) {
        val project = _uiState.value.selectedProject ?: return
        val config = _uiState.value.polishConfig ?: return
        polishDebounceJob?.cancel()
        polishDebounceJob = viewModelScope.launch {
            if (debounced) {
                delay(220L)
            }
            polishJob?.cancel()
            polishJob = launch {
                _uiState.update { it.copy(isPolishing = true) }
                val res = try {
                    Result.success(
                        renderPolishWithOptionalVoxGlue(
                            project = project,
                            config = config,
                            useCleanVocal = _uiState.value.mixUseCleanVocal && project.hasCleanVocal,
                        ),
                    )
                } catch (e: CancellationException) {
                    _uiState.update { it.copy(isPolishing = false) }
                    throw e
                } catch (err: Throwable) {
                    Result.failure(err)
                }
                _uiState.update { it.copy(isPolishing = false) }
                res.onSuccess { polishRes ->
                    replaceProjectInState(polishRes.summary)
                    if (_uiState.value.selectedProjectId == polishRes.summary.projectId) {
                        _uiState.update {
                            it.copy(
                                polishConfig = polishRes.summary.polishConfig,
                                polishResult = polishRes,
                            )
                        }
                        val bundleDir = File(polishRes.summary.bundlePath)
                        val comparingDry = _uiState.value.isComparingDryVocal
                        val file = activeVocalFile(bundleDir, polishRes.summary, comparingDry)
                        val (bgmFile, bgmInstFile, mixGlue) = activeBgmFiles(bundleDir, polishRes.summary, comparingDry)
                        withContext(Dispatchers.IO) { mixPlayer.replaceTracks(file, bgmFile, bgmInstFile, mixGlue) }
                    }
                }.onFailure { err ->
                    setError(
                        if (err is BridgeException) describeBridgeException(err) else i18n.str(R.string.msg_polish_render_failed),
                    )
                }
            }
        }
    }

    // MARK: - Export

    fun exportSelectedWav() {
        exportSelectedWavInternal(onShareReady = null)
    }

    fun exportAndShareSelectedWav(onShareReady: (String) -> Unit) {
        exportSelectedWavInternal(onShareReady = onShareReady)
    }

    private fun exportSelectedWavInternal(onShareReady: ((String) -> Unit)?) {
        val project = _uiState.value.selectedProject ?: return
        if (_uiState.value.isExporting) return
        val s = _uiState.value
        val fileStem = safeExportStem(displayProjectTitle(project, i18n), project.projectId)
        val outFile = File(exportsDir, "$fileStem.wav")

        val trimStartMs = round(s.mixTrimStartSec * 1_000.0).coerceAtLeast(0.0)
        val trimEndMs = s.mixTrimEndSec?.let { round(it * 1_000.0).coerceAtLeast(trimStartMs + 200.0) }

        _uiState.update {
            it.copy(
                isExporting = true,
                lastExportDurationMs = null,
                lastExportSummary = null,
                lastExportPath = null,
            )
        }
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatchingCancellable {
                    exportMixWav(
                        bundlePath = project.bundlePath,
                        outputWavPath = outFile.absolutePath,
                        request = ExportRequest(
                            vocalGainDb = if (s.mixVocalMuted) -60.0 else s.mixVocalGainDb,
                            bgmGainDb = s.mixBgmGainDb,
                            alignmentOffsetMs = s.mixAlignmentOffsetMs,
                            includeBgm = project.hasBgm && !s.mixBgmMuted,
                            originalVocalMix = s.mixOriginalVocalMix,
                            useCleanVocal = s.mixUseCleanVocal && project.hasCleanVocal,
                            usePolishedVocal = project.usePolishedVocal && project.hasPolishedVocal,
                            trimStartMs = trimStartMs,
                            trimEndMs = trimEndMs,
                        ),
                    )
                }
            }
            _uiState.update { it.copy(isExporting = false) }
            res.onSuccess { exported ->
                val durMs = exported.durationMs.toLong()
                val durText = formatDurationMs(durMs)
                _uiState.update {
                    it.copy(
                        lastExportPath = outFile.absolutePath,
                        lastExportDurationMs = durMs,
                        lastExportSummary = i18n.str(R.string.export_summary_wav_fmt, durText),
                    )
                }
                if (onShareReady != null) {
                    onShareReady(outFile.absolutePath)
                } else {
                    setInfo(i18n.str(R.string.msg_export_wav_done))
                }
            }.onFailure { err ->
                setError(
                    if (err is BridgeException) describeBridgeException(err) else i18n.str(R.string.msg_export_failed),
                )
            }
        }
    }

    fun cancelVinylExport() {
        vinylExportJob?.cancel()
        vinylExportJob = null
        _uiState.update { it.copy(isExportingVinyl = false, vinylExportProgress = 0f) }
    }

    fun exportVinylVideo(coverUri: Uri?, onShareReady: ((String) -> Unit)? = null) {
        val project = _uiState.value.selectedProject ?: return
        if (_uiState.value.isExporting || _uiState.value.isExportingVinyl) return
        val s = _uiState.value
        val displayTitle = displayProjectTitle(project, i18n)
        val fileStem = safeExportStem(displayTitle, project.projectId)
        val outMp4 = File(exportsDir, "$fileStem-vinyl.mp4")
        val trimStartMs = round(s.mixTrimStartSec * 1_000.0).coerceAtLeast(0.0)
        val trimEndMs = s.mixTrimEndSec?.let { round(it * 1_000.0).coerceAtLeast(trimStartMs + 200.0) }
        val appContext = getApplication<Application>()

        vinylExportJob?.cancel()
        _uiState.update {
            it.copy(
                isExportingVinyl = true,
                vinylExportProgress = 0.01f,
                lastVinylExportPath = null,
            )
        }
        vinylExportJob = viewModelScope.launch {
            val tempWav = File(appContext.cacheDir, "singee-vinyl-src-${System.nanoTime()}.wav")
            try {
                withContext(Dispatchers.IO) {
                    exportMixWav(
                        bundlePath = project.bundlePath,
                        outputWavPath = tempWav.absolutePath,
                        request = ExportRequest(
                            vocalGainDb = if (s.mixVocalMuted) -60.0 else s.mixVocalGainDb,
                            bgmGainDb = s.mixBgmGainDb,
                            alignmentOffsetMs = s.mixAlignmentOffsetMs,
                            includeBgm = project.hasBgm && !s.mixBgmMuted,
                            originalVocalMix = s.mixOriginalVocalMix,
                            useCleanVocal = s.mixUseCleanVocal && project.hasCleanVocal,
                            usePolishedVocal = project.usePolishedVocal && project.hasPolishedVocal,
                            trimStartMs = trimStartMs,
                            trimEndMs = trimEndMs,
                        ),
                    )
                    AndroidVinylVideoExporter.exportVinylVideo(
                        context = appContext,
                        audioWavFile = tempWav,
                        coverUri = coverUri,
                        title = displayTitle,
                        outputMp4File = outMp4,
                    ) { p ->
                        _uiState.update { cur -> cur.copy(vinylExportProgress = p) }
                    }
                }
                _uiState.update {
                    it.copy(
                        isExportingVinyl = false,
                        vinylExportProgress = 1f,
                        lastVinylExportPath = outMp4.absolutePath,
                    )
                }
                setInfo(i18n.str(R.string.msg_vinyl_export_done))
                onShareReady?.invoke(outMp4.absolutePath)
            } catch (_: CancellationException) {
                _uiState.update { it.copy(isExportingVinyl = false, vinylExportProgress = 0f) }
            } catch (_: Throwable) {
                _uiState.update { it.copy(isExportingVinyl = false, vinylExportProgress = 0f) }
                setError(i18n.str(R.string.msg_vinyl_export_failed))
            } finally {
                tempWav.delete()
                vinylExportJob = null
            }
        }
    }

    // MARK: - Helpers

    private fun startWaveSampler() {
        waveSamplerJob?.cancel()
        waveSamplerJob = viewModelScope.launch {
            while (true) {
                delay(60L)
                val s = _uiState.value
                val snap = s.telemetry
                if (!snap.isMonitoring && !snap.isRecording) continue
                val v = snap.vocalPeak.coerceIn(0f, 1f)
                val b = if (s.selectedMode != AccompanimentMode.EXTERNAL_MIX_VOCAL_ONLY) {
                    snap.bgmPeak.coerceIn(0f, 1f)
                } else {
                    0f
                }
                _uiState.update { cur ->
                    cur.copy(
                        vocalWaveHistory = (cur.vocalWaveHistory.drop(1) + v),
                        bgmWaveHistory = (cur.bgmWaveHistory.drop(1) + b),
                    )
                }
            }
        }
    }

    private fun replaceProjectInState(updated: ProjectSummary) {
        _uiState.update { cur ->
            val nextList = cur.projects.map { if (it.projectId == updated.projectId) updated else it }
            cur.copy(projects = nextList)
        }
    }

    private fun setInfo(message: String) {
        bannerDismissJob?.cancel()
        _uiState.update { it.copy(bannerMessage = message, bannerIsError = false) }
        bannerDismissJob = viewModelScope.launch {
            delay(3_500L)
            _uiState.update { it.copy(bannerMessage = null, bannerIsError = false) }
        }
    }

    private fun setError(message: String) {
        bannerDismissJob?.cancel()
        _uiState.update { it.copy(bannerMessage = message, bannerIsError = true) }
        bannerDismissJob = viewModelScope.launch {
            delay(5_500L)
            _uiState.update { it.copy(bannerMessage = null, bannerIsError = false) }
        }
    }

    private fun resolveDisplayName(context: Application, uri: Uri): String? {
        return runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        }.getOrNull()
    }

    private fun makeUniqueProjectId(): String {
        val fmt = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US)
        val base = "take-${fmt.format(Date())}"
        var candidate = base
        var idx = 1
        while (File(projectsDir, "$candidate.singee").exists()) {
            candidate = "$base-$idx"
            idx++
        }
        return candidate
    }

    private fun currentIso8601Utc(): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
        fmt.timeZone = TimeZone.getTimeZone("UTC")
        return fmt.format(Date())
    }

    private fun describeBridgeException(err: BridgeException): String =
        i18n.str(bridgeExceptionMessageRes(err))

    companion object {
        val PITCH_CLASS_NAMES = listOf("C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B")
        private val TAKE_ID_REGEX = Regex("""^take-(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})(?:-\d+)?$""")

        fun formatProjectTitle(
            displayName: String?,
            projectId: String,
            formatTakeTitle: (month: Int, day: Int, hour: String, min: String) -> String,
        ): String {
            val trimmed = displayName?.trim()
            if (!trimmed.isNullOrEmpty()) return trimmed
            val m = TAKE_ID_REGEX.matchEntire(projectId)
            if (m != null) {
                val month = m.groupValues[2].toIntOrNull() ?: return projectId
                val day = m.groupValues[3].toIntOrNull() ?: return projectId
                val hour = m.groupValues[4]
                val min = m.groupValues[5]
                return formatTakeTitle(month, day, hour, min)
            }
            return projectId
        }

        fun formatProjectTitle(displayName: String?, projectId: String): String =
            formatProjectTitle(displayName, projectId) { month, day, hour, min ->
                String.format(Locale.US, "%02d-%02d %s:%s", month, day, hour, min)
            }

        fun displayProjectTitle(project: ProjectSummary, i18n: SingeeI18n): String =
            formatProjectTitle(project.displayName, project.projectId) { month, day, hour, min ->
                i18n.str(R.string.project_default_title_fmt, month, day, hour, min)
            }

        fun displayProjectTitle(project: ProjectSummary, context: Context): String =
            formatProjectTitle(project.displayName, project.projectId) { month, day, hour, min ->
                context.getString(
                    R.string.project_default_title_fmt,
                    month.toString(),
                    day.toString(),
                    hour,
                    min,
                )
            }

        fun formatCreatedAtShort(createdAt: String, projectId: String): String {
            runCatching {
                val parser = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US).apply {
                    timeZone = TimeZone.getTimeZone("UTC")
                }
                val date = parser.parse(createdAt)
                if (date != null) {
                    val out = SimpleDateFormat("MM-dd HH:mm", Locale.getDefault())
                    return out.format(date)
                }
            }
            val m = TAKE_ID_REGEX.matchEntire(projectId)
            return if (m != null) {
                "${m.groupValues[2]}-${m.groupValues[3]} ${m.groupValues[4]}:${m.groupValues[5]}"
            } else {
                ""
            }
        }

        fun formatStopwatch(frames: Long): String {
            val totalTenths = ((frames.coerceAtLeast(0L).toDouble() / SINGEE_SAMPLE_RATE_HZ.toDouble()) * 10.0).toLong()
            val minutes = totalTenths / 600L
            val seconds = (totalTenths % 600L) / 10L
            val tenths = totalTenths % 10L
            return String.format(Locale.US, "%02d:%02d.%d", minutes, seconds, tenths)
        }

        fun formatDurationSec(seconds: Double): String {
            val total = seconds.coerceAtLeast(0.0).toLong()
            val m = total / 60L
            val s = total % 60L
            return String.format(Locale.US, "%02d:%02d", m, s)
        }

        fun formatDurationMs(ms: Long): String = formatDurationSec(ms.toDouble() / 1_000.0)

        fun formatSignedMs(ms: Double): String {
            val rounded = round(ms).toInt()
            return if (rounded > 0) "+$rounded ms" else "$rounded ms"
        }

        fun formatSignedDb(db: Double): String {
            val normalized = if (abs(db) < 0.05) 0.0 else db
            return if (normalized > 0.0) {
                String.format(Locale.US, "+%.1f dB", normalized)
            } else {
                String.format(Locale.US, "%.1f dB", normalized)
            }
        }

        @StringRes
        fun modeShortLabelRes(mode: AccompanimentMode): Int = when (mode) {
            AccompanimentMode.SYSTEM_PASSTHROUGH -> R.string.mode_system_passthrough
            AccompanimentMode.FILE_PLAYBACK -> R.string.mode_file_playback
            AccompanimentMode.REPLAYKIT_BROADCAST -> R.string.mode_system_passthrough
            AccompanimentMode.EXTERNAL_MIX_VOCAL_ONLY -> R.string.mode_vocal_only
            AccompanimentMode.SYSTEM_MANAGED_MIX -> R.string.mode_system_managed_mix
        }

        @StringRes
        fun presetLabelRes(preset: VocalPolishPreset): Int = when (preset) {
            VocalPolishPreset.NATURAL -> R.string.preset_natural
            VocalPolishPreset.POP_KTV -> R.string.preset_pop_ktv
            VocalPolishPreset.STUDIO -> R.string.preset_studio
            VocalPolishPreset.WARM_FOLK -> R.string.preset_warm_folk
            VocalPolishPreset.LIGHT_ELECTRO -> R.string.preset_light_electro
            VocalPolishPreset.CUSTOM -> R.string.preset_custom
        }

        fun safeExportStem(title: String, fallback: String): String {
            val cleaned = title.trim()
                .replace(Regex("[/\\\\:*?\"<>|\\p{Cntrl}]+"), "_")
                .take(80)
            return cleaned.ifEmpty { fallback }
        }

        @StringRes
        fun bridgeExceptionMessageRes(err: BridgeException): Int = when (err) {
            is BridgeException.InvalidArgument -> R.string.bridge_err_invalid_argument
            is BridgeException.InvalidState -> R.string.bridge_err_invalid_state
            is BridgeException.UnsupportedCapability -> R.string.bridge_err_unsupported_capability
            is BridgeException.SelfExclusionRequired -> R.string.bridge_err_self_exclusion_required
            is BridgeException.PermissionDenied -> R.string.bridge_err_permission_denied
            is BridgeException.IoFailure -> R.string.bridge_err_io_failure
            is BridgeException.SchemaMismatch -> R.string.bridge_err_schema_mismatch
            is BridgeException.LockedWhileRecording -> R.string.bridge_err_locked_while_recording
        }
    }
}
