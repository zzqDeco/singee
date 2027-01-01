// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import android.text.format.Formatter
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.HelpOutline
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.Palette
import androidx.compose.material.icons.rounded.Policy
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.singee.android.R
import dev.singee.android.i18n.AppLanguage
import dev.singee.android.ml.AndroidModelPackCatalog
import dev.singee.android.ml.AndroidModelPackState
import uniffi.singee_bridge.VocalPolishPreset

private const val PRIVACY_POLICY_URL = "https://zzqdeco.github.io/singee/privacy.html"
private const val SUPPORT_URL = "https://zzqdeco.github.io/singee/support.html"

enum class SettingsSubpage {
    ROOT,
    GENERAL,
    STUDIO_AUDIO,
    OFFLINE_AI,
    ABOUT,
}

private enum class ActiveSettingsSheet {
    APPEARANCE,
    LANGUAGE,
    POLISH_PRESET,
    DIAGNOSTICS,
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    state: SingeeUiState,
    subpage: SettingsSubpage,
    onNavigateSubpage: (SettingsSubpage) -> Unit,
    onSelectAppearanceMode: (AppearanceMode) -> Unit,
    onSelectLanguage: (AppLanguage) -> Unit,
    onSelectDefaultPolishPreset: (VocalPolishPreset) -> Unit,
    onDownloadModelPack: (String) -> Unit,
    onDownloadAllAvailableModels: () -> Unit,
    onCancelModelDownload: (String) -> Unit,
    onPickModelOnnx: (String) -> Unit,
    onAcceptModelLicenses: (List<String>) -> Unit,
    onRemoveModelPacks: (List<String>) -> Unit,
    onRescanStagingModels: () -> Unit,
    onToggleEchoUseAi: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val uriHandler = LocalUriHandler.current
    val presetChoices = listOf(
        VocalPolishPreset.NATURAL,
        VocalPolishPreset.POP_KTV,
        VocalPolishPreset.STUDIO,
        VocalPolishPreset.WARM_FOLK,
        VocalPolishPreset.LIGHT_ELECTRO,
    )

    var activeSheet by remember { mutableStateOf<ActiveSettingsSheet?>(null) }
    var licenseDialogItems by remember { mutableStateOf<List<AndroidModelPackUiItem>?>(null) }

    BackHandler(enabled = subpage != SettingsSubpage.ROOT) {
        onNavigateSubpage(SettingsSubpage.ROOT)
    }

