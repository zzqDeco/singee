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
import dev.singee.android.ml.AndroidModelPackState
import uniffi.singee_bridge.VocalPolishPreset

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen(
    state: SingeeUiState,
    onSelectAppearanceMode: (AppearanceMode) -> Unit,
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
        VocalPolishPreset.NATURAL to "自然微修",
        VocalPolishPreset.POP_KTV to "流行 KTV",
        VocalPolishPreset.STUDIO to "录音棚",
        VocalPolishPreset.WARM_FOLK to "温暖民谣",
        VocalPolishPreset.LIGHT_ELECTRO to "轻电音",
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
                text = "外观与默认偏好",
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
            )

            Text(
                text = "外观模式",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            StudioSegmentedControl(
                options = AppearanceMode.entries.map { it to it.label },
                selected = state.appearanceMode,
                onSelect = onSelectAppearanceMode,
            )

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.65f))

            Text(
                text = "一键优化默认修音风格",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(7.dp),
                verticalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                presetChoices.forEach { (preset, title) ->
                    StudioPresetChip(
                        label = title,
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
                    text = "离线 AI 模型",
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                StudioStatusPill(
                    text = "已就绪 $readyCount/${state.modelPacks.size}",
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
                        text = "外放提取启用三级 AI 净声",
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                    )
                    Text(
                        text = "串联声学回声消除 → MDX 去残留伴奏 → DeepFilterNet3 净噪。",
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
                Text("扫描预置模型目录", style = MaterialTheme.typography.labelMedium)
            }
        }

        StudioSurfaceCard(contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
            Text(
                text = "音频与引擎",
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
            )
            SettingsInfoRow("内部采集规格", "48 kHz / 32-bit Float")
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            SettingsInfoRow("系统伴奏内录", "AudioPlaybackCapture")
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            SettingsInfoRow("端侧推理引擎", "ONNX Runtime 1.20")
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            SettingsInfoRow("核心版本", "Singee Core v${state.coreVersion}")
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            SettingsInfoRow("已保存作品", "${state.projects.size} 首")
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f))
            SettingsInfoRow("开源许可", "Apache-2.0")
        }

        Spacer(modifier = Modifier.height(10.dp))
    }

    val pendingDialog = licenseDialogItem
    if (pendingDialog != null) {
        AlertDialog(
            onDismissRequest = { licenseDialogItem = null },
            containerColor = MaterialTheme.colorScheme.surface,
            title = { Text("确认模型权重许可") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(pendingDialog.entry.displayName, fontWeight = FontWeight.SemiBold)
                    Text(
                        text = "许可证：${pendingDialog.entry.weightsLicense}",
                        style = MaterialTheme.typography.bodySmall,
                    )
                    Text(
                        text = "署名：${pendingDialog.entry.attribution}",
                        style = MaterialTheme.typography.bodySmall,
                    )
                    if (pendingDialog.entry.nonCommercialOnly) {
                        Text(
                            text = "提示：该模型权重仅限非商业个人使用。",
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
                    Text("同意并启用")
                }
            },
            dismissButton = {
                TextButton(onClick = { licenseDialogItem = null }) {
                    Text("取消")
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
        is AndroidModelPackState.Ready -> "已就绪" to SingeeColors.OkGreen
        is AndroidModelPackState.InstalledPendingLicense -> "待同意许可" to SingeeColors.BgmAccent
        is AndroidModelPackState.Downloading -> "下载中 ${(item.state.progress * 100f).toInt()}%" to SingeeColors.BgmAccent
        is AndroidModelPackState.Failed -> "失败" to SingeeColors.DangerRed
        AndroidModelPackState.NotInstalled -> "未安装" to Color.Gray
    }

    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = item.entry.displayName,
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f).padding(end = 8.dp),
            )
            StudioStatusPill(text = statusLabel, tint = statusTint)
        }

        Text(
            text = item.entry.summary,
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
                    SmallActionPill("取消下载", SingeeColors.DangerRed, onClick = onCancelDownload)
                }

                is AndroidModelPackState.InstalledPendingLicense -> {
                    Button(
                        onClick = onReviewLicense,
                        shape = CircleShape,
                        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 5.dp),
                    ) {
                        Text("同意许可", style = MaterialTheme.typography.labelSmall)
                    }
                    SmallActionPill("移除", MaterialTheme.colorScheme.onSurfaceVariant, enabled = !busy, onClick = onRemove)
                }

                is AndroidModelPackState.Ready -> {
                    SmallActionPill("重新导入", MaterialTheme.colorScheme.onSurface, enabled = !busy, onClick = onImport)
                    SmallActionPill("移除", SingeeColors.DangerRed, enabled = !busy, onClick = onRemove)
                }

                is AndroidModelPackState.NotInstalled, is AndroidModelPackState.Failed -> {
                    if (item.entry.downloadUrl != null) {
                        Button(
                            onClick = onDownload,
                            enabled = !busy,
                            shape = CircleShape,
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 5.dp),
                        ) {
                            Text("下载", style = MaterialTheme.typography.labelSmall)
                        }
                    }
                    SmallActionPill("导入 .onnx", MaterialTheme.colorScheme.onSurface, enabled = !busy, onClick = onImport)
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
