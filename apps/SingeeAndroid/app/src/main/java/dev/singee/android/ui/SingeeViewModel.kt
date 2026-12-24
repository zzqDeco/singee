// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import dev.singee.android.audio.AndroidAudioTelemetry
import dev.singee.android.audio.AndroidMixPlayer
import dev.singee.android.audio.MediaDecoder48k
import dev.singee.android.audio.MixPlaybackState
import dev.singee.android.audio.SINGEE_SAMPLE_RATE_HZ
import dev.singee.android.audio.SingeeCaptureService
import dev.singee.android.audio.WavFloatIo
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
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
import uniffi.singee_bridge.coreVersion
import uniffi.singee_bridge.exportMixWav
import uniffi.singee_bridge.listProjects
import uniffi.singee_bridge.platformCapabilities
import uniffi.singee_bridge.presetDefaultVocalPolishConfig
import uniffi.singee_bridge.renameProject
import uniffi.singee_bridge.renderProjectVocalPolish
import uniffi.singee_bridge.saveProjectMix
import uniffi.singee_bridge.saveProjectVocalPolishState
import uniffi.singee_bridge.validateModeSwitch
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.math.abs
import kotlin.math.round

enum class AndroidWorkspaceTab(val label: String) {
    RECORD("录音"),
    PROJECTS("作品"),
    SETTINGS("设置"),
}

enum class AndroidSoloTrack {
    NONE,
    VOCAL,
    BGM,
}

data class SingeeUiState(
    val activeTab: AndroidWorkspaceTab = AndroidWorkspaceTab.RECORD,
    val appearanceMode: AppearanceMode = AppearanceMode.SYSTEM,
    val defaultPolishPreset: VocalPolishPreset = VocalPolishPreset.POP_KTV,
    val coreVersion: String = "0.3.0",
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
    val mixVocalGainDb: Double = 0.0,
    val mixBgmGainDb: Double = 0.0,
    val mixAlignmentOffsetMs: Double = 0.0,
    val mixVocalMuted: Boolean = false,
    val mixBgmMuted: Boolean = false,
    val soloTrack: AndroidSoloTrack = AndroidSoloTrack.NONE,
    val polishConfig: VocalPolishConfig? = null,
    val isComparingDryVocal: Boolean = false,
    val isPolishing: Boolean = false,
    val polishResult: VocalPolishResult? = null,
    val isExporting: Boolean = false,
    val lastExportPath: String? = null,
    val lastExportSummary: String? = null,
    val bannerMessage: String? = null,
    val bannerIsError: Boolean = false,
) {
    val selectedProject: ProjectSummary?
        get() = selectedProjectId?.let { id -> projects.firstOrNull { it.projectId == id } }
}

internal fun supportedAndroidModes(caps: PlatformCapabilities): List<AccompanimentMode> {
    val list = mutableListOf<AccompanimentMode>()
    if (caps.systemPassthrough) list.add(AccompanimentMode.SYSTEM_PASSTHROUGH)
    if (caps.filePlayback) list.add(AccompanimentMode.FILE_PLAYBACK)
    if (caps.externalMixVocalOnly) list.add(AccompanimentMode.EXTERNAL_MIX_VOCAL_ONLY)
    return list.ifEmpty { listOf(AccompanimentMode.FILE_PLAYBACK) }
}

class SingeeViewModel(application: Application) : AndroidViewModel(application) {
    private val prefs = application.getSharedPreferences("singee_prefs", Context.MODE_PRIVATE)
    private val projectsDir = File(application.filesDir, "projects").apply { mkdirs() }
    private val exportsDir = File(application.filesDir, "exports").apply { mkdirs() }
    private val mixPlayer = AndroidMixPlayer()

