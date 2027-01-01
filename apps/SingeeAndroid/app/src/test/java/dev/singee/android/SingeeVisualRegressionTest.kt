// SPDX-License-Identifier: Apache-2.0

package dev.singee.android

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.RoborazziOptions
import com.github.takahirom.roborazzi.RoborazziTaskType
import com.github.takahirom.roborazzi.captureRoboImage
import dev.singee.android.audio.AndroidAudioTelemetry
import dev.singee.android.audio.MixPlaybackState
import dev.singee.android.i18n.AppLanguage
import dev.singee.android.i18n.SingeeI18n
import dev.singee.android.ml.AndroidModelPackCatalog
import dev.singee.android.ml.AndroidModelPackState
import dev.singee.android.ml.InstalledModelPackMeta
import dev.singee.android.ui.AndroidModelPackUiItem
import dev.singee.android.ui.AndroidSoloTrack
import dev.singee.android.ui.AndroidWorkspaceTab
import dev.singee.android.ui.AppearanceMode
import dev.singee.android.ui.ExportShareSheetContent
import dev.singee.android.ui.NoteTuningSheetContent
import dev.singee.android.ui.SettingsSubpage
import dev.singee.android.ui.SingeeTheme
import dev.singee.android.ui.SingeeUiState
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import uniffi.singee_bridge.AccompanimentMode
import uniffi.singee_bridge.DetectedVocalNote
import uniffi.singee_bridge.MusicalScale
import uniffi.singee_bridge.NoteEdit
import uniffi.singee_bridge.NoteEditMode
import uniffi.singee_bridge.ProjectSummary
import uniffi.singee_bridge.VocalPolishConfig
import uniffi.singee_bridge.VocalPolishPreset
import uniffi.singee_bridge.VocalPolishResult
import java.io.File
import kotlin.math.abs
import kotlin.math.sin

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w412dp-h915dp-xxhdpi")
class SingeeVisualRegressionTest {

    @get:Rule
    val composeRule = createComposeRule()

    private val outputDir: File by lazy {
        val repoRoot = generateSequence(File(".").canonicalFile) { it.parentFile }
            .firstOrNull { File(it, "ops/package-android.sh").isFile }
            ?: File(".").canonicalFile
        File(repoRoot, ".runtime/screenshots-android").apply { mkdirs() }
    }

    private fun sampleWave(count: Int, phase: Double, amp: Float): List<Float> =
        List(count) { i ->
            val t = i.toDouble() / count.toDouble()
            val env = 0.25 + 0.75 * abs(sin(t * Math.PI * 3.2 + phase))
            val detail = 0.65 + 0.35 * abs(sin(i * 0.73 + phase * 2.0))
            (env * detail * amp).toFloat().coerceIn(0.05f, 0.98f)
        }

    private fun samplePolishConfig(enabled: Boolean = true): VocalPolishConfig = VocalPolishConfig(
        enabled = enabled,
        preset = VocalPolishPreset.WARM_FOLK,
        keyRoot = 9u,
        scale = MusicalScale.MAJOR,
        keyManual = false,
        pitchAmount = 0.68f,
        pitchSpeed = 0.54f,
        clarity = 0.42f,
        reverb = 0.36f,
        highNoteSupport = 0.50f,
        roomClarity = 0.62f,
        mixGlue = 0.58f,
        noteEdits = listOf(
            NoteEdit(noteId = 1u, semitoneOffset = 0, mode = NoteEditMode.AUTO),
            NoteEdit(noteId = 2u, semitoneOffset = 1, mode = NoteEditMode.FLATTEN),
            NoteEdit(noteId = 3u, semitoneOffset = -1, mode = NoteEditMode.BYPASS),
        ),
    )

