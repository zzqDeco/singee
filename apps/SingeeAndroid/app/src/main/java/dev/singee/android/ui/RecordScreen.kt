// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowDropDown
import androidx.compose.material.icons.rounded.Cast
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.VolumeUp
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import uniffi.singee_bridge.AccompanimentMode
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Android 10+ touch-first recording screen.
 *
 * Renders ONLY Android-supported modes from `PlatformCapabilities` (`SYSTEM_PASSTHROUGH`,
 * `FILE_PLAYBACK`, `EXTERNAL_MIX_VOCAL_ONLY`) and omits vocal ear-return controls completely
 * (`liveVocalMonitoring == false`).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RecordScreen(
    state: SingeeUiState,
    onSelectMode: (AccompanimentMode) -> Unit,
    onRequestMediaProjection: () -> Unit,
    onRevokeMediaProjection: () -> Unit,
    onImportAccompaniment: () -> Unit,
    onChangeBgmPlaybackGain: (Float) -> Unit,
    onToggleLevelPreview: () -> Unit,
    onToggleRecording: () -> Unit,
    onOpenProjects: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var showBgmVolumeSheet by remember { mutableStateOf(false) }
    var showModeMenu by remember { mutableStateOf(false) }
    val showBgmLane = state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH ||
        state.selectedMode == AccompanimentMode.FILE_PLAYBACK

    Column(modifier = modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // Mode & capture source card
            Card(
                shape = RoundedCornerShape(16.dp),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        val isDefaultMode = state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH
                        Text(
                            text = if (isDefaultMode) {
                                "系统内录"
                            } else {
                                SingeeViewModel.modeShortLabel(state.selectedMode)
                            },
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )

                        if (state.availableModes.size > 1) {
                            val canSwitchMode = !state.telemetry.isRecording && !state.isLoadingFile
                            val chipLabel = if (isDefaultMode) {
                                "其他模式"
                            } else {
                                SingeeViewModel.modeShortLabel(state.selectedMode)
                            }
                            val chipBg = if (isDefaultMode) {
                                MaterialTheme.colorScheme.surfaceVariant
                            } else {
                                SingeeColors.VocalAccent.copy(alpha = 0.14f)
                            }
                            val chipFg = if (isDefaultMode) {
                                MaterialTheme.colorScheme.onSurfaceVariant
                            } else {
                                SingeeColors.VocalAccent
                            }

                            Box {
                                Row(
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(999.dp))
                                        .background(chipBg)
                                        .clickable(enabled = canSwitchMode) { showModeMenu = true }
                                        .padding(start = 10.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                                ) {
                                    Text(
                                        text = chipLabel,
                                        style = MaterialTheme.typography.labelSmall,
                                        fontWeight = FontWeight.SemiBold,
                                        color = if (canSwitchMode) chipFg else chipFg.copy(alpha = 0.45f),
                                        maxLines = 1,
                                    )
                                    Icon(
                                        imageVector = Icons.Rounded.ArrowDropDown,
                                        contentDescription = "切换伴奏模式",
                                        tint = if (canSwitchMode) chipFg else chipFg.copy(alpha = 0.45f),
                                        modifier = Modifier.size(16.dp),
                                    )
                                }

                                DropdownMenu(
                                    expanded = showModeMenu,
                                    onDismissRequest = { showModeMenu = false },
                                ) {
                                    state.availableModes.forEach { mode ->
                                        val itemLabel = if (mode == AccompanimentMode.SYSTEM_PASSTHROUGH) {
                                            "系统内录（默认）"
                                        } else {
                                            SingeeViewModel.modeShortLabel(mode)
                                        }
                                        DropdownMenuItem(
                                            text = { Text(itemLabel) },
                                            trailingIcon = if (state.selectedMode == mode) {
                                                {
                                                    Icon(
                                                        imageVector = Icons.Rounded.Check,
                                                        contentDescription = null,
                                                        tint = SingeeColors.VocalAccent,
                                                    )
                                                }
                                            } else {
                                                null
                                            },
                                            onClick = {
                                                showModeMenu = false
                                                onSelectMode(mode)
                                            },
                                        )
                                    }
                                }
                            }
                        }
                    }

                    when (state.selectedMode) {
                        AccompanimentMode.SYSTEM_PASSTHROUGH -> {
                            SystemPlaybackCaptureCard(
                                authorized = state.telemetry.isSystemCaptureAuthorized,
                                recording = state.telemetry.isRecording,
                                onAuthorize = onRequestMediaProjection,
                                onRevoke = onRevokeMediaProjection,
                            )
                        }

                        AccompanimentMode.FILE_PLAYBACK -> {
                            FileAccompanimentCard(
                                fileName = state.loadedFileName,
                                durationSec = state.loadedFileDurationSec,
                                isLoading = state.isLoadingFile,
                                recording = state.telemetry.isRecording,
                                onImport = onImportAccompaniment,
                            )
                        }

                        else -> {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                                    .padding(10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.MusicNote,
                                    contentDescription = null,
                                    tint = SingeeColors.VocalAccent,
                                )
                                Text(
                                    text = "后台播放其他音乐 App，仅录制 48 kHz 无损人声干轨（建议佩戴耳机防漏音）。",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
            }

            // Hero live dual-track stage card
            Card(
                shape = RoundedCornerShape(16.dp),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        val (dotColor, statusText) = when {
                            state.telemetry.isRecording -> SingeeColors.DangerRed to "录制中 · 48 kHz"
                            state.telemetry.isMonitoring -> SingeeColors.OkGreen to "试麦电平中"
                            else -> MaterialTheme.colorScheme.onSurfaceVariant to "就绪"
                        }
                        Row(
                            modifier = Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(
                                    if (state.telemetry.isRecording) {
                                        SingeeColors.DangerRed.copy(alpha = 0.14f)
                                    } else {
                                        MaterialTheme.colorScheme.surfaceVariant
                                    },
                                )
                                .padding(horizontal = 10.dp, vertical = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(8.dp)
                                    .clip(CircleShape)
                                    .background(dotColor),
                            )
                            Text(
                                text = statusText,
                                style = MaterialTheme.typography.labelMedium,
                                fontWeight = FontWeight.SemiBold,
                                color = if (state.telemetry.isRecording) SingeeColors.DangerRed else MaterialTheme.colorScheme.onSurface,
                            )
                        }

                        Text(
                            text = if (state.telemetry.isRecording) {
                                SingeeViewModel.formatStopwatch(state.telemetry.recordedVocalFrames)
                            } else {
                                "00:00.0"
                            },
                            style = MaterialTheme.typography.headlineSmall.copy(
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.Bold,
                            ),
                            color = if (state.telemetry.isRecording) SingeeColors.DangerRed else MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }

                    LiveWaveformCanvas(
                        vocalHistory = state.vocalWaveHistory,
                        bgmHistory = state.bgmWaveHistory,
                        showBgmLane = showBgmLane,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(if (showBgmLane) 132.dp else 96.dp),
                    )

                    MeterBarRow(
                        label = "人声",
                        peak = state.telemetry.vocalPeak,
                        clipped = state.telemetry.vocalClipped,
                        accent = SingeeColors.VocalAccent,
                    )

                    if (showBgmLane) {
                        MeterBarRow(
                            label = if (state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH) "内录伴奏" else "伴奏",
                            peak = state.telemetry.bgmPeak,
                            clipped = false,
                            accent = SingeeColors.BgmAccent,
                        )
                    }
                }
            }
        }

        HorizontalDivider()

        // Bottom thumb-zone transport dock (zero vocal ear-return controls or disabled placeholders)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(MaterialTheme.colorScheme.surface)
                .padding(horizontal = 18.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceEvenly,
        ) {
            DockActionButton(
                icon = Icons.Rounded.GraphicEq,
                label = if (state.telemetry.isMonitoring) "测电平中" else "试麦电平",
                active = state.telemetry.isMonitoring,
                accent = SingeeColors.VocalAccent,
                enabled = !state.telemetry.isRecording && !state.isFinishingRecording,
                onClick = onToggleLevelPreview,
            )

            // Center Record / Stop button
            Box(
                modifier = Modifier
                    .size(78.dp)
                    .clip(CircleShape)
                    .background(SingeeColors.DangerRed.copy(alpha = if (state.telemetry.isRecording) 0.16f else 0.08f))
                    .border(
                        width = 3.dp,
                        color = SingeeColors.DangerRed.copy(alpha = if (state.telemetry.isRecording) 0.7f else 0.4f),
                        shape = CircleShape,
                    )
                    .clickable(enabled = !state.isFinishingRecording && !state.isLoadingFile) {
                        onToggleRecording()
                    },
                contentAlignment = Alignment.Center,
            ) {
                if (state.telemetry.isRecording) {
                    Box(
                        modifier = Modifier
                            .size(28.dp)
                            .clip(RoundedCornerShape(8.dp))
                            .background(SingeeColors.DangerRed),
                    )
                } else {
                    Box(
                        modifier = Modifier
                            .size(58.dp)
                            .clip(CircleShape)
                            .background(SingeeColors.VocalAccent),
                    )
                }
            }

            when (state.selectedMode) {
                AccompanimentMode.FILE_PLAYBACK -> {
                    DockActionButton(
                        icon = Icons.Rounded.VolumeUp,
                        label = "伴奏音量",
                        active = false,
                        accent = SingeeColors.BgmAccent,
                        enabled = true,
                        onClick = { showBgmVolumeSheet = true },
                    )
                }

                AccompanimentMode.SYSTEM_PASSTHROUGH -> {
                    val active = state.telemetry.isSystemCaptureAuthorized
                    DockActionButton(
                        icon = Icons.Rounded.Cast,
                        label = if (active) "停止内录" else "开启内录",
                        active = active,
                        accent = if (active) SingeeColors.OkGreen else SingeeColors.BgmAccent,
                        enabled = !state.telemetry.isRecording,
                        onClick = {
                            if (active) onRevokeMediaProjection() else onRequestMediaProjection()
                        },
                    )
                }

                else -> {
                    DockActionButton(
                        icon = Icons.Rounded.LibraryMusic,
                        label = "作品库",
                        active = false,
                        accent = MaterialTheme.colorScheme.onSurface,
                        enabled = !state.telemetry.isRecording,
                        onClick = onOpenProjects,
                    )
                }
            }
        }
    }

    if (showBgmVolumeSheet && state.selectedMode == AccompanimentMode.FILE_PLAYBACK) {
        ModalBottomSheet(onDismissRequest = { showBgmVolumeSheet = false }) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column {
                        Text("伴奏播放音量", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        Text(
                            "仅调节跟唱时的伴奏听感，落盘伴奏保持推子前原电平",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Text(
                        "${(state.bgmPlaybackGain * 100f).roundToInt()}%",
                        style = MaterialTheme.typography.labelLarge.copy(fontFamily = FontFamily.Monospace),
                    )
                }
                Slider(
                    value = state.bgmPlaybackGain,
                    onValueChange = onChangeBgmPlaybackGain,
                    valueRange = 0f..2f,
                    colors = SliderDefaults.colors(
                        thumbColor = SingeeColors.BgmAccent,
                        activeTrackColor = SingeeColors.BgmAccent,
                    ),
                )
                Spacer(modifier = Modifier.height(16.dp))
            }
        }
    }
}