    private var captureService: SingeeCaptureService? = null
    private var telemetryJob: Job? = null
    private var waveSamplerJob: Job? = null
    private var polishJob: Job? = null
    private var polishDebounceJob: Job? = null
    private var bannerDismissJob: Job? = null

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
        val defaultPolish = presetDefaultVocalPolishConfig(savedPreset).copy(enabled = false)
        _uiState.update {
            it.copy(
                appearanceMode = savedAppearance,
                defaultPolishPreset = savedPreset,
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
        reloadProjects()
    }

    override fun onCleared() {
        telemetryJob?.cancel()
        waveSamplerJob?.cancel()
        polishJob?.cancel()
        polishDebounceJob?.cancel()
        bannerDismissJob?.cancel()
        mixPlayer.release()
        super.onCleared()
    }

    fun attachService(service: SingeeCaptureService) {
        captureService = service
        service.setProjectionRevokedListener {
            viewModelScope.launch {
                val state = _uiState.value
                if (state.telemetry.isRecording && state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH) {
                    stopRecording()
                    setInfo("系统内录授权已结束，已自动保存本次录音。")
                } else {
                    setInfo("系统内录授权已断开。")
                }
            }
        }
        runCatching { service.setMode(_uiState.value.selectedMode) }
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

    fun setAppearanceMode(mode: AppearanceMode) {
        prefs.edit().putString("appearance_mode", mode.name).apply()
        _uiState.update { it.copy(appearanceMode = mode) }
    }

    fun setDefaultPolishPreset(preset: VocalPolishPreset) {
        prefs.edit().putString("default_polish_preset", preset.name).apply()
        _uiState.update { it.copy(defaultPolishPreset = preset) }
    }

    fun selectTab(tab: AndroidWorkspaceTab) {
        if (_uiState.value.activeTab == AndroidWorkspaceTab.PROJECTS && tab != AndroidWorkspaceTab.PROJECTS) {
            mixPlayer.stop()
            _uiState.update { it.copy(editingProjectId = null) }
        }
        if (tab != AndroidWorkspaceTab.RECORD && !_uiState.value.telemetry.isRecording) {
            captureService?.stopLevelPreview()
        }
        _uiState.update { it.copy(activeTab = tab) }
    }

    fun openProjectEditor(projectId: String) {
        selectProject(projectId)
        _uiState.update { it.copy(editingProjectId = projectId) }
    }

    fun closeProjectEditor() {
        mixPlayer.stop()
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
            setError("切换伴奏模式失败，请先停止录制后再试。")
        }
    }

    fun onMediaProjectionResult(resultCode: Int, data: Intent?) {
        val service = captureService
        if (service == null || data == null) {
            setError("未获得系统内录授权。")
            return
        }
        val ok = runCatching { service.attachMediaProjection(resultCode, data) }.getOrDefault(false)
        if (ok) {
            setInfo("系统内录已就绪，切到音乐或视频 App 播放伴奏即可后台分轨录制。")
        } else {
            setError("无法启动系统内录捕获，请重新授权。")
        }
    }

    fun revokeMediaProjection() {
        if (_uiState.value.telemetry.isRecording) {
            setError("录音中无法关闭系统内录，请先停止录制。")
            return
        }
        captureService?.clearMediaProjection()
        setInfo("已停止系统内录授权。")
    }

    fun importAccompaniment(uri: Uri) {
        if (_uiState.value.telemetry.isRecording) {
            setError("录音中无法更换伴奏文件。")
            return
        }
        val appContext = getApplication<Application>()
        _uiState.update { it.copy(isLoadingFile = true, bannerMessage = null, bannerIsError = false) }
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val decoded = MediaDecoder48k.decodeToStereo48k(appContext, uri)
                    val displayName = resolveDisplayName(appContext, uri) ?: "已导入伴奏"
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
                setInfo("已载入伴奏（${formatDurationSec(decoded.durationSeconds)}）。")
            }.onFailure {
                _uiState.update { it.copy(isLoadingFile = false) }
                setError("无法解析所选音视频文件，请确认文件包含有效音轨。")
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
                .onFailure { setError("无法启动麦克风电平预览，请确认麦克风权限。") }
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
            setError("录音服务尚未就绪，请稍后再试。")
            return
        }
        val mode = _uiState.value.selectedMode
        if (mode == AccompanimentMode.SYSTEM_PASSTHROUGH && !service.hasMediaProjection()) {
            onNeedMediaProjection()
            return
        }
        if (mode == AccompanimentMode.FILE_PLAYBACK && !service.hasLoadedAccompaniment()) {
            setError("请先导入一首伴奏音频或视频，再开始录制。")
            return
        }

        mixPlayer.pause()
        val projectId = makeUniqueProjectId()
        val createdAt = currentIso8601Utc()
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching {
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
                setError("无法开始录音，请检查麦克风与系统内录权限。")
            }
        }
    }

    fun stopRecording() {
        val service = captureService ?: return
        if (_uiState.value.isFinishingRecording) return
        _uiState.update { it.copy(isFinishingRecording = true) }
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching { service.stopRecording() }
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
                        "分轨录制完成，初始对齐偏移 ${formatSignedMs(summary.alignmentOffsetMs)}。"
                    } else {
                        "干声录制完成，已自动保存作品。"
                    }
                    setInfo(msg)
                }
            }.onFailure {
                setError("保存录音失败，请检查设备剩余空间。")
            }
        }
    }

    // MARK: - Projects & Mix

    fun reloadProjects(selectingId: String? = null) {
        viewModelScope.launch {
            val loaded = withContext(Dispatchers.IO) {
                runCatching { listProjects(projectsDir.absolutePath) }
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
                setError("读取作品列表失败。")
            }
        }
    }

    fun selectProject(projectId: String?) {
        polishJob?.cancel()
        polishDebounceJob?.cancel()
        mixPlayer.stop()
        val project = projectId?.let { id -> _uiState.value.projects.firstOrNull { it.projectId == id } }
        if (project == null) {
            _uiState.update {
                it.copy(
                    selectedProjectId = null,
                    mixVocalGainDb = 0.0,
                    mixBgmGainDb = 0.0,
                    mixAlignmentOffsetMs = 0.0,
                    mixVocalMuted = false,
                    mixBgmMuted = false,
                    soloTrack = AndroidSoloTrack.NONE,
                    isComparingDryVocal = false,
                    polishResult = null,
                    lastExportPath = null,
                    lastExportSummary = null,
                )
            }
            return
        }

        _uiState.update {
            it.copy(
                selectedProjectId = project.projectId,
                mixVocalGainDb = project.vocalGainDb,
                mixBgmGainDb = project.bgmGainDb,
                mixAlignmentOffsetMs = project.alignmentOffsetMs,
                mixVocalMuted = false,
                mixBgmMuted = false,
                soloTrack = AndroidSoloTrack.NONE,
                polishConfig = project.polishConfig,
                isComparingDryVocal = false,
                polishResult = null,
                lastExportPath = null,
                lastExportSummary = null,
            )
        }
        loadSelectedProjectIntoPlayer(project)
    }

    private fun loadSelectedProjectIntoPlayer(project: ProjectSummary) {
        val bundleDir = File(project.bundlePath)
        val state = _uiState.value
        val vocalFile = activeVocalFile(bundleDir, project, state.isComparingDryVocal)
        val (bgmFile, bgmInstFile, mixGlue) = activeBgmFiles(bundleDir, project, state.isComparingDryVocal)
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
                setError("录音中无法试听作品。")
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
                runCatching {
                    saveProjectMix(
                        bundlePath = project.bundlePath,
                        vocalGainDb = s.mixVocalGainDb,
                        bgmGainDb = s.mixBgmGainDb,
                        alignmentOffsetMs = s.mixAlignmentOffsetMs,
                        originalVocalMix = project.originalVocalMix,
                        useCleanVocal = project.useCleanVocal,
                    )
                }
            }
            res.onSuccess { updated ->
                replaceProjectInState(updated)
                setInfo("混音参数已保存（原始干声与伴奏保持不变）。")
            }.onFailure { err ->
                setError(if (err is BridgeException) describeBridgeException(err) else "保存混音参数失败。")
            }
        }
    }

    fun renameSelectedProject(newName: String) {
        val project = _uiState.value.selectedProject ?: return
        val trimmed = newName.trim()
        if (trimmed.isEmpty()) {
            setError("作品名称不能为空。")
            return
        }
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching { renameProject(project.bundlePath, trimmed) }
            }
            res.onSuccess { updated ->
                replaceProjectInState(updated)
                setInfo("作品已重命名。")
            }.onFailure { err ->
                setError(if (err is BridgeException) describeBridgeException(err) else "重命名失败。")
            }
        }
    }

    fun deleteSelectedProject() {
        val project = _uiState.value.selectedProject ?: return
        mixPlayer.stop()
        viewModelScope.launch {
            val deleted = withContext(Dispatchers.IO) {
                File(project.bundlePath).deleteRecursively()
            }
            if (deleted) {
                _uiState.update { it.copy(editingProjectId = null) }
                reloadProjects()
                setInfo("作品已删除。")
            } else {
                setError("删除作品失败。")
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
        setInfo("已应用一键平衡（人声 ${formatSignedDb(res.recommendedVocalGainDb)}）。")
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
                runCatching { saveProjectVocalPolishState(project.bundlePath, config) }
            }
            res.onSuccess { updated ->
                replaceProjectInState(updated)
                val bundleDir = File(updated.bundlePath)
                val file = activeVocalFile(bundleDir, updated, false)
                val (bgmFile, bgmInstFile, mixGlue) = activeBgmFiles(bundleDir, updated, false)
                withContext(Dispatchers.IO) { mixPlayer.replaceTracks(file, bgmFile, bgmInstFile, mixGlue) }
            }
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
                val res = withContext(Dispatchers.IO) {
                    runCatching {
                        renderProjectVocalPolish(
                            bundlePath = project.bundlePath,
                            config = config,
                            keySegments = emptyList(),
                            bgmLufsDb = null,
                            useCleanVocal = project.useCleanVocal,
                        )
                    }
                }
                _uiState.update { it.copy(isPolishing = false) }
                res.onSuccess { polishRes ->
                    replaceProjectInState(polishRes.summary)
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
                }.onFailure { err ->
                    setError(if (err is BridgeException) describeBridgeException(err) else "修音渲染失败。")
                }
            }
        }
    }

    // MARK: - Export

    fun exportSelectedWav() {
        val project = _uiState.value.selectedProject ?: return
        if (_uiState.value.isExporting) return
        val s = _uiState.value
        val fileStem = safeExportStem(project.displayName ?: project.projectId, project.projectId)
        val outFile = File(exportsDir, "$fileStem.wav")

        _uiState.update { it.copy(isExporting = true, lastExportSummary = null, lastExportPath = null) }
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching {
                    exportMixWav(
                        bundlePath = project.bundlePath,
                        outputWavPath = outFile.absolutePath,
                        request = ExportRequest(
                            vocalGainDb = if (s.mixVocalMuted) -60.0 else s.mixVocalGainDb,
                            bgmGainDb = s.mixBgmGainDb,
                            alignmentOffsetMs = s.mixAlignmentOffsetMs,
                            includeBgm = project.hasBgm && !s.mixBgmMuted,
                            originalVocalMix = project.originalVocalMix,
                            useCleanVocal = project.useCleanVocal,
                            usePolishedVocal = project.usePolishedVocal && project.hasPolishedVocal,
                        ),
                    )
                }
            }
            _uiState.update { it.copy(isExporting = false) }
            res.onSuccess { exported ->
                val durText = formatDurationMs(exported.durationMs.toLong())
                _uiState.update {
                    it.copy(
                        lastExportPath = outFile.absolutePath,
                        lastExportSummary = "WAV 48 kHz 无损导出完成 · $durText",
                    )
                }
                setInfo("已导出无损 WAV，可点击「分享」发送给其他应用。")
            }.onFailure { err ->
                setError(if (err is BridgeException) describeBridgeException(err) else "导出失败。")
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

    companion object {
        val PITCH_CLASS_NAMES = listOf("C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B")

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

        fun modeShortLabel(mode: AccompanimentMode): String = when (mode) {
            AccompanimentMode.SYSTEM_PASSTHROUGH -> "系统内录"
            AccompanimentMode.FILE_PLAYBACK -> "导入伴奏"
            AccompanimentMode.REPLAYKIT_BROADCAST -> "系统内录"
            AccompanimentMode.EXTERNAL_MIX_VOCAL_ONLY -> "仅录干声"
            AccompanimentMode.SYSTEM_MANAGED_MIX -> "接管调音"
        }

        fun presetLabel(preset: VocalPolishPreset): String = when (preset) {
            VocalPolishPreset.NATURAL -> "自然"
            VocalPolishPreset.POP_KTV -> "流行KTV"
            VocalPolishPreset.STUDIO -> "录音棚"
            VocalPolishPreset.WARM_FOLK -> "温暖民谣"
            VocalPolishPreset.LIGHT_ELECTRO -> "轻电音"
            VocalPolishPreset.CUSTOM -> "自定义"
        }

        fun safeExportStem(title: String, fallback: String): String {
            val cleaned = title.trim()
                .replace(Regex("[/\\\\:*?\"<>|\\p{Cntrl}]+"), "_")
                .take(80)
            return cleaned.ifEmpty { fallback }
        }

        fun describeBridgeException(err: BridgeException): String = when (err) {
            is BridgeException.InvalidArgument -> "参数无效，请检查调整范围后重试。"
            is BridgeException.InvalidState -> "当前音频状态不允许此操作。"
            is BridgeException.UnsupportedCapability -> "当前设备不支持该伴奏模式。"
            is BridgeException.SelfExclusionRequired -> "需要排除应用自身音频流。"
            is BridgeException.PermissionDenied -> "缺少必要的系统权限。"
            is BridgeException.IoFailure -> "文件读写失败，请检查设备剩余空间。"
            is BridgeException.SchemaMismatch -> "该作品文件格式不受当前版本支持。"
            is BridgeException.LockedWhileRecording -> "录音中已锁定模式切换，请先停止录制。"
        }
    }
}
