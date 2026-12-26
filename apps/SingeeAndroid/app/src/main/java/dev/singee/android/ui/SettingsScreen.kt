// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.singee.android.R
import dev.singee.android.i18n.AppLanguage
import dev.singee.android.ml.AndroidModelPackState
import uniffi.singee_bridge.VocalPolishPreset

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen(
    state: SingeeUiState,
    onSelectAppearanceMode: (AppearanceMode) -> Unit,
    onSelectLanguage: (AppLanguage) -> Unit,
    onSelectDefaultPolishPreset: (VocalPolishPreset) -> Unit,
    onDownloadModelPack: (String) -> Unit,
    onCancelModelDownload: (String) -> Unit,
    onPickModelOnnx: (String) -> Unit,
    onAcceptModelLicense: (String) -> Unit,
    onRemoveModelPack: (String) -> Unit,
    onRescanStagingModels: () -> Unit,
    onToggleEchoUseAi: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val presetChoices = listOf(
        VocalPolishPreset.NATURAL,
        VocalPolishPreset.POP_KTV,
        VocalPolishPreset.STUDIO,
        VocalPolishPreset.WARM_FOLK,
        VocalPolishPreset.LIGHT_ELECTRO,
    )
    val readyCount = state.modelPacks.count { it.state.isReady }
    var licenseDialogItem by remember { mutableStateOf<AndroidModelPackUiItem?>(null) }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        StudioSurfaceCard {
            Text(
                text = singeeString(R.string.settings_section_appearance_prefs),
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
            )

            Text(
                text = singeeString(R.string.settings_appearance_title),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            StudioSegmentedControl(
                options = AppearanceMode.entries.map { it to singeeString(it.labelRes) },
                selected = state.appearanceMode,
                onSelect = onSelectAppearanceMode,
            )

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.65f))

            Text(
                text = singeeString(R.string.settings_language_title),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(7.dp),
                verticalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                AppLanguage.entries.forEach { language ->
                    val label = if (language == AppLanguage.SYSTEM) {
                        singeeString(R.string.common_language_system)
                    } else {
                        language.autonym
                    }
                    StudioPresetChip(
                        label = label,
                        selected = state.appLanguage == language,
                        onClick = { onSelectLanguage(language) },
                    )
                }
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.65f))

            Text(
                text = singeeString(R.string.settings_default_preset_title),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(7.dp),
                verticalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                presetChoices.forEach { preset ->
                    StudioPresetChip(
                        label = singeeString(SingeeViewModel.presetLabelRes(preset)),
                        selected = state.defaultPolishPreset == preset,
                        onClick = { onSelectDefaultPolishPreset(preset) },
                    )
                }
            }
        }

        StudioSurfaceCard {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = singeeString(R.string.settings_section_offline_ai),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                StudioStatusPill(
                    text = singeeString(R.string.settings_models_ready_fmt, readyCount, state.modelPacks.size),
                    tint = if (readyCount == state.modelPacks.size && readyCount > 0) {
                        SingeeColors.OkGreen
                    } else {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    },
                )
            }

            state.modelPacks.forEachIndexed { idx, item ->
                if (idx > 0) {
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.65f))
                }
                ModelPackRow(
                    item = item,
                    busy = state.isSeparatingStem || state.isExtractingCleanVocal || state.isPolishing,
                    onDownload = { onDownloadModelPack(item.entry.id) },
                    onCancelDownload = { onCancelModelDownload(item.entry.id) },
                    onImport = { onPickModelOnnx(item.entry.id) },
                    onReviewLicense = { licenseDialogItem = item },
                    onRemove = { onRemoveModelPack(item.entry.id) },
                )
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.65f))

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f).padding(end = 10.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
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

            OutlinedButton(
                onClick = onRescanStagingModels,
                shape = CircleShape,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(singeeString(R.string.settings_rescan_staging), style = MaterialTheme.typography.labelMedium)
            }
        }

        StudioSurfaceCard(contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
            Text(
                text = singeeString(R.string.settings_section_audio_engine),
                style = MaterialTheme.typography.titleSmall,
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

        Spacer(modifier = Modifier.height(10.dp))
    }

    val pendingDialog = licenseDialogItem
    if (pendingDialog != null) {
        AlertDialog(
            onDismissRequest = { licenseDialogItem = null },
            containerColor = MaterialTheme.colorScheme.surface,
            title = { Text(singeeString(R.string.settings_license_dialog_title)) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(singeeString(pendingDialog.entry.displayNameRes), fontWeight = FontWeight.SemiBold)
                    Text(
                        text = singeeString(R.string.settings_license_label_fmt, pendingDialog.entry.weightsLicense),
                        style = MaterialTheme.typography.bodySmall,
                    )
                    Text(
                        text = singeeString(R.string.settings_attribution_label_fmt, pendingDialog.entry.attribution),
                        style = MaterialTheme.typography.bodySmall,
                    )
                    if (pendingDialog.entry.nonCommercialOnly) {
                        Text(
                            text = singeeString(R.string.settings_non_commercial_notice),
                            style = MaterialTheme.typography.bodySmall,
                            color = SingeeColors.DangerRed,
                            fontWeight = FontWeight.Medium,
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        val id = pendingDialog.entry.id
                        licenseDialogItem = null
                        onAcceptModelLicense(id)
                    },
                ) {
                    Text(singeeString(R.string.settings_license_accept_enable))
                }
            },
            dismissButton = {
                TextButton(onClick = { licenseDialogItem = null }) {
                    Text(singeeString(R.string.common_cancel))
                }
            },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ModelPackRow(
    item: AndroidModelPackUiItem,
    busy: Boolean,
    onDownload: () -> Unit,
    onCancelDownload: () -> Unit,
    onImport: () -> Unit,
    onReviewLicense: () -> Unit,
    onRemove: () -> Unit,
) {
    val (statusLabel, statusTint) = when (item.state) {
        is AndroidModelPackState.Ready -> singeeString(R.string.model_status_ready) to SingeeColors.OkGreen
        is AndroidModelPackState.InstalledPendingLicense ->
            singeeString(R.string.model_status_pending_license) to SingeeColors.BgmAccent
        is AndroidModelPackState.Downloading ->
            singeeString(R.string.model_status_downloading_fmt, (item.state.progress * 100f).toInt()) to SingeeColors.BgmAccent
        is AndroidModelPackState.Failed -> singeeString(R.string.model_status_failed) to SingeeColors.DangerRed
        AndroidModelPackState.NotInstalled -> singeeString(R.string.model_status_not_installed) to Color.Gray
    }

    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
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
                        singeeString(R.string.model_action_reimport),
                        MaterialTheme.colorScheme.onSurface,
                        enabled = !busy,
                        onClick = onImport,
                    )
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
                    }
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
