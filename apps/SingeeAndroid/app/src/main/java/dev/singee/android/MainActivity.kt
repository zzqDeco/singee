// SPDX-License-Identifier: Apache-2.0

package dev.singee.android

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.graphics.Color as AndroidColor
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.AutoFixHigh
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.IosShare
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.Save
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import dev.singee.android.audio.SingeeCaptureService
import dev.singee.android.i18n.AppLanguage
import dev.singee.android.i18n.SingeeI18n
import dev.singee.android.ui.AndroidSoloTrack
import dev.singee.android.ui.AndroidWorkspaceTab
import dev.singee.android.ui.AppearanceMode
import dev.singee.android.ui.ExportShareBottomSheet
import dev.singee.android.ui.FloatingToastBanner
import dev.singee.android.ui.ProjectsScreen
import dev.singee.android.ui.RecordScreen
import dev.singee.android.ui.SettingsScreen
import dev.singee.android.ui.SettingsSubpage
import dev.singee.android.ui.SingeeColors
import dev.singee.android.ui.SingeeTheme
import dev.singee.android.ui.SingeeUiState
import dev.singee.android.ui.SingeeViewModel
import dev.singee.android.ui.StudioStatusPill
import dev.singee.android.ui.isSingeeDarkTheme
import dev.singee.android.ui.singeeString
import uniffi.singee_bridge.AccompanimentMode
import uniffi.singee_bridge.MusicalScale
import uniffi.singee_bridge.NoteEditMode
import uniffi.singee_bridge.VocalPolishConfig
import uniffi.singee_bridge.VocalPolishPreset
import java.io.File

class MainActivity : ComponentActivity() {
    private val viewModel: SingeeViewModel by viewModels()
    private var serviceBound = false
    private var pendingAfterMicPermission: (() -> Unit)? = null
    private var pendingModelImportPackId: String? = null
    private var selectedCoverPhotoUri by mutableStateOf<Uri?>(null)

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