    private fun sampleProjects(): List<ProjectSummary> {
        val polish = samplePolishConfig(enabled = true)
        return listOf(
            ProjectSummary(
                projectId = "take-20261231-214510",
                bundlePath = "/tmp/take-1.singee",
                createdAt = "2026-12-31T13:45:10Z",
                sampleRateHz = 48_000u,
                accompanimentMode = AccompanimentMode.SYSTEM_PASSTHROUGH,
                alignmentOffsetMs = -67.0,
                hasBgm = true,
                vocalGainDb = 2.5,
                bgmGainDb = -1.5,
                vocalDurationMs = 194_000uL,
                bgmDurationMs = 196_000uL,
                originalVocalMix = 0.0,
                useCleanVocal = true,
                hasBgmInstrumental = true,
                hasCleanVocal = true,
                displayName = "晴天 · 夜晚试唱",
                usePolishedVocal = true,
                hasPolishedVocal = true,
                polishConfig = polish,
                trimStartMs = 12_000.0,
                trimEndMs = 168_000.0,
            ),
            ProjectSummary(
                projectId = "take-20261230-191022",
                bundlePath = "/tmp/take-2.singee",
                createdAt = "2026-12-30T11:10:22Z",
                sampleRateHz = 48_000u,
                accompanimentMode = AccompanimentMode.FILE_PLAYBACK,
                alignmentOffsetMs = 12.0,
                hasBgm = true,
                vocalGainDb = 1.0,
                bgmGainDb = 0.0,
                vocalDurationMs = 232_000uL,
                bgmDurationMs = 232_000uL,
                originalVocalMix = 0.25,
                useCleanVocal = false,
                hasBgmInstrumental = true,
                hasCleanVocal = true,
                displayName = "Midnight Acoustic Demo",
                usePolishedVocal = false,
                hasPolishedVocal = false,
                polishConfig = samplePolishConfig(enabled = false),
                trimStartMs = 0.0,
                trimEndMs = null,
            ),
            ProjectSummary(
                projectId = "take-20261229-160405",
                bundlePath = "/tmp/take-3.singee",
                createdAt = "2026-12-29T08:04:05Z",
                sampleRateHz = 48_000u,
                accompanimentMode = AccompanimentMode.EXTERNAL_MIX_VOCAL_ONLY,
                alignmentOffsetMs = 0.0,
                hasBgm = false,
                vocalGainDb = 0.0,
                bgmGainDb = 0.0,
                vocalDurationMs = 88_000uL,
                bgmDurationMs = 0uL,
                originalVocalMix = 1.0,
                useCleanVocal = false,
                hasBgmInstrumental = false,
                hasCleanVocal = false,
                displayName = null,
                usePolishedVocal = false,
                hasPolishedVocal = false,
                polishConfig = samplePolishConfig(enabled = false),
                trimStartMs = 0.0,
                trimEndMs = null,
            ),
        )
    }

    private fun sampleNotes(): List<DetectedVocalNote> = listOf(
        DetectedVocalNote(1u, 12_400.0, 13_150.0, 57.3f, 57, 57, NoteEditMode.AUTO, false, 57.0f),
        DetectedVocalNote(2u, 13_250.0, 14_100.0, 59.6f, 60, 61, NoteEditMode.FLATTEN, false, 60.0f),
        DetectedVocalNote(3u, 14_200.0, 15_400.0, 64.2f, 64, 63, NoteEditMode.BYPASS, false, 64.0f),
        DetectedVocalNote(4u, 15_550.0, 16_300.0, 62.1f, 62, 62, NoteEditMode.AUTO, true, null),
        DetectedVocalNote(5u, 16_450.0, 17_800.0, 61.4f, 61, 61, NoteEditMode.AUTO, false, 61.0f),
    )

    private fun samplePolishResult(project: ProjectSummary): VocalPolishResult = VocalPolishResult(
        summary = project,
        detectedKeyRootPitchClass = 9u,
        detectedScale = MusicalScale.MAJOR,
        detectedKeyConfidence = 0.91f,
        medianAbsCentsBefore = 34.0f,
        medianAbsCentsAfter = 8.0f,
        activeVocalRmsDb = -16.4,
        bgmRmsDb = -14.2,
        recommendedVocalGainDb = 2.5,
        recommendedBgmGainDb = -1.5,
        usedF0Cache = true,
        usedCleanVocalSource = true,
        renderDurationMs = 1_420uL,
        notes = sampleNotes(),
        contour = emptyList(),
    )

    private fun sampleModelPacks(): List<AndroidModelPackUiItem> {
        val dummyFile = File("/tmp/dummy.onnx")
        return AndroidModelPackCatalog.all.map { entry ->
            val state = when (entry.id) {
                AndroidModelPackCatalog.STEM_VOCAL_REMOVAL_ID -> AndroidModelPackState.Ready(dummyFile, null)
                AndroidModelPackCatalog.VOCAL_DENOISE_ID -> AndroidModelPackState.Ready(dummyFile, null)
                AndroidModelPackCatalog.PITCH_FCPE_ID -> AndroidModelPackState.InstalledPendingLicense
                AndroidModelPackCatalog.PITCH_VOXTUNE_ID -> AndroidModelPackState.Downloading(0.64f)
                AndroidModelPackCatalog.VOXGLUE_GENERAL_ID -> AndroidModelPackState.Ready(dummyFile, null)
                else -> AndroidModelPackState.NotInstalled
            }
            val meta = if (state.isInstalled) {
                InstalledModelPackMeta(
                    id = entry.id,
                    version = entry.version,
                    sha256 = "0".repeat(64),
                    sizeBytes = entry.approxSizeBytes,
                    licenseAccepted = state.isReady,
                    acceptedAt = if (state.isReady) "2026-12-31T10:00:00Z" else null,
                    weightsLicense = entry.weightsLicense,
                    attribution = entry.attribution,
                )
            } else {
                null
            }
            AndroidModelPackUiItem(entry = entry, state = state, metadata = meta)
        }
    }

