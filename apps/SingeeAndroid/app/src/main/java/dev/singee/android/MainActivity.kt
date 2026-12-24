// SPDX-License-Identifier: Apache-2.0

package dev.singee.android

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import dev.singee.android.audio.SingeeCaptureService
import dev.singee.android.ui.AndroidWorkspaceTab
import dev.singee.android.ui.ProjectsScreen
import dev.singee.android.ui.RecordScreen
import dev.singee.android.ui.SettingsScreen
import dev.singee.android.ui.SingeeColors
import dev.singee.android.ui.SingeeTheme
import dev.singee.android.ui.SingeeViewModel
import java.io.File

class MainActivity : ComponentActivity() {
    private val viewModel: SingeeViewModel by viewModels()
    private var serviceBound = false
    private var pendingAfterMicPermission: (() -> Unit)? = null
    private var pendingModelImportPackId: String? = null

    private val serviceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            val binder = service as? SingeeCaptureService.LocalBinder ?: return
            serviceBound = true
            viewModel.attachService(binder.service())
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            serviceBound = false
            viewModel.detachService()
        }
    }

    private val micPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) { grants ->
        val micGranted = grants[Manifest.permission.RECORD_AUDIO] == true || hasRecordAudioPermission()
        val pending = pendingAfterMicPermission
        pendingAfterMicPermission = null
        if (micGranted) {
            pending?.invoke()
        }
    }

    private val mediaProjectionLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) { result ->
        if (result.resultCode == Activity.RESULT_OK && result.data != null) {
            viewModel.onMediaProjectionResult(result.resultCode, result.data)
        } else {
            viewModel.onMediaProjectionResult(Activity.RESULT_CANCELED, null)
        }
    }

    private val accompanimentPickerLauncher = registerForActivityResult(
        ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            viewModel.importAccompaniment(uri)
        }
    }

    private val modelFilePickerLauncher = registerForActivityResult(
        ActivityResultContracts.OpenDocument(),
    ) { uri ->
        val packId = pendingModelImportPackId
        pendingModelImportPackId = null
        if (uri != null && packId != null) {
            viewModel.importModelPackFromUri(packId, uri)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val serviceIntent = Intent(this, SingeeCaptureService::class.java)
        startService(serviceIntent)
        bindService(serviceIntent, serviceConnection, Context.BIND_AUTO_CREATE)

        setContent {
            val state by viewModel.uiState.collectAsState()
            SingeeTheme(appearanceMode = state.appearanceMode) {
                SingeeAppScaffold(
                    state = state,
                    viewModel = viewModel,
                    onRequestMediaProjection = {
                        ensureMicPermissionThen { requestMediaProjection() }
                    },
                    onImportAccompaniment = {
                        accompanimentPickerLauncher.launch(arrayOf("audio/*", "video/*"))
                    },
                    onToggleLevelPreview = {
                        ensureMicPermissionThen { viewModel.toggleLevelPreview() }
                    },
                    onToggleRecording = {
                        ensureMicPermissionThen {
                            viewModel.toggleRecording(onNeedMediaProjection = { requestMediaProjection() })
                        }
                    },
                    onShareExport = { path -> shareExportedWav(path) },
                    onPickModelOnnx = { packId ->
                        pendingModelImportPackId = packId
                        modelFilePickerLauncher.launch(arrayOf("*/*"))
                    },
                )
            }
        }
    }

    override fun onDestroy() {
        if (serviceBound) {
            unbindService(serviceConnection)
            serviceBound = false
        }
        super.onDestroy()
    }

    private fun hasRecordAudioPermission(): Boolean {
        return ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun ensureMicPermissionThen(action: () -> Unit) {
        if (hasRecordAudioPermission()) {
            action()
            return
        }
        pendingAfterMicPermission = action
        val requested = mutableListOf(Manifest.permission.RECORD_AUDIO)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            requested.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        micPermissionLauncher.launch(requested.toTypedArray())
    }

    private fun requestMediaProjection() {
        val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        mediaProjectionLauncher.launch(manager.createScreenCaptureIntent())
    }

    private fun shareExportedWav(filePath: String) {
        val file = File(filePath)
        if (!file.isFile) return
        val uri = FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)
        val shareIntent = Intent(Intent.ACTION_SEND).apply {
            type = "audio/wav"
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(Intent.createChooser(shareIntent, "分享导出的 WAV 作品"))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SingeeAppScaffold(
    state: dev.singee.android.ui.SingeeUiState,
    viewModel: SingeeViewModel,
    onRequestMediaProjection: () -> Unit,
    onImportAccompaniment: () -> Unit,
    onToggleLevelPreview: () -> Unit,
    onToggleRecording: () -> Unit,
    onShareExport: (String) -> Unit,
    onPickModelOnnx: (String) -> Unit,
) {
    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = state.activeTab.label,
                        fontWeight = FontWeight.SemiBold,
                    )
                },
            )
        },
        bottomBar = {
            NavigationBar {
                NavigationBarItem(
                    selected = state.activeTab == AndroidWorkspaceTab.RECORD,
                    onClick = { viewModel.selectTab(AndroidWorkspaceTab.RECORD) },
                    icon = { Icon(Icons.Rounded.Mic, contentDescription = "录音") },
                    label = { Text("录音") },
                )
                NavigationBarItem(
                    selected = state.activeTab == AndroidWorkspaceTab.PROJECTS,
                    onClick = { viewModel.selectTab(AndroidWorkspaceTab.PROJECTS) },
                    icon = { Icon(Icons.Rounded.LibraryMusic, contentDescription = "作品") },
                    label = { Text("作品") },
                )
                NavigationBarItem(
                    selected = state.activeTab == AndroidWorkspaceTab.SETTINGS,
                    onClick = { viewModel.selectTab(AndroidWorkspaceTab.SETTINGS) },
                    icon = {
                        BadgedBox(
                            badge = {
                                if (state.pendingLicensePackCount > 0) {
                                    Badge { Text("${state.pendingLicensePackCount}") }
                                }
                            },
                        ) {
                            Icon(Icons.Rounded.Settings, contentDescription = "设置")
                        }
                    },
                    label = { Text("设置") },
                )
            }
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            val banner = state.bannerMessage
            if (banner != null) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 6.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(
                            if (state.bannerIsError) {
                                SingeeColors.DangerRed.copy(alpha = 0.14f)
                            } else {
                                SingeeColors.OkGreen.copy(alpha = 0.14f)
                            },
                        )
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = banner,
                        style = MaterialTheme.typography.bodySmall,
                        color = if (state.bannerIsError) SingeeColors.DangerRed else MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.weight(1f),
                    )
                    IconButton(onClick = { viewModel.dismissBanner() }) {
                        Icon(Icons.Rounded.Close, contentDescription = "关闭提示")
                    }
                }
            }

            when (state.activeTab) {
                AndroidWorkspaceTab.RECORD -> {
                    RecordScreen(
                        state = state,
                        onSelectMode = { viewModel.switchMode(it) },
                        onRequestMediaProjection = onRequestMediaProjection,
                        onRevokeMediaProjection = { viewModel.revokeMediaProjection() },
                        onImportAccompaniment = onImportAccompaniment,
                        onChangeBgmPlaybackGain = { viewModel.setBgmPlaybackGain(it) },
                        onToggleLevelPreview = onToggleLevelPreview,
                        onToggleRecording = onToggleRecording,
                        onOpenProjects = { viewModel.selectTab(AndroidWorkspaceTab.PROJECTS) },
                        modifier = Modifier.weight(1f),
                    )
                }

                AndroidWorkspaceTab.PROJECTS -> {
                    ProjectsScreen(
                        state = state,
                        onOpenProject = { viewModel.openProjectEditor(it) },
                        onCloseEditor = { viewModel.closeProjectEditor() },
                        onRenameProject = { viewModel.renameSelectedProject(it) },
                        onDeleteProject = { viewModel.deleteSelectedProject() },
                        onTogglePlayback = { viewModel.togglePlayback() },
                        onStopPlayback = { viewModel.stopPlayback() },
                        onSeekPlayback = { viewModel.seekPlayback(it) },
                        onChangeVocalGainDb = { viewModel.updateMixVocalGainDb(it) },
                        onChangeBgmGainDb = { viewModel.updateMixBgmGainDb(it) },
                        onChangeAlignmentOffsetMs = { viewModel.updateMixAlignmentOffsetMs(it) },
                        onChangeOriginalVocalMix = { viewModel.updateMixOriginalVocalMix(it) },
                        onToggleUseCleanVocal = { viewModel.updateMixUseCleanVocal(it) },
                        onRunOneClickOptimize = { viewModel.runOneClickOptimizeSelectedProject() },
                        onSeparateBgm = { viewModel.separateSelectedProjectBgm() },
                        onExtractCleanVocal = { viewModel.extractCleanVocalForSelectedProject() },
                        onCancelAiJob = { viewModel.cancelActiveAiJob() },
                        onToggleVocalMute = { viewModel.toggleVocalMute() },
                        onToggleBgmMute = { viewModel.toggleBgmMute() },
                        onToggleSolo = { viewModel.toggleSolo(it) },
                        onSaveMix = { viewModel.saveSelectedMix() },
                        onSelectPolishPreset = { viewModel.selectPolishPreset(it) },
                        onUpdatePolishSlider = { viewModel.updatePolishSlider(it) },
                        onUpdatePolishKey = { root, scale, manual -> viewModel.updatePolishKey(root, scale, manual) },
                        onToggleDryCompare = { viewModel.toggleDryCompare() },
                        onApplyAutoBalance = { viewModel.applyAutoBalance() },
                        onEnsureNotesAnalyzed = { viewModel.ensureNotesAnalyzedForEditor() },
                        onUpdateNoteEdit = { id, semi, mode -> viewModel.updateNoteEdit(id, semi, mode) },
                        onResetAllNoteEdits = { viewModel.resetAllNoteEdits() },
                        onExportWav = { viewModel.exportSelectedWav() },
                        onShareExport = onShareExport,
                        modifier = Modifier.weight(1f),
                    )
                }

                AndroidWorkspaceTab.SETTINGS -> {
                    SettingsScreen(
                        state = state,
                        onSelectAppearanceMode = { viewModel.setAppearanceMode(it) },
                        onSelectDefaultPolishPreset = { viewModel.setDefaultPolishPreset(it) },
                        onDownloadModelPack = { viewModel.downloadModelPack(it) },
                        onCancelModelDownload = { viewModel.cancelModelPackDownload(it) },
                        onPickModelOnnx = onPickModelOnnx,
                        onAcceptModelLicense = { viewModel.acceptModelPackLicense(it) },
                        onRemoveModelPack = { viewModel.removeModelPack(it) },
                        onRescanStagingModels = { viewModel.rescanStagingModels() },
                        onToggleEchoUseAi = { viewModel.setEchoUseAiResidualCleanup(it) },
                        modifier = Modifier.weight(1f),
                    )
                }
            }
        }
    }
}
