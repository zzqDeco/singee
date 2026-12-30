// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import android.text.format.Formatter
import androidx.activity.compose.BackHandler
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
import androidx.compose.material.icons.rounded.ExpandLess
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
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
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
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        when (subpage) {
            SettingsSubpage.ROOT -> {
                StudioSurfaceCard(contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)) {
                    SettingsClickableRow(
                        icon = Icons.Rounded.Settings,
                        iconTint = SingeeColors.VocalAccent,
                        title = singeeString(R.string.settings_section_general),
                        subtitle = singeeString(R.string.settings_general_subtitle),
                        trailingText = singeeString(state.appearanceMode.labelRes),
                        onClick = { onNavigateSubpage(SettingsSubpage.GENERAL) },
                    )

                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f))

                    SettingsClickableRow(
                        icon = Icons.Rounded.GraphicEq,
                        iconTint = SingeeColors.BgmAccent,
                        title = singeeString(R.string.settings_section_studio_audio),
                        subtitle = singeeString(R.string.settings_studio_audio_subtitle),
                        trailingText = singeeString(SingeeViewModel.presetLabelRes(state.defaultPolishPreset)),
                        onClick = { onNavigateSubpage(SettingsSubpage.STUDIO_AUDIO) },
                    )

                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f))

                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .clickable { onNavigateSubpage(SettingsSubpage.OFFLINE_AI) }
                            .padding(vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(11.dp),
                    ) {
                        SettingsIconBadge(icon = Icons.Rounded.AutoAwesome, tint = SingeeColors.VocalAccent)

                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Text(
                                text = singeeString(R.string.settings_section_offline_ai),
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = FontWeight.Medium,
                            )
                            Text(
                                text = singeeString(R.string.settings_offline_ai_subtitle),
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }

                        if (state.pendingLicensePackCount > 0) {
                            StudioStatusPill(
                                text = singeeString(R.string.settings_models_pending_fmt, state.pendingLicensePackCount),
                                tint = SingeeColors.BgmAccent,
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
                            modifier = Modifier.size(18.dp),
                        )
                    }
                }

                StudioSurfaceCard(contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)) {
                    SettingsClickableRow(
                        icon = Icons.Rounded.Info,
                        iconTint = MaterialTheme.colorScheme.onSurfaceVariant,
                        title = singeeString(R.string.settings_section_about),
                        subtitle = singeeString(R.string.settings_about_subtitle),
                        trailingText = "v${state.coreVersion}",
                        onClick = { onNavigateSubpage(SettingsSubpage.ABOUT) },
                    )
                }
            }

            SettingsSubpage.GENERAL -> {
                StudioSurfaceCard(contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
                    SettingsClickableRow(
                        icon = Icons.Rounded.Palette,
                        iconTint = SingeeColors.VocalAccent,
                        title = singeeString(R.string.settings_appearance_title),
                        trailingText = singeeString(state.appearanceMode.labelRes),
                        onClick = { activeSheet = ActiveSettingsSheet.APPEARANCE },
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f))
                    SettingsClickableRow(
                        icon = Icons.Rounded.Language,
                        iconTint = SingeeColors.BgmAccent,
                        title = singeeString(R.string.settings_language_title),
                        trailingText = currentLanguageLabel,
                        onClick = { activeSheet = ActiveSettingsSheet.LANGUAGE },
                    )
                }
            }

            SettingsSubpage.STUDIO_AUDIO -> {
                StudioSurfaceCard(contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
                    SettingsClickableRow(
                        icon = Icons.Rounded.Tune,
                        iconTint = SingeeColors.VocalAccent,
                        title = singeeString(R.string.settings_default_preset_title),
                        trailingText = singeeString(SingeeViewModel.presetLabelRes(state.defaultPolishPreset)),
                        onClick = { activeSheet = ActiveSettingsSheet.POLISH_PRESET },
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f))
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Column(
                            modifier = Modifier.weight(1f).padding(end = 12.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Text(
                                text = singeeString(R.string.settings_echo_ai_title),
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = FontWeight.Medium,
                            )
                            Text(
                                text = singeeString(R.string.settings_echo_ai_subtitle),
                                style = MaterialTheme.typography.labelSmall,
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
                StudioSurfaceCard(contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
                    SectionTitle(singeeString(R.string.settings_storage_title))
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(11.dp),
                    ) {
                        SettingsIconBadge(
                            icon = Icons.Rounded.Storage,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                text = singeeString(R.string.settings_storage_title),
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = FontWeight.Medium,
                            )
                            Text(
                                text = singeeString(
                                    R.string.settings_storage_summary_fmt,
                                    state.projects.size,
                                    projectsBytesText,
                                    modelsBytesText,
                                ),
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }

                StudioSurfaceCard(contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
                    SettingsClickableRow(
                        icon = Icons.Rounded.Policy,
                        iconTint = SingeeColors.BgmAccent,
                        title = singeeString(R.string.settings_privacy_policy),
                        trailingIcon = Icons.AutoMirrored.Rounded.OpenInNew,
                        onClick = { runCatching { uriHandler.openUri(PRIVACY_POLICY_URL) } },
                    )

                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f))

                    SettingsClickableRow(
                        icon = Icons.AutoMirrored.Rounded.HelpOutline,
                        iconTint = SingeeColors.OkGreen,
                        title = singeeString(R.string.settings_support_faq),
                        trailingIcon = Icons.AutoMirrored.Rounded.OpenInNew,
                        onClick = { runCatching { uriHandler.openUri(SUPPORT_URL) } },
                    )
                }

                StudioSurfaceCard(contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
                    SettingsClickableRow(
                        icon = Icons.Rounded.Info,
                        iconTint = MaterialTheme.colorScheme.onSurfaceVariant,
                        title = singeeString(R.string.settings_diagnostics_title),
                        subtitle = singeeString(R.string.settings_diagnostics_subtitle_fmt, state.coreVersion),
                        onClick = { activeSheet = ActiveSettingsSheet.DIAGNOSTICS },
                    )
                }
            }
        }

        Spacer(modifier = Modifier.height(10.dp))
    }

    // MARK: - Modal Bottom Sheets

    when (activeSheet) {
        ActiveSettingsSheet.APPEARANCE -> {
            SelectionBottomSheet(
                title = singeeString(R.string.settings_appearance_title),
                options = AppearanceMode.entries.map { mode ->
                    mode to singeeString(mode.labelRes)
                },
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

    // Explicit License & Attribution Confirmation Dialog
    val pendingItems = licenseDialogItems
    if (!pendingItems.isNullOrEmpty()) {
        val hasNonCommercial = pendingItems.any { it.entry.nonCommercialOnly }
        AlertDialog(
            onDismissRequest = { licenseDialogItems = null },
            containerColor = MaterialTheme.colorScheme.surface,
            title = { Text(singeeString(R.string.settings_license_dialog_title)) },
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
                            fontWeight = FontWeight.Medium,
                        )
                    }
                    pendingItems.forEachIndexed { idx, item ->
                        if (idx > 0) {
                            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f))
                        }
                        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(
                                text = singeeString(item.entry.displayNameRes),
                                fontWeight = FontWeight.SemiBold,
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
                    Text(singeeString(R.string.settings_license_accept_enable))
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

    StudioSurfaceCard(contentPadding = PaddingValues(12.dp)) {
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
                    MaterialTheme.colorScheme.onSurfaceVariant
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
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(singeeString(R.string.settings_models_accept_all_pending))
            }
        } else if (hasDownloadableMissing) {
            Button(
                onClick = onDownloadAllAvailableModels,
                enabled = !busy,
                shape = CircleShape,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(singeeString(R.string.settings_models_download_available))
            }
        }
    }

    if (stemItem != null) {
        StudioSurfaceCard(contentPadding = PaddingValues(14.dp)) {
            SingleModelPackCardContent(
                item = stemItem,
                busy = busy,
                onDownload = { onDownloadModelPack(stemItem.entry.id) },
                onCancelDownload = { onCancelModelDownload(stemItem.entry.id) },
                onImport = { onPickModelOnnx(stemItem.entry.id) },
                onReviewLicense = { onRequestReviewLicenses(listOf(stemItem)) },
                onRemove = { onRemoveModelPacks(listOf(stemItem.entry.id)) },
            )
        }
    }

    if (denoiseItem != null) {
        StudioSurfaceCard(contentPadding = PaddingValues(14.dp)) {
            SingleModelPackCardContent(
                item = denoiseItem,
                busy = busy,
                onDownload = { onDownloadModelPack(denoiseItem.entry.id) },
                onCancelDownload = { onCancelModelDownload(denoiseItem.entry.id) },
                onImport = { onPickModelOnnx(denoiseItem.entry.id) },
                onReviewLicense = { onRequestReviewLicenses(listOf(denoiseItem)) },
                onRemove = { onRemoveModelPacks(listOf(denoiseItem.entry.id)) },
            )
        }
    }

    if (fcpeItem != null) {
        StudioSurfaceCard(contentPadding = PaddingValues(14.dp)) {
            SingleModelPackCardContent(
                item = fcpeItem,
                busy = busy,
                onDownload = { onDownloadModelPack(fcpeItem.entry.id) },
                onCancelDownload = { onCancelModelDownload(fcpeItem.entry.id) },
                onImport = { onPickModelOnnx(fcpeItem.entry.id) },
                onReviewLicense = { onRequestReviewLicenses(listOf(fcpeItem)) },
                onRemove = { onRemoveModelPacks(listOf(fcpeItem.entry.id)) },
            )
        }
    }

    if (voxtuneItem != null) {
        StudioSurfaceCard(contentPadding = PaddingValues(14.dp)) {
            SingleModelPackCardContent(
                item = voxtuneItem,
                busy = busy,
                onDownload = { onDownloadModelPack(voxtuneItem.entry.id) },
                onCancelDownload = { onCancelModelDownload(voxtuneItem.entry.id) },
                onImport = { onPickModelOnnx(voxtuneItem.entry.id) },
                onReviewLicense = { onRequestReviewLicenses(listOf(voxtuneItem)) },
                onRemove = { onRemoveModelPacks(listOf(voxtuneItem.entry.id)) },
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
            vgPending.isNotEmpty() -> singeeString(R.string.model_status_pending_license) to SingeeColors.BgmAccent
            vgReadyCount == 1 -> singeeString(R.string.settings_voxglue_partial_fmt, 1) to SingeeColors.BgmAccent
            else -> singeeString(R.string.model_status_not_installed) to Color.Gray
        }

        StudioSurfaceCard(contentPadding = PaddingValues(14.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = singeeString(R.string.settings_voxglue_bundle_name),
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f).padding(end = 8.dp),
                )
                StudioStatusPill(text = vgStatusLabel, tint = vgStatusTint)
            }

            Text(
                text = singeeString(R.string.settings_voxglue_bundle_summary),
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (vgPending.isNotEmpty()) {
                    Button(
                        onClick = { onRequestReviewLicenses(vgPending) },
                        shape = CircleShape,
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 5.dp),
                    ) {
                        Text(
                            singeeString(R.string.model_action_accept_license),
                            style = MaterialTheme.typography.labelSmall,
                        )
                    }
                }
                if (!voxGlueGeneral.state.isInstalled) {
                    SmallActionPill(
                        label = singeeString(R.string.settings_models_import_general),
                        tint = MaterialTheme.colorScheme.onSurface,
                        enabled = !busy,
                        onClick = { onPickModelOnnx(voxGlueGeneral.entry.id) },
                    )
                }
                if (!voxGlueDfnet3.state.isInstalled) {
                    SmallActionPill(
                        label = singeeString(R.string.settings_models_import_dfnet3),
                        tint = MaterialTheme.colorScheme.onSurface,
                        enabled = !busy,
                        onClick = { onPickModelOnnx(voxGlueDfnet3.entry.id) },
                    )
                }
                if (vgAnyInstalled) {
                    SmallActionPill(
                        label = singeeString(R.string.model_action_remove),
                        tint = SingeeColors.DangerRed,
                        enabled = !busy,
                        onClick = { onRemoveModelPacks(vgItems.map { it.entry.id }) },
                    )
                }
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(8.dp))
                    .clickable { expandVoxGlueSubweights = !expandVoxGlueSubweights }
                    .padding(vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = singeeString(R.string.settings_voxglue_subweights),
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Icon(
                    imageVector = if (expandVoxGlueSubweights) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(18.dp),
                )
            }

            if (expandVoxGlueSubweights) {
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
            .clip(RoundedCornerShape(10.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Column(modifier = Modifier.weight(1f).padding(end = 8.dp)) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.Medium,
            )
            Text(
                text = "v${item.metadata?.version ?: item.entry.version} · $sizeText",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            StudioStatusPill(text = statusLabel, tint = statusTint)
            SmallActionPill(
                label = singeeString(R.string.model_action_reimport),
                tint = MaterialTheme.colorScheme.onSurface,
                enabled = !busy,
                onClick = onImport,
            )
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

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = singeeString(item.entry.displayNameRes),
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f).padding(end = 8.dp),
            )
            StudioStatusPill(text = statusLabel, tint = statusTint)
        }

        Text(
            text = singeeString(item.entry.summaryRes),
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )

        if (item.state is AndroidModelPackState.Downloading) {
            LinearProgressIndicator(
                progress = { item.state.progress.coerceIn(0f, 1f) },
                color = SingeeColors.BgmAccent,
                trackColor = MaterialTheme.colorScheme.surfaceVariant,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(4.dp)
                    .clip(CircleShape),
            )
        }

        if (item.state is AndroidModelPackState.Failed) {
            Text(
                text = item.state.message,
                style = MaterialTheme.typography.labelSmall,
                color = SingeeColors.DangerRed,
            )
        }

        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            when (item.state) {
                is AndroidModelPackState.Downloading -> {
                    SmallActionPill(
                        singeeString(R.string.model_action_cancel_download),
                        SingeeColors.DangerRed,
                        onClick = onCancelDownload,
                    )
                }

                is AndroidModelPackState.InstalledPendingLicense -> {
                    Button(
                        onClick = onReviewLicense,
                        shape = CircleShape,
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 5.dp),
                    ) {
                        Text(singeeString(R.string.model_action_accept_license), style = MaterialTheme.typography.labelSmall)
                    }
                    SmallActionPill(
                        singeeString(R.string.model_action_remove),
                        MaterialTheme.colorScheme.onSurfaceVariant,
                        enabled = !busy,
                        onClick = onRemove,
                    )
                }

                is AndroidModelPackState.Ready -> {
                    SmallActionPill(
                        singeeString(R.string.model_action_remove),
                        SingeeColors.DangerRed,
                        enabled = !busy,
                        onClick = onRemove,
                    )
                }

                is AndroidModelPackState.NotInstalled, is AndroidModelPackState.Failed -> {
                    if (item.entry.downloadUrl != null) {
                        Button(
                            onClick = onDownload,
                            enabled = !busy,
                            shape = CircleShape,
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 5.dp),
                        ) {
                            Text(singeeString(R.string.model_action_download), style = MaterialTheme.typography.labelSmall)
                        }
                    } else {
                        SmallActionPill(
                            singeeString(R.string.model_action_import_onnx),
                            MaterialTheme.colorScheme.onSurface,
                            enabled = !busy,
                            onClick = onImport,
                        )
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
        singeeString(R.string.model_status_pending_license) to SingeeColors.BgmAccent
    is AndroidModelPackState.Downloading ->
        singeeString(R.string.model_status_downloading_fmt, (state.progress * 100f).toInt()) to SingeeColors.BgmAccent
    is AndroidModelPackState.Failed -> singeeString(R.string.model_status_failed) to SingeeColors.DangerRed
    AndroidModelPackState.NotInstalled -> singeeString(R.string.model_status_not_installed) to Color.Gray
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
        containerColor = MaterialTheme.colorScheme.surface,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(bottom = 8.dp),
            )
            options.forEach { (value, label) ->
                val isSelected = value == selected
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(
                            if (isSelected) SingeeColors.VocalAccent.copy(alpha = 0.10f) else Color.Transparent,
                        )
                        .clickable { onSelect(value) }
                        .padding(horizontal = 12.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = label,
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                        color = if (isSelected) SingeeColors.VocalAccent else MaterialTheme.colorScheme.onSurface,
                    )
                    if (isSelected) {
                        Icon(
                            imageVector = Icons.Rounded.Check,
                            contentDescription = null,
                            tint = SingeeColors.VocalAccent,
                            modifier = Modifier.size(18.dp),
                        )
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
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = MaterialTheme.colorScheme.surface,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp)
                .padding(bottom = 26.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                text = singeeString(R.string.settings_diagnostics_title),
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
            )
            SettingsInfoRow(singeeString(R.string.settings_info_capture_format), "48 kHz / 32-bit Float")
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            SettingsInfoRow(singeeString(R.string.settings_info_system_capture), "AudioPlaybackCapture")
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            SettingsInfoRow(singeeString(R.string.settings_info_inference_engine), "ONNX Runtime 1.20")
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            SettingsInfoRow(singeeString(R.string.settings_info_core_version), "Singee Core v${state.coreVersion}")
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            SettingsInfoRow(
                singeeString(R.string.settings_info_saved_projects),
                singeeString(R.string.project_count_fmt, state.projects.size),
            )
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            SettingsInfoRow(singeeString(R.string.settings_info_license), "Apache-2.0")
        }
    }
}