@Composable
private fun SystemPlaybackCaptureCard(
    authorized: Boolean,
    recording: Boolean,
    onAuthorize: () -> Unit,
    onRevoke: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .padding(10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            imageVector = Icons.Rounded.Cast,
            contentDescription = null,
            tint = if (authorized) SingeeColors.OkGreen else SingeeColors.BgmAccent,
        )
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = if (authorized) "系统内录已授权 · 48 kHz 立体声" else "等待授权系统内录",
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.SemiBold,
                color = if (authorized) SingeeColors.OkGreen else MaterialTheme.colorScheme.onSurface,
            )
            Text(
                text = "使用 AudioPlaybackCapture（已自动排除自身 UID），切到任意音乐或视频 App 即可同步分轨录制。",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        if (authorized) {
            OutlinedButton(onClick = onRevoke, enabled = !recording) {
                Text("停止")
            }
        } else {
            Button(
                onClick = onAuthorize,
                enabled = !recording,
                colors = ButtonDefaults.buttonColors(containerColor = SingeeColors.BgmAccent),
            ) {
                Text("开启内录")
            }
        }
    }
}

@Composable
private fun FileAccompanimentCard(
    fileName: String?,
    durationSec: Double?,
    isLoading: Boolean,
    recording: Boolean,
    onImport: () -> Unit,
) {
    if (fileName == null) {
        Button(
            onClick = onImport,
            enabled = !recording && !isLoading,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Icon(Icons.Rounded.FolderOpen, contentDescription = null)
            Spacer(modifier = Modifier.width(8.dp))
            Text(if (isLoading) "正在解析音轨…" else "导入伴奏音频或视频（MP3 / WAV / M4A / MP4）")
        }
    } else {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(MaterialTheme.colorScheme.surfaceVariant)
                .padding(10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(Icons.Rounded.MusicNote, contentDescription = null, tint = SingeeColors.BgmAccent)
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = fileName,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (durationSec != null) {
                    Text(
                        text = SingeeViewModel.formatDurationSec(durationSec),
                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            FilledTonalButton(onClick = onImport, enabled = !recording && !isLoading) {
                Text("更换")
            }
        }
    }
}

@Composable
private fun LiveWaveformCanvas(
    vocalHistory: List<Float>,
    bgmHistory: List<Float>,
    showBgmLane: Boolean,
    modifier: Modifier = Modifier,
) {
    val bgColor = MaterialTheme.colorScheme.surfaceVariant
    Canvas(
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .background(bgColor)
            .padding(horizontal = 8.dp, vertical = 8.dp),
    ) {
        val count = max(vocalHistory.size, 1)
        val slotW = size.width / count.toFloat()
        val barW = max(slotW * 0.58f, 2f)

        val vocalMidY = if (showBgmLane) size.height * 0.27f else size.height * 0.5f
        val vocalMaxHalf = if (showBgmLane) size.height * 0.22f else size.height * 0.42f

        for (i in vocalHistory.indices) {
            val amp = vocalHistory[i].coerceIn(0f, 1f)
            val halfH = max(2f, amp * vocalMaxHalf)
            val x = i * slotW + (slotW - barW) * 0.5f
            drawRoundRect(
                color = SingeeColors.VocalAccent.copy(alpha = 0.85f),
                topLeft = Offset(x, vocalMidY - halfH),
                size = Size(barW, halfH * 2f),
                cornerRadius = CornerRadius(barW * 0.5f, barW * 0.5f),
            )
        }

        if (showBgmLane) {
            val bgmMidY = size.height * 0.73f
            val bgmMaxHalf = size.height * 0.22f
            for (i in bgmHistory.indices) {
                val amp = bgmHistory[i].coerceIn(0f, 1f)
                val halfH = max(2f, amp * bgmMaxHalf)
                val x = i * slotW + (slotW - barW) * 0.5f
                drawRoundRect(
                    color = SingeeColors.BgmAccent.copy(alpha = 0.8f),
                    topLeft = Offset(x, bgmMidY - halfH),
                    size = Size(barW, halfH * 2f),
                    cornerRadius = CornerRadius(barW * 0.5f, barW * 0.5f),
                )
            }
        }
    }
}

@Composable
private fun MeterBarRow(
    label: String,
    peak: Float,
    clipped: Boolean,
    accent: Color,
) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(if (clipped) SingeeColors.DangerRed else accent),
                )
                Text(label, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (clipped) {
                Text("削波", style = MaterialTheme.typography.labelSmall, color = SingeeColors.DangerRed, fontWeight = FontWeight.Bold)
            }
        }
        val trackColor = MaterialTheme.colorScheme.surfaceVariant
        Canvas(
            modifier = Modifier
                .fillMaxWidth()
                .height(8.dp)
                .clip(RoundedCornerShape(4.dp)),
        ) {
            val segments = 24
            val gap = 3f
            val segW = (size.width - gap * (segments - 1)) / segments
            val lit = (peak.coerceIn(0f, 1f) * segments).roundToInt()
            for (idx in 0 until segments) {
                val color = when {
                    idx >= lit -> trackColor
                    idx >= segments - 3 -> SingeeColors.DangerRed
                    idx >= segments - 6 -> SingeeColors.WarnAmber
                    else -> accent
                }
                drawRoundRect(
                    color = color,
                    topLeft = Offset(idx * (segW + gap), 0f),
                    size = Size(segW, size.height),
                    cornerRadius = CornerRadius(3f, 3f),
                )
            }
        }
    }
}

@Composable
private fun DockActionButton(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    active: Boolean,
    accent: Color,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.clickable(enabled = enabled, onClick = onClick),
    ) {
        Box(
            modifier = Modifier
                .size(50.dp)
                .clip(CircleShape)
                .background(
                    if (active) accent.copy(alpha = 0.16f) else MaterialTheme.colorScheme.surfaceVariant,
                )
                .border(
                    width = 1.dp,
                    color = if (active) accent.copy(alpha = 0.55f) else MaterialTheme.colorScheme.outline,
                    shape = CircleShape,
                ),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = label,
                tint = if (enabled) (if (active) accent else MaterialTheme.colorScheme.onSurface) else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f),
            )
        }
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = if (active) accent else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