    val currentLanguageLabel = if (state.appLanguage == AppLanguage.SYSTEM) {
        singeeString(R.string.common_language_system)
    } else {
        state.appLanguage.autonym
    }
    val projectsBytesText = Formatter.formatShortFileSize(context, state.projectsStorageBytes)
    val modelsBytesText = Formatter.formatShortFileSize(context, state.modelsStorageBytes)

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        when (subpage) {
            SettingsSubpage.ROOT -> {
                // Group 1: Preferences & Studio Engine (M3 Expressive Segmented Grouped List)
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    StudioSegmentedCardItem(
                        index = 0,
                        count = 3,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                        onClick = { onNavigateSubpage(SettingsSubpage.GENERAL) },
                    ) {
                        SettingsRowContent(
                            icon = Icons.Rounded.Settings,
                            iconTint = MaterialTheme.colorScheme.primary,
                            title = singeeString(R.string.settings_section_general),
                            subtitle = singeeString(R.string.settings_general_subtitle),
                            trailingText = singeeString(state.appearanceMode.labelRes),
                        )
                    }

                    StudioSegmentedCardItem(
                        index = 1,
                        count = 3,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                        onClick = { onNavigateSubpage(SettingsSubpage.STUDIO_AUDIO) },
                    ) {
                        SettingsRowContent(
                            icon = Icons.Rounded.GraphicEq,
                            iconTint = MaterialTheme.colorScheme.secondary,
                            title = singeeString(R.string.settings_section_studio_audio),
                            subtitle = singeeString(R.string.settings_studio_audio_subtitle),
                            trailingText = singeeString(SingeeViewModel.presetLabelRes(state.defaultPolishPreset)),
                        )
                    }

                    StudioSegmentedCardItem(
                        index = 2,
                        count = 3,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                        onClick = { onNavigateSubpage(SettingsSubpage.OFFLINE_AI) },
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 44.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(14.dp),
                        ) {
                            SettingsIconBadge(
                                icon = Icons.Rounded.AutoAwesome,
                                tint = MaterialTheme.colorScheme.tertiary,
                            )

                            Column(
                                modifier = Modifier.weight(1f),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                            ) {
                                Text(
                                    text = singeeString(R.string.settings_section_offline_ai),
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                Text(
                                    text = singeeString(R.string.settings_offline_ai_subtitle),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }

                            if (state.pendingLicensePackCount > 0) {
                                StudioStatusPill(
                                    text = singeeString(R.string.settings_models_pending_fmt, state.pendingLicensePackCount),
                                    tint = MaterialTheme.colorScheme.secondary,
                                )
                            } else {
                                StudioStatusPill(
                                    text = singeeString(R.string.settings_models_ready_fmt, state.readyCapabilityCount, 5),
                                    tint = if (state.readyCapabilityCount == 5) {
                                        SingeeColors.OkGreen
                                    } else {
                                        MaterialTheme.colorScheme.onSurfaceVariant
                                    },
                                )
                            }

                            Icon(
                                imageVector = Icons.Rounded.ChevronRight,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(20.dp),
                            )
                        }
                    }
                }

                // Group 2: About & Diagnostics
                StudioSegmentedCardItem(
                    index = 0,
                    count = 1,
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                    onClick = { onNavigateSubpage(SettingsSubpage.ABOUT) },
                ) {
                    SettingsRowContent(
                        icon = Icons.Rounded.Info,
                        iconTint = MaterialTheme.colorScheme.onSurfaceVariant,
                        title = singeeString(R.string.settings_section_about),
                        subtitle = singeeString(R.string.settings_about_subtitle),
                        trailingText = "v${state.coreVersion}",
                    )
                }
            }

            SettingsSubpage.GENERAL -> {
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    StudioSegmentedCardItem(
                        index = 0,
                        count = 2,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                        onClick = { activeSheet = ActiveSettingsSheet.APPEARANCE },
                    ) {
                        SettingsRowContent(
                            icon = Icons.Rounded.Palette,
                            iconTint = MaterialTheme.colorScheme.primary,
                            title = singeeString(R.string.settings_appearance_title),
                            trailingText = singeeString(state.appearanceMode.labelRes),
                        )
                    }

                    StudioSegmentedCardItem(
                        index = 1,
                        count = 2,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                        onClick = { activeSheet = ActiveSettingsSheet.LANGUAGE },
                    ) {
                        SettingsRowContent(
                            icon = Icons.Rounded.Language,
                            iconTint = MaterialTheme.colorScheme.secondary,
                            title = singeeString(R.string.settings_language_title),
                            trailingText = currentLanguageLabel,
                        )
                    }
                }
            }