@Composable
private fun SectionTitle(title: String) {
    Text(
        text = title,
        style = MaterialTheme.typography.titleSmall,
        fontWeight = FontWeight.SemiBold,
    )
}

@Composable
private fun SettingsIconBadge(
    icon: ImageVector,
    tint: Color,
) {
    Box(
        modifier = Modifier
            .size(28.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(tint.copy(alpha = 0.14f)),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = tint,
            modifier = Modifier.size(16.dp),
        )
    }
}

@Composable
private fun SettingsClickableRow(
    icon: ImageVector,
    iconTint: Color,
    title: String,
    subtitle: String? = null,
    trailingText: String? = null,
    trailingIcon: ImageVector = Icons.Rounded.ChevronRight,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .clickable(onClick = onClick)
            .padding(vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(11.dp),
    ) {
        SettingsIconBadge(icon = icon, tint = iconTint)

        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.Medium,
            )
            if (subtitle != null) {
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        if (trailingText != null) {
            Text(
                text = trailingText,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }

        Icon(
            imageVector = trailingIcon,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(18.dp),
        )
    }
}

@Composable
private fun SmallActionPill(
    label: String,
    tint: Color,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    Text(
        text = label,
        style = MaterialTheme.typography.labelSmall,
        fontWeight = FontWeight.Medium,
        color = if (enabled) tint else tint.copy(alpha = 0.4f),
        modifier = Modifier
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 6.dp),
    )
}

@Composable
private fun SettingsInfoRow(
    label: String,
    value: String,
) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 1.dp),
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
            style = MaterialTheme.typography.bodySmall,
            fontWeight = FontWeight.Medium,
            color = MaterialTheme.colorScheme.onSurface,
        )
    }
}