    @OptIn(ExperimentalRoborazziApi::class)
    private fun captureScreen(
        filename: String,
        language: AppLanguage,
        appearanceMode: AppearanceMode,
        fontScale: Float = 1.0f,
        content: @Composable () -> Unit,
    ) {
        composeRule.mainClock.autoAdvance = false
        composeRule.setContent {
            val baseContext: Context = LocalContext.current
            val localizedContext = remember(baseContext, language) {
                SingeeI18n.buildLocalizedContext(baseContext, language)
            }
            val baseDensity = LocalDensity.current
            CompositionLocalProvider(
                LocalContext provides localizedContext,
                LocalConfiguration provides localizedContext.resources.configuration,
                LocalDensity provides Density(density = baseDensity.density, fontScale = fontScale),
            ) {
                SingeeTheme(appearanceMode = appearanceMode) {
                    content()
                }
            }
        }
        composeRule.mainClock.advanceTimeBy(320L)
        composeRule.waitForIdle()
        val outFile = File(outputDir, filename)
        composeRule.onRoot().captureRoboImage(
            file = outFile,
            roborazziOptions = RoborazziOptions(taskType = RoborazziTaskType.Record),
        )
        assertTrue(
            "Screenshot ${outFile.absolutePath} missing or too small (${outFile.length()} bytes)",
            outFile.isFile && outFile.length() > 15_000L,
        )
    }