            SettingsSubpage.STUDIO_AUDIO -> {
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    StudioSegmentedCardItem(
                        index = 0,
                        count = 2,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                        onClick = { activeSheet = ActiveSettingsSheet.POLISH_PRESET },
                    ) {
                        SettingsRowContent(
                            icon = Icons.Rounded.Tune,
                            iconTint = MaterialTheme.colorScheme.primary,
                            title = singeeString(R.string.settings_default_preset_title),
                            trailingText = singeeString(SingeeViewModel.presetLabelRes(state.defaultPolishPreset)),
                        )
                    }

                    StudioSegmentedCardItem(
                        index = 1,
                        count = 2,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 44.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Column(
                                modifier = Modifier.weight(1f).padding(end = 14.dp),
                                verticalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                Text(
                                    text = singeeString(R.string.settings_echo_ai_title),
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                Text(
                                    text = singeeString(R.string.settings_echo_ai_subtitle),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            Switch(
                                checked = state.echoUseAiResidualCleanup,
                                onCheckedChange = onToggleEchoUseAi,
                            )
                        }
                    }
                }
            }

            SettingsSubpage.OFFLINE_AI -> {
                OfflineAiManagerSubpageContent(
                    state = state,
                    onDownloadModelPack = onDownloadModelPack,
                    onDownloadAllAvailableModels = onDownloadAllAvailableModels,
                    onCancelModelDownload = onCancelModelDownload,
                    onPickModelOnnx = onPickModelOnnx,
                    onRequestReviewLicenses = { items -> licenseDialogItems = items },
                    onRemoveModelPacks = onRemoveModelPacks,
                    onRescanStagingModels = onRescanStagingModels,
                )
            }

            SettingsSubpage.ABOUT -> {
                StudioSurfaceCard(contentPadding = PaddingValues(16.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(14.dp),
                    ) {
                        SettingsIconBadge(
                            icon = Icons.Rounded.Storage,
                            tint = MaterialTheme.colorScheme.secondary,
                        )
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                text = singeeString(R.string.settings_storage_title),
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Text(
                                text = singeeString(
                                    R.string.settings_storage_summary_fmt,
                                    state.projects.size,
                                    projectsBytesText,
                                    modelsBytesText,
                                ),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }

                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    StudioSegmentedCardItem(
                        index = 0,
                        count = 3,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                        onClick = { runCatching { uriHandler.openUri(PRIVACY_POLICY_URL) } },
                    ) {
                        SettingsRowContent(
                            icon = Icons.Rounded.Policy,
                            iconTint = MaterialTheme.colorScheme.secondary,
                            title = singeeString(R.string.settings_privacy_policy),
                            trailingIcon = Icons.AutoMirrored.Rounded.OpenInNew,
                        )
                    }

                    StudioSegmentedCardItem(
                        index = 1,
                        count = 3,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                        onClick = { runCatching { uriHandler.openUri(SUPPORT_URL) } },
                    ) {
                        SettingsRowContent(
                            icon = Icons.AutoMirrored.Rounded.HelpOutline,
                            iconTint = SingeeColors.OkGreen,
                            title = singeeString(R.string.settings_support_faq),
                            trailingIcon = Icons.AutoMirrored.Rounded.OpenInNew,
                        )
                    }

                    StudioSegmentedCardItem(
                        index = 2,
                        count = 3,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                        onClick = { activeSheet = ActiveSettingsSheet.DIAGNOSTICS },
                    ) {
                        SettingsRowContent(
                            icon = Icons.Rounded.Info,
                            iconTint = MaterialTheme.colorScheme.onSurfaceVariant,
                            title = singeeString(R.string.settings_diagnostics_title),
                            subtitle = singeeString(R.string.settings_diagnostics_subtitle_fmt, state.coreVersion),
                        )
                    }
                }
            }
        }

        Spacer(modifier = Modifier.height(14.dp))
    }

    // Modal Bottom Sheets
    when (activeSheet) {
        ActiveSettingsSheet.APPEARANCE -> {
            SelectionBottomSheet(
                title = singeeString(R.string.settings_appearance_title),
                options = AppearanceMode.entries.map { mode -> mode to singeeString(mode.labelRes) },
                selected = state.appearanceMode,
                onSelect = {
                    onSelectAppearanceMode(it)
                    activeSheet = null
                },
                onDismiss = { activeSheet = null },
            )
        }

        ActiveSettingsSheet.LANGUAGE -> {
            SelectionBottomSheet(
                title = singeeString(R.string.settings_language_title),
                options = AppLanguage.entries.map { lang ->
                    val label = if (lang == AppLanguage.SYSTEM) {
                        singeeString(R.string.common_language_system)
                    } else {
                        lang.autonym
                    }
                    lang to label
                },
                selected = state.appLanguage,
                onSelect = {
                    onSelectLanguage(it)
                    activeSheet = null
                },
                onDismiss = { activeSheet = null },
            )
        }

        ActiveSettingsSheet.POLISH_PRESET -> {
            SelectionBottomSheet(
                title = singeeString(R.string.settings_default_preset_title),
                options = presetChoices.map { preset ->
                    preset to singeeString(SingeeViewModel.presetLabelRes(preset))
                },
                selected = state.defaultPolishPreset,
                onSelect = {
                    onSelectDefaultPolishPreset(it)
                    activeSheet = null
                },
                onDismiss = { activeSheet = null },
            )
        }

        ActiveSettingsSheet.DIAGNOSTICS -> {
            DiagnosticsBottomSheet(
                state = state,
                onDismiss = { activeSheet = null },
            )
        }

        null -> Unit
    }

