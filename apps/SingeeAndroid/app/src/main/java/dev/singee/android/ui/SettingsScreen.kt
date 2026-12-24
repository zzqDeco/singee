// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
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
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        SettingsCard(title = "外观与默认偏好") {
            Text(
                text = "外观模式",
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.Medium,
            )
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                AppearanceMode.entries.forEach { mode ->
                    FilterChip(
                        selected = state.appearanceMode == mode,
                        onClick = { onSelectAppearanceMode(mode) },
                        label = { Text(mode.label) },
                    )
                }
            }

            HorizontalDivider(modifier = Modifier.padding(vertical = 4.dp))

            Text(
                text = "默认修音风格",
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.Medium,
            )
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                presetChoices.forEach { (preset, title) ->
                    FilterChip(
                        selected = state.defaultPolishPreset == preset,
                        onClick = { onSelectDefaultPolishPreset(preset) },
                        label = { Text(title) },
                    )
                }
            }
        }

        SettingsCard(title = "离线 AI 模型与净声策略（已就绪 $readyCount/${state.modelPacks.size}）") {
            Text(
                text = "使用 MIT 许可的 ONNX Runtime 在本机离线运行，未安装模型时核心录制、修音与混音完全可用。",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            state.modelPacks.forEach { item ->
                ModelPackItemRow(
                    item = item,
                    busy = state.isSeparatingStem || state.isExtractingCleanVocal,
                    onDownload = { onDownloadModelPack(item.entry.id) },
                    onCancelDownload = { onCancelModelDownload(item.entry.id) },
                    onImport = { onPickModelOnnx(item.entry.id) },
                    onReviewLicense = { licenseDialogItem = item },
                    onRemove = { onRemoveModelPack(item.entry.id) },
                )
            }

            HorizontalDivider(modifier = Modifier.padding(vertical = 2.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "外放提取启用三级 AI 深度净声",
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                    )
                    Text(
                        text = "依次串联声学回声消除 → MDX 去残留伴奏 → DeepFilterNet3 48 kHz 净噪。",
                        style = MaterialTheme.typography.bodySmall,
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
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text("扫描预置模型目录（Android/data/.../Models）")
            }
        }

        SettingsCard(title = "音频与系统内录") {
            SettingsInfoRow("内部采集规格", "48 kHz / 32-bit Float 无损双轨")
            SettingsInfoRow("系统伴奏内录", "Android 10+ AudioPlaybackCapture（已排除自身进程）")
            SettingsInfoRow("端侧推理引擎", "ONNX Runtime 1.20（CPU / XNNPACK 加速）")
            SettingsInfoRow("移动端实时耳返", "已关闭（避免回环与蓝牙延迟干扰）")
        }

        SettingsCard(title = "关于") {
            SettingsInfoRow("已保存作品", "${state.projects.size} 首")
            SettingsInfoRow("核心版本", "Singee Core v${state.coreVersion}")
            SettingsInfoRow("开源许可", "Apache-2.0（Rust UniFFI 核心）")
        }

        Spacer(modifier = Modifier.height(8.dp))
    }

    val pendingDialog = licenseDialogItem
    if (pendingDialog != null) {
        AlertDialog(
            onDismissRequest = { licenseDialogItem = null },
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
private fun ModelPackItemRow(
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
        is AndroidModelPackState.InstalledPendingLicense -> "待确认许可" to SingeeColors.BgmAccent
        is AndroidModelPackState.Downloading -> "下载中 ${(item.state.progress * 100f).toInt()}%" to SingeeColors.BgmAccent
        is AndroidModelPackState.Failed -> "失败" to SingeeColors.DangerRed
        AndroidModelPackState.NotInstalled -> "未安装" to Color.Gray
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = item.entry.displayName,
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.weight(1f),
            )
            Text(
                text = statusLabel,
                style = MaterialTheme.typography.labelSmall,
                color = statusTint,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier
                    .clip(RoundedCornerShape(999.dp))
                    .background(statusTint.copy(alpha = 0.14f))
                    .padding(horizontal = 8.dp, vertical = 3.dp),
            )
        }

        Text(
            text = item.entry.summary,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )

        if (item.state is AndroidModelPackState.Downloading) {
            LinearProgressIndicator(
                progress = { item.state.progress.coerceIn(0f, 1f) },
                modifier = Modifier.fillMaxWidth(),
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
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            when (item.state) {
                is AndroidModelPackState.Downloading -> {
                    OutlinedButton(onClick = onCancelDownload) {
                        Text("取消下载")
                    }
                }

                is AndroidModelPackState.InstalledPendingLicense -> {
                    Button(onClick = onReviewLicense) {
                        Text("阅读并同意许可")
                    }
                    OutlinedButton(onClick = onRemove, enabled = !busy) {
                        Text("移除")
                    }
                }

                is AndroidModelPackState.Ready -> {
                    OutlinedButton(onClick = onImport, enabled = !busy) {
                        Text("重新导入 .onnx")
                    }
                    OutlinedButton(onClick = onRemove, enabled = !busy) {
                        Text("移除模型")
                    }
                }

                is AndroidModelPackState.NotInstalled, is AndroidModelPackState.Failed -> {
                    if (item.entry.downloadUrl != null) {
                        Button(onClick = onDownload, enabled = !busy) {
                            Text("在线下载")
                        }
                    }
                    OutlinedButton(onClick = onImport, enabled = !busy) {
                        Text("导入 .onnx")
                    }
                }
            }
        }
    }
}

@Composable
private fun SettingsCard(
    title: String,
    content: @Composable () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(MaterialTheme.colorScheme.surface)
            .border(
                width = 1.dp,
                color = MaterialTheme.colorScheme.outlineVariant,
                shape = RoundedCornerShape(16.dp),
            )
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(
            text = title,
            style = MaterialTheme.typography.titleSmall,
            fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.onSurface,
        )
        content()
    }
}

@Composable
private fun SettingsInfoRow(
    label: String,
    value: String,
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
            style = MaterialTheme.typography.bodySmall,
            fontWeight = FontWeight.Medium,
            color = MaterialTheme.colorScheme.onSurface,
        )
    }
}