    @Test
    fun render01_recordIdleZhDark() {
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.RECORD,
            appLanguage = AppLanguage.ZH_HANS,
            appearanceMode = AppearanceMode.DARK,
            selectedMode = AccompanimentMode.SYSTEM_PASSTHROUGH,
            telemetry = AndroidAudioTelemetry(isSystemCaptureAuthorized = true),
            vocalWaveHistory = sampleWave(72, 0.2, 0.25f),
            bgmWaveHistory = sampleWave(72, 1.4, 0.45f),
        )
        captureScreen("01_record_idle_zh_dark.png", AppLanguage.ZH_HANS, AppearanceMode.DARK) {
            SingeeAppScaffold(state = state)
        }
    }

    @Test
    fun render02_recordActiveClippingZhDark() {
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.RECORD,
            appLanguage = AppLanguage.ZH_HANS,
            appearanceMode = AppearanceMode.DARK,
            selectedMode = AccompanimentMode.SYSTEM_PASSTHROUGH,
            telemetry = AndroidAudioTelemetry(
                isRecording = true,
                isSystemCaptureAuthorized = true,
                vocalPeak = 0.94f,
                bgmPeak = 0.61f,
                vocalClipped = true,
                recordedVocalFrames = 48_000L * 42L + 24_000L,
            ),
            vocalWaveHistory = sampleWave(72, 0.8, 0.92f),
            bgmWaveHistory = sampleWave(72, 2.1, 0.68f),
        )
        captureScreen("02_record_active_clipping_zh_dark.png", AppLanguage.ZH_HANS, AppearanceMode.DARK) {
            SingeeAppScaffold(state = state)
        }
    }

    @Test
    fun render03_recordFileModeEnLight() {
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.RECORD,
            appLanguage = AppLanguage.EN,
            appearanceMode = AppearanceMode.LIGHT,
            selectedMode = AccompanimentMode.FILE_PLAYBACK,
            loadedFileName = "Autumn_Acoustic_Inst_48k.wav",
            loadedFileDurationSec = 214.0,
            telemetry = AndroidAudioTelemetry(isMonitoring = true, vocalPeak = 0.48f, bgmPeak = 0.32f),
            vocalWaveHistory = sampleWave(72, 0.5, 0.58f),
            bgmWaveHistory = sampleWave(72, 1.1, 0.44f),
        )
        captureScreen("03_record_file_mode_en_light.png", AppLanguage.EN, AppearanceMode.LIGHT) {
            SingeeAppScaffold(state = state)
        }
    }

    @Test
    fun render04_recordDeLargeFontLight() {
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.RECORD,
            appLanguage = AppLanguage.DE,
            appearanceMode = AppearanceMode.LIGHT,
            selectedMode = AccompanimentMode.FILE_PLAYBACK,
            loadedFileName = "Akustik_Begleitung_48kHz.wav",
            loadedFileDurationSec = 198.0,
            telemetry = AndroidAudioTelemetry(isMonitoring = true, vocalPeak = 0.72f, vocalClipped = true),
            vocalWaveHistory = sampleWave(72, 0.9, 0.74f),
            bgmWaveHistory = sampleWave(72, 1.9, 0.52f),
        )
        captureScreen("04_record_de_largefont_light.png", AppLanguage.DE, AppearanceMode.LIGHT, fontScale = 1.45f) {
            SingeeAppScaffold(state = state)
        }
    }

    @Test
    fun render05_projectsListZhDark() {
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.PROJECTS,
            appLanguage = AppLanguage.ZH_HANS,
            appearanceMode = AppearanceMode.DARK,
            projects = sampleProjects(),
        )
        captureScreen("05_projects_list_zh_dark.png", AppLanguage.ZH_HANS, AppearanceMode.DARK) {
            SingeeAppScaffold(state = state)
        }
    }

    @Test
    fun render06_projectsEmptyEnLight() {
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.PROJECTS,
            appLanguage = AppLanguage.EN,
            appearanceMode = AppearanceMode.LIGHT,
            projects = emptyList(),
        )
        captureScreen("06_projects_empty_en_light.png", AppLanguage.EN, AppearanceMode.LIGHT) {
            SingeeAppScaffold(state = state)
        }
    }

    @Test
    fun render07_editorPinnedStageZhDark() {
        val projects = sampleProjects()
        val p0 = projects.first()
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.PROJECTS,
            appLanguage = AppLanguage.ZH_HANS,
            appearanceMode = AppearanceMode.DARK,
            projects = projects,
            selectedProjectId = p0.projectId,
            editingProjectId = p0.projectId,
            playback = MixPlaybackState(isPlaying = true, currentTimeSec = 58.4, durationSec = 196.0),
            editorVocalPeaks = sampleWave(120, 0.4, 0.88f),
            editorBgmPeaks = sampleWave(120, 1.7, 0.74f),
            mixVocalGainDb = 2.5,
            mixBgmGainDb = -1.5,
            mixAlignmentOffsetMs = -67.0,
            mixOriginalVocalMix = 0.0,
            mixUseCleanVocal = true,
            mixTrimStartSec = 12.0,
            mixTrimEndSec = 168.0,
            polishConfig = samplePolishConfig(enabled = true),
            polishResult = samplePolishResult(p0),
        )
        captureScreen("07_editor_pinned_stage_zh_dark.png", AppLanguage.ZH_HANS, AppearanceMode.DARK) {
            SingeeAppScaffold(state = state)
        }
    }

    @Test
    fun render08_editorTrimAndFineTuneZhDark() {
        val projects = sampleProjects()
        val p0 = projects.first()
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.PROJECTS,
            appLanguage = AppLanguage.ZH_HANS,
            appearanceMode = AppearanceMode.DARK,
            projects = projects,
            selectedProjectId = p0.projectId,
            editingProjectId = p0.projectId,
            playback = MixPlaybackState(isPlaying = false, currentTimeSec = 42.0, durationSec = 196.0),
            editorVocalPeaks = sampleWave(120, 0.4, 0.88f),
            editorBgmPeaks = sampleWave(120, 1.7, 0.74f),
            mixVocalGainDb = 2.5,
            mixBgmGainDb = -1.5,
            mixAlignmentOffsetMs = -67.0,
            mixOriginalVocalMix = 0.0,
            mixUseCleanVocal = true,
            soloTrack = AndroidSoloTrack.VOCAL,
            mixTrimStartSec = 18.0,
            mixTrimEndSec = 152.0,
            polishConfig = samplePolishConfig(enabled = true),
            polishResult = samplePolishResult(p0),
        )
        captureScreen("08_editor_trim_finetune_zh_dark.png", AppLanguage.ZH_HANS, AppearanceMode.DARK) {
            SingeeAppScaffold(
                state = state,
                initialEditorTrimMode = true,
                initialEditorFineTuneExpanded = true,
            )
        }
    }

    @Test
    fun render09_editorEnLight() {
        val projects = sampleProjects()
        val p0 = projects.first()
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.PROJECTS,
            appLanguage = AppLanguage.EN,
            appearanceMode = AppearanceMode.LIGHT,
            projects = projects,
            selectedProjectId = p0.projectId,
            editingProjectId = p0.projectId,
            playback = MixPlaybackState(isPlaying = false, currentTimeSec = 74.2, durationSec = 196.0),
            editorVocalPeaks = sampleWave(120, 0.6, 0.84f),
            editorBgmPeaks = sampleWave(120, 2.0, 0.70f),
            mixVocalGainDb = 1.8,
            mixBgmGainDb = -0.8,
            mixAlignmentOffsetMs = -24.0,
            mixUseCleanVocal = true,
            polishConfig = samplePolishConfig(enabled = true),
            polishResult = samplePolishResult(p0),
        )
        captureScreen("09_editor_en_light.png", AppLanguage.EN, AppearanceMode.LIGHT) {
            SingeeAppScaffold(state = state)
        }
    }

    @Test
    fun render10_sheetExportVinylZhDark() {
        val state = SingeeUiState(
            appLanguage = AppLanguage.ZH_HANS,
            appearanceMode = AppearanceMode.DARK,
        )
        captureScreen("10_sheet_export_vinyl_zh_dark.png", AppLanguage.ZH_HANS, AppearanceMode.DARK) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(MaterialTheme.colorScheme.background),
                contentAlignment = Alignment.BottomCenter,
            ) {
                Surface(
                    shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                ) {
                    ExportShareSheetContent(
                        state = state,
                        songTitle = "晴天 · 夜晚试唱",
                        coverUri = null,
                        initialSelectedTab = 1,
                        onPickCoverPhoto = {},
                        onResetCoverPhoto = {},
                        onExportAndShareWav = {},
                        onExportAndShareVinyl = {},
                        onCancelVinylExport = {},
                        onShareExistingVideo = {},
                        modifier = Modifier.padding(top = 20.dp),
                    )
                }
            }
        }
    }

    @Test
    fun render11_sheetNoteTuningZhDark() {
        val notes = sampleNotes()
        val edits = samplePolishConfig().noteEdits
        captureScreen("11_sheet_note_tuning_zh_dark.png", AppLanguage.ZH_HANS, AppearanceMode.DARK) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(MaterialTheme.colorScheme.background),
                contentAlignment = Alignment.BottomCenter,
            ) {
                Surface(
                    shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                ) {
                    NoteTuningSheetContent(
                        notes = notes,
                        edits = edits,
                        isPolishing = false,
                        onUpdateEdit = { _, _, _ -> },
                        onResetAll = {},
                        onDismiss = {},
                        modifier = Modifier.padding(top = 18.dp),
                    )
                }
            }
        }
    }

    @Test
    fun render12_sheetNoteTuningDeLargeFontDark() {
        val notes = sampleNotes()
        val edits = samplePolishConfig().noteEdits
        captureScreen(
            "12_sheet_note_tuning_de_largefont_dark.png",
            AppLanguage.DE,
            AppearanceMode.DARK,
            fontScale = 1.45f,
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(MaterialTheme.colorScheme.background),
                contentAlignment = Alignment.BottomCenter,
            ) {
                Surface(
                    shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                ) {
                    NoteTuningSheetContent(
                        notes = notes,
                        edits = edits,
                        isPolishing = false,
                        onUpdateEdit = { _, _, _ -> },
                        onResetAll = {},
                        onDismiss = {},
                        modifier = Modifier.padding(top = 18.dp),
                    )
                }
            }
        }
    }

    @Test
    fun render13_settingsRootZhDark() {
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.SETTINGS,
            appLanguage = AppLanguage.ZH_HANS,
            appearanceMode = AppearanceMode.DARK,
            modelPacks = sampleModelPacks(),
            pendingLicensePackCount = 1,
            projects = sampleProjects(),
            projectsStorageBytes = 84_200_000L,
            modelsStorageBytes = 158_400_000L,
        )
        captureScreen("13_settings_root_zh_dark.png", AppLanguage.ZH_HANS, AppearanceMode.DARK) {
            SingeeAppScaffold(state = state, initialSettingsSubpage = SettingsSubpage.ROOT)
        }
    }

    @Test
    fun render14_settingsOfflineAiZhDark() {
        val state = SingeeUiState(
            activeTab = AndroidWorkspaceTab.SETTINGS,
            appLanguage = AppLanguage.ZH_HANS,
            appearanceMode = AppearanceMode.DARK,
            modelPacks = sampleModelPacks(),
            pendingLicensePackCount = 1,
            projects = sampleProjects(),
            projectsStorageBytes = 84_200_000L,
            modelsStorageBytes = 158_400_000L,
        )
        captureScreen("14_settings_offline_ai_zh_dark.png", AppLanguage.ZH_HANS, AppearanceMode.DARK) {
            SingeeAppScaffold(state = state, initialSettingsSubpage = SettingsSubpage.OFFLINE_AI)
        }
    }
}