    val pendingItems = licenseDialogItems
    if (!pendingItems.isNullOrEmpty()) {
        val hasNonCommercial = pendingItems.any { it.entry.nonCommercialOnly }
        AlertDialog(
            onDismissRequest = { licenseDialogItems = null },
            shape = RoundedCornerShape(28.dp),
            containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
            title = { Text(singeeString(R.string.settings_license_dialog_title), fontWeight = FontWeight.Bold) },
            text = {
                Column(
                    modifier = Modifier.verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    if (pendingItems.size > 1) {
                        Text(
                            text = singeeString(R.string.settings_license_batch_intro),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    if (hasNonCommercial) {
                        Text(
                            text = singeeString(R.string.settings_non_commercial_notice),
                            style = MaterialTheme.typography.bodySmall,
                            color = SingeeColors.DangerRed,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                    pendingItems.forEachIndexed { idx, item ->
                        if (idx > 0) {
                            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f))
                        }
                        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(
                                text = singeeString(item.entry.displayNameRes),
                                fontWeight = FontWeight.Bold,
                                style = MaterialTheme.typography.bodyMedium,
                            )
                            Text(
                                text = singeeString(R.string.settings_license_label_fmt, item.entry.weightsLicense),
                                style = MaterialTheme.typography.bodySmall,
                            )
                            Text(
                                text = singeeString(R.string.settings_attribution_label_fmt, item.entry.attribution),
                                style = MaterialTheme.typography.bodySmall,
                            )
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        val ids = pendingItems.map { it.entry.id }
                        licenseDialogItems = null
                        onAcceptModelLicenses(ids)
                    },
                ) {
                    Text(singeeString(R.string.settings_license_accept_enable), fontWeight = FontWeight.Bold)
                }
            },
            dismissButton = {
                TextButton(onClick = { licenseDialogItems = null }) {
                    Text(singeeString(R.string.common_cancel))
                }
            },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun OfflineAiManagerSubpageContent(
    state: SingeeUiState,
    onDownloadModelPack: (String) -> Unit,
    onDownloadAllAvailableModels: () -> Unit,
    onCancelModelDownload: (String) -> Unit,
    onPickModelOnnx: (String) -> Unit,
    onRequestReviewLicenses: (List<AndroidModelPackUiItem>) -> Unit,
    onRemoveModelPacks: (List<String>) -> Unit,
    onRescanStagingModels: () -> Unit,
) {
    val busy = state.isSeparatingStem || state.isExtractingCleanVocal || state.isPolishing
    var showOverflowMenu by remember { mutableStateOf(false) }
    var expandVoxGlueSubweights by remember { mutableStateOf(false) }

    val stemItem = state.modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.STEM_VOCAL_REMOVAL_ID }
    val denoiseItem = state.modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.VOCAL_DENOISE_ID }
    val fcpeItem = state.modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.PITCH_FCPE_ID }
    val voxtuneItem = state.modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.PITCH_VOXTUNE_ID }
    val voxGlueGeneral = state.modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.VOXGLUE_GENERAL_ID }
    val voxGlueDfnet3 = state.modelPacks.firstOrNull { it.entry.id == AndroidModelPackCatalog.VOXGLUE_DFNET3_ID }
    val pendingItems = state.modelPacks.filter { it.state is AndroidModelPackState.InstalledPendingLicense }
    val hasDownloadableMissing = state.modelPacks.any { it.entry.downloadUrl != null && !it.state.isInstalled }

