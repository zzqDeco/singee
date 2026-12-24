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
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import uniffi.singee_bridge.VocalPolishPreset

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen(
    state: SingeeUiState,
    onSelectAppearanceMode: (AppearanceMode) -> Unit,
    onSelectDefaultPolishPreset: (VocalPolishPreset) -> Unit,
    modifier: Modifier = Modifier,
) {
    val presetChoices = listOf(
        VocalPolishPreset.NATURAL to "自然微修",
        VocalPolishPreset.POP_KTV to "流行 KTV",
        VocalPolishPreset.STUDIO to "录音棚",
        VocalPolishPreset.WARM_FOLK to "温暖民谣",
        VocalPolishPreset.LIGHT_ELECTRO to "轻电音",
    )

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

        SettingsCard(title = "音频与系统内录") {
            SettingsInfoRow("内部采集规格", "48 kHz / 32-bit Float 无损双轨")
            SettingsInfoRow("系统伴奏内录", "Android 10+ AudioPlaybackCapture（已排除自身进程）")
            SettingsInfoRow("移动端实时耳返", "已关闭（避免回环与蓝牙延迟干扰）")
        }

        SettingsCard(title = "关于") {
            SettingsInfoRow("已保存作品", "${state.projects.size} 首")
            SettingsInfoRow("核心版本", "Singee Core v${state.coreVersion}")
            SettingsInfoRow("开源许可", "Apache-2.0（Rust UniFFI 核心）")
        }

        Spacer(modifier = Modifier.height(8.dp))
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