    private val coverPhotoPickerLauncher = registerForActivityResult(
        ActivityResultContracts.PickVisualMedia(),
    ) { uri ->
        if (uri != null) {
            selectedCoverPhotoUri = uri
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val serviceIntent = Intent(this, SingeeCaptureService::class.java)
        startService(serviceIntent)
        bindService(serviceIntent, serviceConnection, Context.BIND_AUTO_CREATE)

        setContent {
            val state by viewModel.uiState.collectAsState()
            val darkTheme = isSingeeDarkTheme(state.appearanceMode)
            DisposableEffect(darkTheme) {
                enableEdgeToEdge(
                    statusBarStyle = if (darkTheme) {
                        SystemBarStyle.dark(AndroidColor.TRANSPARENT)
                    } else {
                        SystemBarStyle.light(AndroidColor.TRANSPARENT, AndroidColor.TRANSPARENT)
                    },
                    navigationBarStyle = if (darkTheme) {
                        SystemBarStyle.dark(AndroidColor.TRANSPARENT)
                    } else {
                        SystemBarStyle.light(AndroidColor.TRANSPARENT, AndroidColor.TRANSPARENT)
                    },
                )
                onDispose {}
            }

            val baseContext = LocalContext.current
            val localizedContext = remember(baseContext, state.appLanguage) {
                SingeeI18n.buildLocalizedContext(baseContext, state.appLanguage)
            }
            CompositionLocalProvider(
                LocalContext provides localizedContext,
                LocalConfiguration provides localizedContext.resources.configuration,
            ) {
                SingeeTheme(appearanceMode = state.appearanceMode) {
                    SingeeAppScaffold(
                        state = state,
                        coverPhotoUri = selectedCoverPhotoUri,
                        onSelectTab = { viewModel.selectTab(it) },
                        onDismissBanner = { viewModel.dismissBanner() },
                        onSelectMode = { viewModel.switchMode(it) },
                        onRequestMediaProjection = {
                            ensureMicPermissionThen { requestMediaProjection() }
                        },
                        onRevokeMediaProjection = { viewModel.revokeMediaProjection() },
                        onImportAccompaniment = {
                            accompanimentPickerLauncher.launch(arrayOf("audio/*", "video/*"))
                        },
                        onChangeBgmPlaybackGain = { viewModel.setBgmPlaybackGain(it) },
                        onToggleLevelPreview = {
                            ensureMicPermissionThen { viewModel.toggleLevelPreview() }
                        },
                        onToggleRecording = {
                            ensureMicPermissionThen {
                                viewModel.toggleRecording(onNeedMediaProjection = { requestMediaProjection() })
                            }
                        },
                        onOpenProject = { viewModel.openProjectEditor(it) },
                        onCloseEditor = { viewModel.closeProjectEditor() },
                        onRenameProject = { viewModel.renameSelectedProject(it) },
                        onDeleteProject = { viewModel.deleteSelectedProject() },
                        onExportSelectedWav = { viewModel.exportSelectedWav() },
                        onExportAndShareWav = { viewModel.exportAndShareSelectedWav(::shareExportedWav) },
                        onExportAndShareVinyl = { viewModel.exportVinylVideo(selectedCoverPhotoUri, ::shareExportedVideo) },
                        onCancelVinylExport = { viewModel.cancelVinylExport() },
                        onShareExport = { path -> shareExportedWav(path) },
                        onShareVideo = { path -> shareExportedVideo(path) },
                        onPickCoverPhoto = {
                            coverPhotoPickerLauncher.launch(
                                PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
                            )
                        },
                        onResetCoverPhoto = { selectedCoverPhotoUri = null },
                        onTogglePlayback = { viewModel.togglePlayback() },
                        onSeekPlayback = { viewModel.seekPlayback(it) },
                        onUpdateTrimRange = { start, end, commit -> viewModel.updateTrimRange(start, end, commit) },
                        onResetTrimRange = { viewModel.resetTrimRange() },
                        onPreviewTrimRange = { viewModel.previewTrimRange() },
                        onChangeVocalGainDb = { viewModel.updateMixVocalGainDb(it) },
                        onChangeBgmGainDb = { viewModel.updateMixBgmGainDb(it) },
                        onChangeAlignmentOffsetMs = { viewModel.updateMixAlignmentOffsetMs(it) },
                        onChangeOriginalVocalMix = { viewModel.updateMixOriginalVocalMix(it) },
                        onChangeUseCleanVocal = { viewModel.updateMixUseCleanVocal(it) },
                        onCommitMixSilently = { refreshPolish -> viewModel.commitMixChangesSilently(refreshPolish) },
                        onRunOneClickOptimize = { viewModel.runOneClickOptimizeSelectedProject() },
                        onSeparateBgm = { viewModel.separateSelectedProjectBgm() },
                        onExtractCleanVocal = { viewModel.extractCleanVocalForSelectedProject() },
                        onApplyAutoBalance = { viewModel.applyAutoBalance() },
                        onCancelAiJob = { viewModel.cancelActiveAiJob() },
                        onToggleVocalMute = { viewModel.toggleVocalMute() },
                        onToggleBgmMute = { viewModel.toggleBgmMute() },
                        onToggleSolo = { viewModel.toggleSolo(it) },
                        onSelectPolishPreset = { viewModel.selectPolishPreset(it) },
                        onUpdatePolishSlider = { viewModel.updatePolishSlider(it) },
                        onUpdatePolishKey = { root, scale, manual -> viewModel.updatePolishKey(root, scale, manual) },
                        onToggleDryCompare = { viewModel.toggleDryCompare() },
                        onEnsureNotesAnalyzed = { viewModel.ensureNotesAnalyzedForEditor() },
                        onUpdateNoteEdit = { id, semi, mode -> viewModel.updateNoteEdit(id, semi, mode) },
                        onResetAllNoteEdits = { viewModel.resetAllNoteEdits() },
                        onSelectAppearanceMode = { viewModel.setAppearanceMode(it) },
                        onSelectLanguage = { viewModel.setAppLanguage(it) },
                        onSelectDefaultPolishPreset = { viewModel.setDefaultPolishPreset(it) },
                        onDownloadModelPack = { viewModel.downloadModelPack(it) },
                        onDownloadAllAvailableModels = { viewModel.downloadAllAvailableModelPacks() },
                        onCancelModelDownload = { viewModel.cancelModelPackDownload(it) },
                        onPickModelOnnx = { packId ->
                            pendingModelImportPackId = packId
                            modelFilePickerLauncher.launch(arrayOf("*/*"))
                        },
                        onAcceptModelLicenses = { viewModel.acceptModelPackLicenses(it) },
                        onRemoveModelPacks = { viewModel.removeModelPacks(it) },
                        onRescanStagingModels = { viewModel.rescanStagingModels() },
                        onToggleEchoUseAi = { viewModel.setEchoUseAiResidualCleanup(it) },
                    )
                }
            }
        }
    }

    override fun onDestroy() {
        val snap = viewModel.uiState.value.telemetry
        if (serviceBound) {
            unbindService(serviceConnection)
            serviceBound = false
        }
        if (!isChangingConfigurations && !snap.isRecording && !snap.isMonitoring && !snap.isSystemCaptureAuthorized) {
            stopService(Intent(this, SingeeCaptureService::class.java))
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
        startActivity(
            Intent.createChooser(
                shareIntent,
                viewModel.i18n.str(R.string.share_wav_chooser_title),
            ),
        )
    }

    private fun shareExportedVideo(filePath: String) {
        val file = File(filePath)
        if (!file.isFile) return
        val uri = FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)
        val shareIntent = Intent(Intent.ACTION_SEND).apply {
            type = "video/mp4"
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(
            Intent.createChooser(
                shareIntent,
                viewModel.i18n.str(R.string.share_video_chooser_title),
            ),
        )
    }
}

/**
 * Stateless top-level Material 3 Expressive app chrome used in production and deterministic
 * Robolectric visual regression tests.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SingeeAppScaffold(
    state: SingeeUiState,
    coverPhotoUri: Uri? = null,
    initialSettingsSubpage: SettingsSubpage = SettingsSubpage.ROOT,
    initialEditorTrimMode: Boolean = false,
    initialEditorFineTuneExpanded: Boolean = false,
    onSelectTab: (AndroidWorkspaceTab) -> Unit = {},
    onDismissBanner: () -> Unit = {},
    onSelectMode: (AccompanimentMode) -> Unit = {},
    onRequestMediaProjection: () -> Unit = {},
    onRevokeMediaProjection: () -> Unit = {},
    onImportAccompaniment: () -> Unit = {},
    onChangeBgmPlaybackGain: (Float) -> Unit = {},
    onToggleLevelPreview: () -> Unit = {},
    onToggleRecording: () -> Unit = {},
    onOpenProject: (String) -> Unit = {},
    onCloseEditor: () -> Unit = {},
    onRenameProject: (String) -> Unit = {},
    onDeleteProject: () -> Unit = {},
    onExportSelectedWav: () -> Unit = {},
    onExportAndShareWav: () -> Unit = {},
    onExportAndShareVinyl: () -> Unit = {},
    onCancelVinylExport: () -> Unit = {},
    onShareExport: (String) -> Unit = {},
    onShareVideo: (String) -> Unit = {},
    onPickCoverPhoto: () -> Unit = {},
    onResetCoverPhoto: () -> Unit = {},
    onTogglePlayback: () -> Unit = {},
    onSeekPlayback: (Double) -> Unit = {},
    onUpdateTrimRange: (Double, Double?, Boolean) -> Unit = { _, _, _ -> },
    onResetTrimRange: () -> Unit = {},
    onPreviewTrimRange: () -> Unit = {},
    onChangeVocalGainDb: (Double) -> Unit = {},
    onChangeBgmGainDb: (Double) -> Unit = {},
    onChangeAlignmentOffsetMs: (Double) -> Unit = {},
    onChangeOriginalVocalMix: (Double) -> Unit = {},
    onChangeUseCleanVocal: (Boolean) -> Unit = {},
    onCommitMixSilently: (Boolean) -> Unit = {},
    onRunOneClickOptimize: () -> Unit = {},
    onSeparateBgm: () -> Unit = {},
    onExtractCleanVocal: () -> Unit = {},
    onApplyAutoBalance: () -> Unit = {},
    onCancelAiJob: () -> Unit = {},
    onToggleVocalMute: () -> Unit = {},
    onToggleBgmMute: () -> Unit = {},
    onToggleSolo: (AndroidSoloTrack) -> Unit = {},
    onSelectPolishPreset: (VocalPolishPreset?) -> Unit = {},
    onUpdatePolishSlider: ((VocalPolishConfig) -> VocalPolishConfig) -> Unit = {},
    onUpdatePolishKey: (UByte?, MusicalScale, Boolean) -> Unit = { _, _, _ -> },
    onToggleDryCompare: () -> Unit = {},
    onEnsureNotesAnalyzed: () -> Unit = {},
    onUpdateNoteEdit: (UInt, Int, NoteEditMode) -> Unit = { _, _, _ -> },
    onResetAllNoteEdits: () -> Unit = {},
    onSelectAppearanceMode: (AppearanceMode) -> Unit = {},
    onSelectLanguage: (AppLanguage) -> Unit = {},
    onSelectDefaultPolishPreset: (VocalPolishPreset) -> Unit = {},
    onDownloadModelPack: (String) -> Unit = {},
    onDownloadAllAvailableModels: () -> Unit = {},
    onCancelModelDownload: (String) -> Unit = {},
    onPickModelOnnx: (String) -> Unit = {},
    onAcceptModelLicenses: (List<String>) -> Unit = {},
    onRemoveModelPacks: (List<String>) -> Unit = {},
    onRescanStagingModels: () -> Unit = {},
    onToggleEchoUseAi: (Boolean) -> Unit = {},
) {
    val context = LocalContext.current
    val editingProject = if (state.activeTab == AndroidWorkspaceTab.PROJECTS) {
        state.editingProjectId?.let { id -> state.projects.firstOrNull { it.projectId == id } }
    } else {
        null
    }
    var settingsSubpage by remember(state.activeTab, initialSettingsSubpage) {
        mutableStateOf(initialSettingsSubpage)
    }
    var showExportSheet by remember(editingProject?.projectId) { mutableStateOf(false) }
    var showEditorMenu by remember { mutableStateOf(false) }
    var showRenameDialog by remember { mutableStateOf(false) }
    var renameDraft by remember { mutableStateOf("") }
    var showDeleteDialog by remember { mutableStateOf(false) }
    val inSettingsSubpage = state.activeTab == AndroidWorkspaceTab.SETTINGS && settingsSubpage != SettingsSubpage.ROOT
    val topBarContainer = if (editingProject != null) {
        MaterialTheme.colorScheme.surfaceContainerLow
    } else {
        MaterialTheme.colorScheme.background
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = topBarContainer,
                    titleContentColor = MaterialTheme.colorScheme.onBackground,
                    navigationIconContentColor = MaterialTheme.colorScheme.onBackground,
                    actionIconContentColor = MaterialTheme.colorScheme.onBackground,
                ),
                navigationIcon = {
                    if (editingProject != null) {
                        Box(modifier = Modifier.padding(start = 8.dp)) {
                            FilledTonalIconButton(
                                onClick = onCloseEditor,
                                colors = IconButtonDefaults.filledTonalIconButtonColors(
                                    containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                                    contentColor = MaterialTheme.colorScheme.onSurface,
                                ),
                            ) {
                                Icon(
                                    imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                                    contentDescription = singeeString(R.string.editor_back_cd),
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                        }
                    } else if (inSettingsSubpage) {
                        Box(modifier = Modifier.padding(start = 8.dp)) {
                            FilledTonalIconButton(
                                onClick = { settingsSubpage = SettingsSubpage.ROOT },
                                colors = IconButtonDefaults.filledTonalIconButtonColors(
                                    containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                                    contentColor = MaterialTheme.colorScheme.onSurface,
                                ),
                            ) {
                                Icon(
                                    imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                                    contentDescription = singeeString(R.string.editor_back_cd),
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                        }
                    }
                },
                title = {
                    if (editingProject != null) {
                        val durMs = maxOf(editingProject.vocalDurationMs, editingProject.bgmDurationMs).toLong()
                        Column(modifier = Modifier.padding(start = 4.dp)) {
                            Text(
                                text = SingeeViewModel.displayProjectTitle(editingProject, context),
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                text = SingeeViewModel.formatDurationMs(durMs),
                                style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                            )
                        }
                    } else if (inSettingsSubpage) {
                        val subTitleRes = when (settingsSubpage) {
                            SettingsSubpage.GENERAL -> R.string.settings_section_general
                            SettingsSubpage.STUDIO_AUDIO -> R.string.settings_section_studio_audio
                            SettingsSubpage.OFFLINE_AI -> R.string.settings_section_offline_ai
                            SettingsSubpage.ABOUT -> R.string.settings_section_about
                            SettingsSubpage.ROOT -> R.string.nav_settings
                        }
                        Text(
                            text = singeeString(subTitleRes),
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(start = 4.dp),
                        )
                    } else {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Text(
                                text = singeeString(state.activeTab.labelRes),
                                style = MaterialTheme.typography.headlineSmall,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (state.activeTab == AndroidWorkspaceTab.PROJECTS && state.projects.isNotEmpty()) {
                                StudioStatusPill(
                                    text = singeeString(R.string.project_count_fmt, state.projects.size),
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                },
                actions = {
                    if (editingProject != null) {
                        FilledTonalButton(
                            onClick = { showExportSheet = true },
                            enabled = !state.isSeparatingStem && !state.isExtractingCleanVocal && !state.isPolishing,
                            shape = CircleShape,
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                        ) {
                            if (state.isExporting || state.isExportingVinyl) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(16.dp),
                                    strokeWidth = 2.dp,
                                    color = MaterialTheme.colorScheme.primary,
                                )
                            } else {
                                Icon(
                                    imageVector = Icons.Rounded.IosShare,
                                    contentDescription = singeeString(R.string.editor_export_share_cd),
                                    modifier = Modifier.size(17.dp),
                                )
                                Spacer(modifier = Modifier.width(5.dp))
                                Text(
                                    text = singeeString(R.string.common_share),
                                    style = MaterialTheme.typography.labelMedium,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1,
                                )
                            }
                        }

                        Box {
                            IconButton(onClick = { showEditorMenu = true }) {
                                Icon(
                                    Icons.Rounded.MoreVert,
                                    contentDescription = singeeString(R.string.editor_options_cd),
                                )
                            }
                            DropdownMenu(
                                expanded = showEditorMenu,
                                onDismissRequest = { showEditorMenu = false },
                                shape = RoundedCornerShape(20.dp),
                                containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                            ) {
                                DropdownMenuItem(
                                    text = { Text(singeeString(R.string.editor_menu_rename)) },
                                    leadingIcon = { Icon(Icons.Rounded.Edit, null, modifier = Modifier.size(18.dp)) },
                                    onClick = {
                                        showEditorMenu = false
                                        renameDraft = SingeeViewModel.displayProjectTitle(editingProject, context)
                                        showRenameDialog = true
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text(singeeString(R.string.editor_menu_export_wav)) },
                                    leadingIcon = { Icon(Icons.Rounded.Save, null, modifier = Modifier.size(18.dp)) },
                                    enabled = !state.isBusyProcessingAi,
                                    onClick = {
                                        showEditorMenu = false
                                        onExportSelectedWav()
                                    },
                                )
                                if (editingProject.hasCleanVocal) {
                                    DropdownMenuItem(
                                        text = {
                                            Text(
                                                singeeString(
                                                    if (state.mixUseCleanVocal) {
                                                        R.string.editor_menu_use_raw_vocal
                                                    } else {
                                                        R.string.editor_menu_use_clean_vocal
                                                    },
                                                ),
                                            )
                                        },
                                        leadingIcon = { Icon(Icons.Rounded.GraphicEq, null, modifier = Modifier.size(18.dp)) },
                                        onClick = {
                                            showEditorMenu = false
                                            onChangeUseCleanVocal(!state.mixUseCleanVocal)
                                        },
                                    )
                                }
                                if (state.polishResult != null) {
                                    DropdownMenuItem(
                                        text = { Text(singeeString(R.string.editor_menu_auto_balance)) },
                                        leadingIcon = { Icon(Icons.Rounded.Tune, null, modifier = Modifier.size(18.dp)) },
                                        onClick = {
                                            showEditorMenu = false
                                            onApplyAutoBalance()
                                        },
                                    )
                                }
                                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f))
                                if (editingProject.hasBgm) {
                                    DropdownMenuItem(
                                        text = {
                                            Text(
                                                singeeString(
                                                    if (editingProject.hasBgmInstrumental) {
                                                        R.string.editor_menu_reseparate_bgm
                                                    } else {
                                                        R.string.editor_menu_separate_bgm
                                                    },
                                                ),
                                            )
                                        },
                                        leadingIcon = { Icon(Icons.Rounded.AutoFixHigh, null, modifier = Modifier.size(18.dp)) },
                                        enabled = !state.isBusyProcessingAi,
                                        onClick = {
                                            showEditorMenu = false
                                            onSeparateBgm()
                                        },
                                    )
                                }
                                DropdownMenuItem(
                                    text = {
                                        Text(
                                            singeeString(
                                                if (editingProject.hasCleanVocal) {
                                                    R.string.editor_menu_reextract_clean_vocal
                                                } else {
                                                    R.string.editor_menu_extract_clean_vocal
                                                },
                                            ),
                                        )
                                    },
                                    leadingIcon = { Icon(Icons.Rounded.AutoFixHigh, null, modifier = Modifier.size(18.dp)) },
                                    enabled = !state.isBusyProcessingAi,
                                    onClick = {
                                        showEditorMenu = false
                                        onExtractCleanVocal()
                                    },
                                )
                                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f))
                                DropdownMenuItem(
                                    text = { Text(singeeString(R.string.editor_menu_delete), color = SingeeColors.DangerRed) },
                                    leadingIcon = {
                                        Icon(
                                            Icons.Rounded.Delete,
                                            null,
                                            tint = SingeeColors.DangerRed,
                                            modifier = Modifier.size(18.dp),
                                        )
                                    },
                                    enabled = !state.isBusyProcessingAi,
                                    onClick = {
                                        showEditorMenu = false
                                        showDeleteDialog = true
                                    },
                                )
                            }
                        }
                    }
                },
            )
        },
        bottomBar = {
            if (editingProject == null) {
                NavigationBar(
                    containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                    tonalElevation = 0.dp,
                ) {
                    val itemColors = NavigationBarItemDefaults.colors(
                        selectedIconColor = MaterialTheme.colorScheme.onPrimaryContainer,
                        selectedTextColor = MaterialTheme.colorScheme.onSurface,
                        indicatorColor = MaterialTheme.colorScheme.primaryContainer,
                        unselectedIconColor = MaterialTheme.colorScheme.onSurfaceVariant,
                        unselectedTextColor = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    val recordLabel = singeeString(R.string.nav_record)
                    val projectsLabel = singeeString(R.string.nav_projects)
                    val settingsLabel = singeeString(R.string.nav_settings)
                    NavigationBarItem(
                        selected = state.activeTab == AndroidWorkspaceTab.RECORD,
                        onClick = { onSelectTab(AndroidWorkspaceTab.RECORD) },
                        icon = { Icon(Icons.Rounded.Mic, contentDescription = recordLabel) },
                        label = {
                            Text(
                                recordLabel,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                fontWeight = if (state.activeTab == AndroidWorkspaceTab.RECORD) {
                                    FontWeight.Bold
                                } else {
                                    FontWeight.Medium
                                },
                            )
                        },
                        colors = itemColors,
                    )
                    NavigationBarItem(
                        selected = state.activeTab == AndroidWorkspaceTab.PROJECTS,
                        onClick = { onSelectTab(AndroidWorkspaceTab.PROJECTS) },
                        icon = { Icon(Icons.Rounded.LibraryMusic, contentDescription = projectsLabel) },
                        label = {
                            Text(
                                projectsLabel,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                fontWeight = if (state.activeTab == AndroidWorkspaceTab.PROJECTS) {
                                    FontWeight.Bold
                                } else {
                                    FontWeight.Medium
                                },
                            )
                        },
                        colors = itemColors,
                    )
                    NavigationBarItem(
                        selected = state.activeTab == AndroidWorkspaceTab.SETTINGS,
                        onClick = { onSelectTab(AndroidWorkspaceTab.SETTINGS) },
                        icon = {
                            BadgedBox(
                                badge = {
                                    if (state.pendingLicensePackCount > 0) {
                                        Badge(containerColor = MaterialTheme.colorScheme.primary) {
                                            Text("${state.pendingLicensePackCount}")
                                        }
                                    }
                                },
                            ) {
                                Icon(Icons.Rounded.Settings, contentDescription = settingsLabel)
                            }
                        },
                        label = {
                            Text(
                                settingsLabel,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                fontWeight = if (state.activeTab == AndroidWorkspaceTab.SETTINGS) {
                                    FontWeight.Bold
                                } else {
                                    FontWeight.Medium
                                },
                            )
                        },
                        colors = itemColors,
                    )
                }
            }
        },
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .background(MaterialTheme.colorScheme.background),
        ) {
            when (state.activeTab) {
                AndroidWorkspaceTab.RECORD -> {
                    RecordScreen(
                        state = state,
                        onSelectMode = onSelectMode,
                        onImportAccompaniment = onImportAccompaniment,
                        onChangeBgmPlaybackGain = onChangeBgmPlaybackGain,
                        onToggleLevelPreview = onToggleLevelPreview,
                        onToggleRecording = onToggleRecording,
                    )
                }

                AndroidWorkspaceTab.PROJECTS -> {
                    ProjectsScreen(
                        state = state,
                        initialTrimMode = initialEditorTrimMode,
                        initialFineTuneExpanded = initialEditorFineTuneExpanded,
                        onGoToRecord = { onSelectTab(AndroidWorkspaceTab.RECORD) },
                        onOpenProject = onOpenProject,
                        onCloseEditor = onCloseEditor,
                        onTogglePlayback = onTogglePlayback,
                        onSeekPlayback = onSeekPlayback,
                        onUpdateTrimRange = onUpdateTrimRange,
                        onResetTrimRange = onResetTrimRange,
                        onPreviewTrimRange = onPreviewTrimRange,
                        onChangeVocalGainDb = onChangeVocalGainDb,
                        onChangeBgmGainDb = onChangeBgmGainDb,
                        onChangeAlignmentOffsetMs = onChangeAlignmentOffsetMs,
                        onChangeOriginalVocalMix = onChangeOriginalVocalMix,
                        onChangeUseCleanVocal = onChangeUseCleanVocal,
                        onCommitMixSilently = onCommitMixSilently,
                        onRunOneClickOptimize = onRunOneClickOptimize,
                        onApplyAutoBalance = onApplyAutoBalance,
                        onCancelAiJob = onCancelAiJob,
                        onToggleVocalMute = onToggleVocalMute,
                        onToggleBgmMute = onToggleBgmMute,
                        onToggleSolo = onToggleSolo,
                        onSelectPolishPreset = onSelectPolishPreset,
                        onUpdatePolishSlider = onUpdatePolishSlider,
                        onUpdatePolishKey = onUpdatePolishKey,
                        onToggleDryCompare = onToggleDryCompare,
                        onEnsureNotesAnalyzed = onEnsureNotesAnalyzed,
                        onUpdateNoteEdit = onUpdateNoteEdit,
                        onResetAllNoteEdits = onResetAllNoteEdits,
                        onShareExport = onShareExport,
                    )
                }

                AndroidWorkspaceTab.SETTINGS -> {
                    SettingsScreen(
                        state = state,
                        subpage = settingsSubpage,
                        onNavigateSubpage = { settingsSubpage = it },
                        onSelectAppearanceMode = onSelectAppearanceMode,
                        onSelectLanguage = onSelectLanguage,
                        onSelectDefaultPolishPreset = onSelectDefaultPolishPreset,
                        onDownloadModelPack = onDownloadModelPack,
                        onDownloadAllAvailableModels = onDownloadAllAvailableModels,
                        onCancelModelDownload = onCancelModelDownload,
                        onPickModelOnnx = onPickModelOnnx,
                        onAcceptModelLicenses = onAcceptModelLicenses,
                        onRemoveModelPacks = onRemoveModelPacks,
                        onRescanStagingModels = onRescanStagingModels,
                        onToggleEchoUseAi = onToggleEchoUseAi,
                    )
                }
            }

            // Floating overlay toast (never shifts layout)
            FloatingToastBanner(
                message = state.bannerMessage,
                isError = state.bannerIsError,
                onDismiss = onDismissBanner,
                modifier = Modifier.align(Alignment.TopCenter),
            )
        }
    }

    if (showExportSheet && editingProject != null) {
        ExportShareBottomSheet(
            state = state,
            songTitle = SingeeViewModel.displayProjectTitle(editingProject, context),
            coverUri = coverPhotoUri,
            onPickCoverPhoto = onPickCoverPhoto,
            onResetCoverPhoto = onResetCoverPhoto,
            onExportAndShareWav = onExportAndShareWav,
            onExportAndShareVinyl = onExportAndShareVinyl,
            onCancelVinylExport = onCancelVinylExport,
            onShareExistingVideo = onShareVideo,
            onDismiss = { showExportSheet = false },
        )
    }

    if (showRenameDialog && editingProject != null) {
        AlertDialog(
            onDismissRequest = { showRenameDialog = false },
            shape = RoundedCornerShape(28.dp),
            containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
            title = { Text(singeeString(R.string.editor_menu_rename), fontWeight = FontWeight.Bold) },
            text = {
                OutlinedTextField(
                    value = renameDraft,
                    onValueChange = { renameDraft = it },
                    singleLine = true,
                    shape = RoundedCornerShape(16.dp),
                    label = { Text(singeeString(R.string.dialog_rename_label)) },
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    showRenameDialog = false
                    onRenameProject(renameDraft)
                }) {
                    Text(singeeString(R.string.common_ok), fontWeight = FontWeight.Bold)
                }
            },
            dismissButton = {
                TextButton(onClick = { showRenameDialog = false }) {
                    Text(singeeString(R.string.common_cancel))
                }
            },
        )
    }

    if (showDeleteDialog && editingProject != null) {
        AlertDialog(
            onDismissRequest = { showDeleteDialog = false },
            shape = RoundedCornerShape(28.dp),
            containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
            title = { Text(singeeString(R.string.editor_menu_delete), fontWeight = FontWeight.Bold) },
            text = {
                Text(
                    singeeString(
                        R.string.dialog_delete_message_fmt,
                        SingeeViewModel.displayProjectTitle(editingProject, context),
                    ),
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    showDeleteDialog = false
                    onDeleteProject()
                }) {
                    Text(
                        singeeString(R.string.common_delete),
                        color = SingeeColors.DangerRed,
                        fontWeight = FontWeight.Bold,
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteDialog = false }) {
                    Text(singeeString(R.string.common_cancel))
                }
            },
        )
    }
}