    // Capability summary card
    StudioSurfaceCard(
        cornerRadius = 24.dp,
        containerColor = MaterialTheme.colorScheme.surfaceContainer,
        borderColor = MaterialTheme.colorScheme.tertiary.copy(alpha = 0.24f),
        contentPadding = PaddingValues(16.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            StudioStatusPill(
                text = singeeString(R.string.settings_models_ready_fmt, state.readyCapabilityCount, 5),
                tint = if (state.readyCapabilityCount == 5) {
                    SingeeColors.OkGreen
                } else {
                    MaterialTheme.colorScheme.tertiary
                },
            )

            Box {
                IconButton(onClick = { showOverflowMenu = true }) {
                    Icon(
                        imageVector = Icons.Rounded.MoreVert,
                        contentDescription = singeeString(R.string.settings_models_more_options),
                    )
                }
                DropdownMenu(
                    expanded = showOverflowMenu,
                    onDismissRequest = { showOverflowMenu = false },
                    shape = RoundedCornerShape(20.dp),
                    containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                ) {
                    DropdownMenuItem(
                        text = { Text(singeeString(R.string.settings_rescan_staging)) },
                        onClick = {
                            showOverflowMenu = false
                            onRescanStagingModels()
                        },
                    )
                    state.modelPacks.forEach { item ->
                        DropdownMenuItem(
                            text = {
                                Text(
                                    "${singeeString(R.string.model_action_import_onnx)}: ${singeeString(item.entry.displayNameRes)}",
                                )
                            },
                            enabled = !busy,
                            onClick = {
                                showOverflowMenu = false
                                onPickModelOnnx(item.entry.id)
                            },
                        )
                    }
                }
            }
        }

        Text(
            text = singeeString(R.string.settings_core_independent_short),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )

        if (pendingItems.isNotEmpty()) {
            Button(
                onClick = { onRequestReviewLicenses(pendingItems) },
                shape = CircleShape,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(48.dp),
            ) {
                Text(singeeString(R.string.settings_models_accept_all_pending), fontWeight = FontWeight.Bold)
            }
        } else if (hasDownloadableMissing) {
            Button(
                onClick = onDownloadAllAvailableModels,
                enabled = !busy,
                shape = CircleShape,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(48.dp),
            ) {
                Text(singeeString(R.string.settings_models_download_available), fontWeight = FontWeight.Bold)
            }
        }
    }

    // Individual model packs grouped with M3 Expressive segmented geometry
    val individualPacks = listOfNotNull(stemItem, denoiseItem, fcpeItem, voxtuneItem)
    val totalCards = individualPacks.size + if (voxGlueGeneral != null && voxGlueDfnet3 != null) 1 else 0

    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        individualPacks.forEachIndexed { idx, item ->
            StudioSegmentedCardItem(
                index = idx,
                count = totalCards,
                outerRadius = 24.dp,
                innerRadius = 8.dp,
                contentPadding = PaddingValues(16.dp),
            ) {
                SingleModelPackCardContent(
                    item = item,
                    busy = busy,
                    onDownload = { onDownloadModelPack(item.entry.id) },
                    onCancelDownload = { onCancelModelDownload(item.entry.id) },
                    onImport = { onPickModelOnnx(item.entry.id) },
                    onReviewLicense = { onRequestReviewLicenses(listOf(item)) },
                    onRemove = { onRemoveModelPacks(listOf(item.entry.id)) },
                )
            }
        }

        if (voxGlueGeneral != null && voxGlueDfnet3 != null) {
            val vgItems = listOf(voxGlueGeneral, voxGlueDfnet3)
            val vgReadyCount = vgItems.count { it.state.isReady }
            val vgPending = vgItems.filter { it.state is AndroidModelPackState.InstalledPendingLicense }
            val vgAnyInstalled = vgItems.any { it.state.isInstalled }
            val (vgStatusLabel, vgStatusTint) = when {
                vgReadyCount == 2 -> singeeString(R.string.model_status_ready) to SingeeColors.OkGreen
                vgPending.isNotEmpty() -> singeeString(R.string.model_status_pending_license) to MaterialTheme.colorScheme.secondary
                vgReadyCount == 1 -> singeeString(R.string.settings_voxglue_partial_fmt, 1) to MaterialTheme.colorScheme.secondary
                else -> singeeString(R.string.model_status_not_installed) to MaterialTheme.colorScheme.onSurfaceVariant
            }

            StudioSegmentedCardItem(
                index = individualPacks.size,
                count = totalCards,
                outerRadius = 24.dp,
                innerRadius = 8.dp,
                contentPadding = PaddingValues(16.dp),
            ) {
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = singeeString(R.string.settings_voxglue_bundle_name),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.Bold,
                    )
                    StudioStatusPill(text = vgStatusLabel, tint = vgStatusTint)
                }

                Text(
                    text = singeeString(R.string.settings_voxglue_bundle_summary),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )

                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (vgPending.isNotEmpty()) {
                        Button(
                            onClick = { onRequestReviewLicenses(vgPending) },
                            shape = CircleShape,
                            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                        ) {
                            Text(singeeString(R.string.model_action_accept_license), style = MaterialTheme.typography.labelMedium)
                        }
                    }
                    if (!voxGlueGeneral.state.isInstalled) {
                        FilledTonalButton(
                            onClick = { onPickModelOnnx(voxGlueGeneral.entry.id) },
                            enabled = !busy,
                            shape = CircleShape,
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                        ) {
                            Text(singeeString(R.string.settings_models_import_general), style = MaterialTheme.typography.labelMedium)
                        }
                    }
                    if (!voxGlueDfnet3.state.isInstalled) {
                        FilledTonalButton(
                            onClick = { onPickModelOnnx(voxGlueDfnet3.entry.id) },
                            enabled = !busy,
                            shape = CircleShape,
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                        ) {
                            Text(singeeString(R.string.settings_models_import_dfnet3), style = MaterialTheme.typography.labelMedium)
                        }
                    }
                    if (vgAnyInstalled) {
                        OutlinedButton(
                            onClick = { onRemoveModelPacks(vgItems.map { it.entry.id }) },
                            enabled = !busy,
                            shape = CircleShape,
                            colors = ButtonDefaults.outlinedButtonColors(contentColor = SingeeColors.DangerRed),
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                        ) {
                            Text(singeeString(R.string.model_action_remove), style = MaterialTheme.typography.labelMedium)
                        }
                    }
                }

                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.4f))

                val chevronRotation by animateFloatAsState(
                    targetValue = if (expandVoxGlueSubweights) 180f else 0f,
                    animationSpec = SingeeMotion.fastSpatialSpec(),
                    label = "vg-chevron",
                )
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 40.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .clickable { expandVoxGlueSubweights = !expandVoxGlueSubweights }
                        .padding(vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = singeeString(R.string.settings_voxglue_subweights),
                        style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Icon(
                        imageVector = Icons.Rounded.ExpandMore,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier
                            .size(20.dp)
                            .rotate(chevronRotation),
                    )
                }

                AnimatedVisibility(
                    visible = expandVoxGlueSubweights,
                    enter = fadeIn() + expandVertically(),
                    exit = fadeOut() + shrinkVertically(),
                ) {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        SubweightStatusRow(
                            label = singeeString(R.string.settings_voxglue_general_short),
                            item = voxGlueGeneral,
                            busy = busy,
                            onImport = { onPickModelOnnx(voxGlueGeneral.entry.id) },
                        )
                        SubweightStatusRow(
                            label = singeeString(R.string.settings_voxglue_dfnet3_short),
                            item = voxGlueDfnet3,
                            busy = busy,
                            onImport = { onPickModelOnnx(voxGlueDfnet3.entry.id) },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SubweightStatusRow(
    label: String,
    item: AndroidModelPackUiItem,
    busy: Boolean,
    onImport: () -> Unit,
) {
    val context = LocalContext.current
    val sizeText = Formatter.formatShortFileSize(
        context,
        item.metadata?.sizeBytes ?: item.entry.approxSizeBytes,
    )
    val (statusLabel, statusTint) = modelStatusLabelAndTint(item.state)

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(MaterialTheme.colorScheme.surfaceContainerHigh)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Column(modifier = Modifier.weight(1f).padding(end = 8.dp)) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.SemiBold,
            )
            Text(
                text = "v${item.metadata?.version ?: item.entry.version} · $sizeText",
                style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            StudioStatusPill(text = statusLabel, tint = statusTint)
            FilledTonalButton(
                onClick = onImport,
                enabled = !busy,
                shape = CircleShape,
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
            ) {
                Text(singeeString(R.string.model_action_reimport), style = MaterialTheme.typography.labelSmall)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SingleModelPackCardContent(
    item: AndroidModelPackUiItem,
    busy: Boolean,
    onDownload: () -> Unit,
    onCancelDownload: () -> Unit,
    onImport: () -> Unit,
    onReviewLicense: () -> Unit,
    onRemove: () -> Unit,
) {
    val (statusLabel, statusTint) = modelStatusLabelAndTint(item.state)

    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalArrangement = Arrangement.spacedBy(6.dp),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = singeeString(item.entry.displayNameRes),
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.Bold,
            )
            StudioStatusPill(text = statusLabel, tint = statusTint)
        }

        Text(
            text = singeeString(item.entry.summaryRes),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )

        if (item.state is AndroidModelPackState.Downloading) {
            LinearProgressIndicator(
                progress = { item.state.progress.coerceIn(0f, 1f) },
                color = MaterialTheme.colorScheme.secondary,
                trackColor = MaterialTheme.colorScheme.surfaceContainerHighest,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(6.dp)
                    .clip(CircleShape),
            )
        }

        if (item.state is AndroidModelPackState.Failed) {
            Text(
                text = item.state.message,
                style = MaterialTheme.typography.bodySmall,
                color = SingeeColors.DangerRed,
            )
        }

        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            when (item.state) {
                is AndroidModelPackState.Downloading -> {
                    OutlinedButton(
                        onClick = onCancelDownload,
                        shape = CircleShape,
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = SingeeColors.DangerRed),
                        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                    ) {
                        Text(singeeString(R.string.model_action_cancel_download), style = MaterialTheme.typography.labelMedium)
                    }
                }

                is AndroidModelPackState.InstalledPendingLicense -> {
                    Button(
                        onClick = onReviewLicense,
                        shape = CircleShape,
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                    ) {
                        Text(singeeString(R.string.model_action_accept_license), style = MaterialTheme.typography.labelMedium)
                    }
                    OutlinedButton(
                        onClick = onRemove,
                        enabled = !busy,
                        shape = CircleShape,
                        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                    ) {
                        Text(singeeString(R.string.model_action_remove), style = MaterialTheme.typography.labelMedium)
                    }
                }

                is AndroidModelPackState.Ready -> {
                    OutlinedButton(
                        onClick = onRemove,
                        enabled = !busy,
                        shape = CircleShape,
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = SingeeColors.DangerRed),
                        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                    ) {
                        Text(singeeString(R.string.model_action_remove), style = MaterialTheme.typography.labelMedium)
                    }
                }

                is AndroidModelPackState.NotInstalled, is AndroidModelPackState.Failed -> {
                    if (item.entry.downloadUrl != null) {
                        Button(
                            onClick = onDownload,
                            enabled = !busy,
                            shape = CircleShape,
                            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                        ) {
                            Text(singeeString(R.string.model_action_download), style = MaterialTheme.typography.labelMedium)
                        }
                    } else {
                        FilledTonalButton(
                            onClick = onImport,
                            enabled = !busy,
                            shape = CircleShape,
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                        ) {
                            Text(singeeString(R.string.model_action_import_onnx), style = MaterialTheme.typography.labelMedium)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun modelStatusLabelAndTint(state: AndroidModelPackState): Pair<String, Color> = when (state) {
    is AndroidModelPackState.Ready -> singeeString(R.string.model_status_ready) to SingeeColors.OkGreen
    is AndroidModelPackState.InstalledPendingLicense ->
        singeeString(R.string.model_status_pending_license) to MaterialTheme.colorScheme.secondary
    is AndroidModelPackState.Downloading ->
        singeeString(R.string.model_status_downloading_fmt, (state.progress * 100f).toInt()) to MaterialTheme.colorScheme.secondary
    is AndroidModelPackState.Failed -> singeeString(R.string.model_status_failed) to SingeeColors.DangerRed
    AndroidModelPackState.NotInstalled ->
        singeeString(R.string.model_status_not_installed) to MaterialTheme.colorScheme.onSurfaceVariant
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun <T> SelectionBottomSheet(
    title: String,
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
    onDismiss: () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.padding(horizontal = 4.dp, vertical = 10.dp),
            )
            options.forEachIndexed { idx, (value, label) ->
                val isSelected = value == selected
                Surface(
                    onClick = { onSelect(value) },
                    shape = singeeSegmentedItemShape(idx, options.size, outerRadius = 20.dp, innerRadius = 6.dp),
                    color = if (isSelected) {
                        MaterialTheme.colorScheme.primaryContainer
                    } else {
                        MaterialTheme.colorScheme.surfaceContainer
                    },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 52.dp)
                            .padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = label,
                            style = MaterialTheme.typography.bodyLarge,
                            fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Medium,
                            color = if (isSelected) {
                                MaterialTheme.colorScheme.onPrimaryContainer
                            } else {
                                MaterialTheme.colorScheme.onSurface
                            },
                        )
                        if (isSelected) {
                            Icon(
                                imageVector = Icons.Rounded.Check,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onPrimaryContainer,
                                modifier = Modifier.size(20.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DiagnosticsBottomSheet(
    state: SingeeUiState,
    onDismiss: () -> Unit,
) {
    val rows = listOf(
        singeeString(R.string.settings_info_capture_format) to "48 kHz / 32-bit Float",
        singeeString(R.string.settings_info_system_capture) to "AudioPlaybackCapture",
        singeeString(R.string.settings_info_inference_engine) to "ONNX Runtime 1.20",
        singeeString(R.string.settings_info_core_version) to "Singee Core v${state.coreVersion}",
        singeeString(R.string.settings_info_saved_projects) to singeeString(R.string.project_count_fmt, state.projects.size),
        singeeString(R.string.settings_info_license) to "Apache-2.0",
    )

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            Text(
                text = singeeString(R.string.settings_diagnostics_title),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.padding(horizontal = 4.dp, vertical = 10.dp),
            )
            rows.forEachIndexed { idx, (label, value) ->
                StudioSegmentedCardItem(
                    index = idx,
                    count = rows.size,
                    outerRadius = 20.dp,
                    innerRadius = 6.dp,
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = label,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            text = value,
                            style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SettingsIconBadge(
    icon: ImageVector,
    tint: Color,
) {
    Box(
        modifier = Modifier
            .size(38.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(tint.copy(alpha = 0.16f)),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = tint,
            modifier = Modifier.size(20.dp),
        )
    }
}

@Composable
private fun SettingsRowContent(
    icon: ImageVector,
    iconTint: Color,
    title: String,
    subtitle: String? = null,
    trailingText: String? = null,
    trailingIcon: ImageVector = Icons.Rounded.ChevronRight,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 44.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        SettingsIconBadge(icon = icon, tint = iconTint)

        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            if (subtitle != null) {
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        if (trailingText != null) {
            Box(
                modifier = Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .background(MaterialTheme.colorScheme.surfaceContainerHigh)
                    .padding(horizontal = 9.dp, vertical = 4.dp),
            ) {
                Text(
                    text = trailingText,
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        Icon(
            imageVector = trailingIcon,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(20.dp),
        )
    }
}
