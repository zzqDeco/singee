// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoFixHigh
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Save
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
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
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import uniffi.singee_bridge.MusicalScale
import uniffi.singee_bridge.NoteEditMode
import uniffi.singee_bridge.VocalPolishConfig
import uniffi.singee_bridge.VocalPolishPreset
import java.util.Locale
import kotlin.math.roundToInt

@Composable
fun ProjectsScreen(
    state: SingeeUiState,
    onOpenProject: (String) -> Unit,
    onCloseEditor: () -> Unit,
    onRenameProject: (String) -> Unit,
    onDeleteProject: () -> Unit,
    onTogglePlayback: () -> Unit,
    onStopPlayback: () -> Unit,
    onSeekPlayback: (Double) -> Unit,
    onChangeVocalGainDb: (Double) -> Unit,
    onChangeBgmGainDb: (Double) -> Unit,
    onChangeAlignmentOffsetMs: (Double) -> Unit,
    onChangeOriginalVocalMix: (Double) -> Unit,
    onToggleUseCleanVocal: (Boolean) -> Unit,
    onRunOneClickOptimize: () -> Unit,
    onSeparateBgm: () -> Unit,
    onExtractCleanVocal: () -> Unit,
    onCancelAiJob: () -> Unit,
    onToggleVocalMute: () -> Unit,
    onToggleBgmMute: () -> Unit,
    onToggleSolo: (AndroidSoloTrack) -> Unit,
    onSaveMix: () -> Unit,
    onSelectPolishPreset: (VocalPolishPreset?) -> Unit,
    onUpdatePolishSlider: ((VocalPolishConfig) -> VocalPolishConfig) -> Unit,
    onUpdatePolishKey: (UByte?, MusicalScale, Boolean) -> Unit,
    onToggleDryCompare: () -> Unit,
    onApplyAutoBalance: () -> Unit,
    onEnsureNotesAnalyzed: () -> Unit,
    onUpdateNoteEdit: (UInt, Int, NoteEditMode) -> Unit,
    onResetAllNoteEdits: () -> Unit,
    onExportWav: () -> Unit,
    onShareExport: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val selected = state.editingProjectId?.let { id ->
        state.projects.firstOrNull { it.projectId == id }
    }
    var showRenameDialog by remember { mutableStateOf(false) }
    var renameDraft by remember { mutableStateOf("") }
    var showDeleteDialog by remember { mutableStateOf(false) }
    var showPolishDrawer by remember { mutableStateOf(false) }
    var showNoteSheet by remember { mutableStateOf(false) }
    var showKeyMenu by remember { mutableStateOf(false) }

    if (state.projects.isEmpty()) {
        Box(
            modifier = modifier.fillMaxSize(),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = "暂无作品，先到「录音」页录制一段吧。",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        return
    }

    if (selected == null) {
        Column(
            modifier = modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            state.projects.forEach { project ->
                Card(
                    shape = RoundedCornerShape(14.dp),
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onOpenProject(project.projectId) },
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Text(
                                text = project.displayName ?: project.projectId,
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                text = "${SingeeViewModel.formatDurationMs(maxOf(project.vocalDurationMs, project.bgmDurationMs).toLong())} · ${SingeeViewModel.modeShortLabel(project.accompanimentMode)}",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Icon(
                            imageVector = Icons.Rounded.ChevronRight,
                            contentDescription = "进入编辑",
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    val badgeText = when {
                        project.hasPolishedVocal && project.usePolishedVocal -> "已修音"
                        project.hasCleanVocal -> "已净声"
                        project.hasBgmInstrumental -> "已去原唱"
                        else -> null
                    }
                    if (badgeText != null) {
                        Text(
                            text = badgeText,
                            style = MaterialTheme.typography.labelSmall,
                            color = SingeeColors.OkGreen,
                            fontWeight = FontWeight.Medium,
                            modifier = Modifier
                                .padding(start = 14.dp, bottom = 10.dp)
                                .clip(RoundedCornerShape(999.dp))
                                .background(SingeeColors.OkGreen.copy(alpha = 0.14f))
                                .padding(horizontal = 8.dp, vertical = 2.dp),
                        )
                    }
                }
            }
            Spacer(modifier = Modifier.height(12.dp))
        }
        return
    }

    BackHandler(onBack = onCloseEditor)

    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Back to project list navigation bar
        Row(
            modifier = Modifier
                .clip(RoundedCornerShape(10.dp))
                .clickable(onClick = onCloseEditor)
                .padding(horizontal = 4.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Icon(
                imageVector = Icons.Rounded.ChevronLeft,
                contentDescription = "返回作品列表",
                tint = SingeeColors.VocalAccent,
            )
            Text(
                text = "返回作品列表",
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.SemiBold,
                color = SingeeColors.VocalAccent,
            )
        }

        // Selected project header + transport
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
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = selected.displayName ?: selected.projectId,
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = "${SingeeViewModel.modeShortLabel(selected.accompanimentMode)} · ${SingeeViewModel.formatDurationMs(selected.vocalDurationMs.toLong())}",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Row {
                        IconButton(onClick = {
                            renameDraft = selected.displayName ?: selected.projectId
                            showRenameDialog = true
                        }) {
                            Icon(Icons.Rounded.Edit, contentDescription = "重命名")
                        }
                        IconButton(onClick = { showDeleteDialog = true }) {
                            Icon(Icons.Rounded.Delete, contentDescription = "删除", tint = SingeeColors.DangerRed)
                        }
                    }
                }

                // Transport & Scrubber
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Button(
                        onClick = onTogglePlayback,
                        colors = ButtonDefaults.buttonColors(containerColor = SingeeColors.VocalAccent),
                    ) {
                        Icon(
                            imageVector = if (state.playback.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                            contentDescription = null,
                        )
                        Spacer(modifier = Modifier.width(4.dp))
                        Text(if (state.playback.isPlaying) "暂停" else "播放")
                    }
                    OutlinedButton(onClick = onStopPlayback) {
                        Icon(Icons.Rounded.Stop, contentDescription = null)
                    }
                    Spacer(modifier = Modifier.weight(1f))
                    Text(
                        text = "${SingeeViewModel.formatDurationSec(state.playback.currentTimeSec)} / ${SingeeViewModel.formatDurationSec(state.playback.durationSec)}",
                        style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                    )
                }

                val maxDur = state.playback.durationSec.coerceAtLeast(0.1).toFloat()
                Slider(
                    value = state.playback.currentTimeSec.toFloat().coerceIn(0f, maxDur),
                    onValueChange = { onSeekPlayback(it.toDouble()) },
                    valueRange = 0f..maxDur,
                    colors = SliderDefaults.colors(
                        thumbColor = SingeeColors.VocalAccent,
                        activeTrackColor = SingeeColors.VocalAccent,
                    ),
                )

                // Solo / Mute controls
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    FilterChip(
                        selected = state.soloTrack == AndroidSoloTrack.VOCAL,
                        onClick = { onToggleSolo(AndroidSoloTrack.VOCAL) },
                        label = { Text("人声独奏") },
                    )
                    FilterChip(
                        selected = state.mixVocalMuted,
                        onClick = onToggleVocalMute,
                        label = { Text("人声静音") },
                    )
                    if (selected.hasBgm) {
                        FilterChip(
                            selected = state.soloTrack == AndroidSoloTrack.BGM,
                            onClick = { onToggleSolo(AndroidSoloTrack.BGM) },
                            label = { Text("伴奏独奏") },
                        )
                        FilterChip(
                            selected = state.mixBgmMuted,
                            onClick = onToggleBgmMute,
                            label = { Text("伴奏静音") },
                        )
                    }
                }
            }
        }

        // Offline AI One-Click Optimize, Stem Separation & Clean Vocal Card
        Card(
            shape = RoundedCornerShape(16.dp),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "AI 净声与去原唱",
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                    val readyModels = (if (state.stemPackReady) 1 else 0) + (if (state.denoisePackReady) 1 else 0)
                    Text(
                        text = "模型 $readyModels/2",
                        style = MaterialTheme.typography.labelSmall,
                        color = if (readyModels == 2) SingeeColors.OkGreen else MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }

                if (state.isSeparatingStem || state.isExtractingCleanVocal) {
                    Text(
                        text = state.aiJobStatusText.ifEmpty { "正在处理…" },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    LinearProgressIndicator(
                        progress = { state.aiJobProgress.coerceIn(0f, 1f) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    OutlinedButton(onClick = onCancelAiJob) {
                        Text("取消处理")
                    }
                } else {
                    Button(
                        onClick = onRunOneClickOptimize,
                        enabled = !state.isBusyProcessingAi,
                        modifier = Modifier.fillMaxWidth(),
                        colors = ButtonDefaults.buttonColors(containerColor = SingeeColors.VocalAccent),
                    ) {
                        Text("一键全部优化（净声 + 自动修音）")
                    }
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        if (selected.hasBgm) {
                            OutlinedButton(
                                onClick = onSeparateBgm,
                                enabled = !state.isBusyProcessingAi,
                            ) {
                                Text(if (selected.hasBgmInstrumental) "重新去原唱" else "去伴奏原唱")
                            }
                        }
                        OutlinedButton(
                            onClick = onExtractCleanVocal,
                            enabled = !state.isBusyProcessingAi,
                        ) {
                            Text(if (selected.hasCleanVocal) "重新提取净声" else "人声深度净噪")
                        }
                        if (selected.hasCleanVocal) {
                            FilterChip(
                                selected = state.mixUseCleanVocal,
                                onClick = { onToggleUseCleanVocal(!state.mixUseCleanVocal) },
                                label = { Text("使用 AI 净声") },
                            )
                        }
                    }
                }
            }
        }

        // Mix gains & alignment card
        Card(
            shape = RoundedCornerShape(16.dp),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("混音与对齐", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    FilledTonalButton(onClick = onSaveMix) {
                        Icon(Icons.Rounded.Save, contentDescription = null)
                        Spacer(modifier = Modifier.width(6.dp))
                        Text("保存混音")
                    }
                }

                LabeledSlider(
                    title = "人声音量",
                    valueText = SingeeViewModel.formatSignedDb(state.mixVocalGainDb),
                    value = state.mixVocalGainDb.toFloat(),
                    range = -24f..18f,
                    tint = SingeeColors.VocalAccent,
                    onValueChange = { onChangeVocalGainDb(it.toDouble()) },
                )

                if (selected.hasBgm) {
                    LabeledSlider(
                        title = "伴奏音量",
                        valueText = SingeeViewModel.formatSignedDb(state.mixBgmGainDb),
                        value = state.mixBgmGainDb.toFloat(),
                        range = -24f..18f,
                        tint = SingeeColors.BgmAccent,
                        onValueChange = { onChangeBgmGainDb(it.toDouble()) },
                    )

                    LabeledSlider(
                        title = "人声对齐偏移",
                        valueText = SingeeViewModel.formatSignedMs(state.mixAlignmentOffsetMs),
                        value = state.mixAlignmentOffsetMs.toFloat(),
                        range = -600f..600f,
                        tint = SingeeColors.VocalAccent,
                        onValueChange = { onChangeAlignmentOffsetMs(it.toDouble()) },
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = { onChangeAlignmentOffsetMs(state.mixAlignmentOffsetMs - 10.0) }) {
                            Text("-10 ms")
                        }
                        OutlinedButton(onClick = { onChangeAlignmentOffsetMs(state.mixAlignmentOffsetMs + 10.0) }) {
                            Text("+10 ms")
                        }
                    }

                    if (selected.hasBgmInstrumental) {
                        LabeledSlider(
                            title = "原唱保留比例",
                            valueText = if (state.mixOriginalVocalMix <= 0.005) {
                                "0%（纯伴奏）"
                            } else {
                                "${(state.mixOriginalVocalMix * 100.0).roundToInt()}%"
                            },
                            value = state.mixOriginalVocalMix.toFloat(),
                            range = 0f..1f,
                            tint = SingeeColors.BgmAccent,
                            onValueChange = { onChangeOriginalVocalMix(it.toDouble()) },
                        )
                    }
                }
            }
        }

        // Vocal Engine v2 Auto-Tune & Polish card
        val polishCfg = state.polishConfig
        if (polishCfg != null) {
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
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Icon(Icons.Rounded.AutoFixHigh, contentDescription = null, tint = SingeeColors.VocalAccent)
                            Text("修音引擎 v2 · 润色", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        }
                        if (state.isPolishing) {
                            CircularProgressIndicator(modifier = Modifier.height(18.dp).width(18.dp), strokeWidth = 2.dp)
                        } else if (state.polishResult != null) {
                            Text(
                                text = String.format(
                                    Locale.US,
                                    "%.0f¢ → %.0f¢",
                                    state.polishResult.medianAbsCentsBefore,
                                    state.polishResult.medianAbsCentsAfter,
                                ),
                                style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                color = SingeeColors.OkGreen,
                            )
                        }
                    }

                    // Preset chips
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        FilterChip(
                            selected = !polishCfg.enabled,
                            onClick = { onSelectPolishPreset(null) },
                            label = { Text("关闭") },
                        )
                        listOf(
                            VocalPolishPreset.NATURAL,
                            VocalPolishPreset.POP_KTV,
                            VocalPolishPreset.STUDIO,
                            VocalPolishPreset.WARM_FOLK,
                            VocalPolishPreset.LIGHT_ELECTRO,
                        ).forEach { preset ->
                            FilterChip(
                                selected = polishCfg.enabled && polishCfg.preset == preset,
                                onClick = { onSelectPolishPreset(preset) },
                                label = { Text(SingeeViewModel.presetLabel(preset)) },
                            )
                        }
                    }

                    // Key, A/B compare, balance, manual note editor
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box {
                            OutlinedButton(onClick = { showKeyMenu = true }) {
                                val keyLabel = if (!polishCfg.keyManual) {
                                    val det = state.polishResult
                                    if (det != null) {
                                        val name = SingeeViewModel.PITCH_CLASS_NAMES.getOrElse(det.detectedKeyRootPitchClass.toInt()) { "C" }
                                        val sName = when (det.detectedScale) {
                                            MusicalScale.MAJOR -> "大调"
                                            MusicalScale.MINOR -> "小调"
                                            MusicalScale.CHROMATIC -> "半音"
                                        }
                                        "自动 · $name $sName"
                                    } else {
                                        "自动调性"
                                    }
                                } else {
                                    val name = SingeeViewModel.PITCH_CLASS_NAMES.getOrElse(polishCfg.keyRoot?.toInt() ?: 0) { "C" }
                                    val sName = when (polishCfg.scale) {
                                        MusicalScale.MAJOR -> "大调"
                                        MusicalScale.MINOR -> "小调"
                                        MusicalScale.CHROMATIC -> "半音"
                                    }
                                    "$name $sName"
                                }
                                Text(keyLabel)
                            }
                            DropdownMenu(expanded = showKeyMenu, onDismissRequest = { showKeyMenu = false }) {
                                DropdownMenuItem(
                                    text = { Text("自动识别调性") },
                                    onClick = {
                                        showKeyMenu = false
                                        onUpdatePolishKey(null, MusicalScale.MAJOR, false)
                                    },
                                )
                                SingeeViewModel.PITCH_CLASS_NAMES.forEachIndexed { idx, name ->
                                    DropdownMenuItem(
                                        text = { Text("$name 大调") },
                                        onClick = {
                                            showKeyMenu = false
                                            onUpdatePolishKey(idx.toUByte(), MusicalScale.MAJOR, true)
                                        },
                                    )
                                    DropdownMenuItem(
                                        text = { Text("$name 小调") },
                                        onClick = {
                                            showKeyMenu = false
                                            onUpdatePolishKey(idx.toUByte(), MusicalScale.MINOR, true)
                                        },
                                    )
                                }
                            }
                        }

                        FilterChip(
                            selected = state.isComparingDryVocal,
                            onClick = onToggleDryCompare,
                            enabled = selected.hasPolishedVocal && polishCfg.enabled,
                            label = { Text("A/B 原声") },
                        )

                        if (state.polishResult != null) {
                            OutlinedButton(onClick = onApplyAutoBalance) {
                                Text("一键平衡")
                            }
                        }

                        OutlinedButton(onClick = {
                            onEnsureNotesAnalyzed()
                            showNoteSheet = true
                        }) {
                            Icon(Icons.Rounded.Tune, contentDescription = null)
                            Spacer(modifier = Modifier.width(4.dp))
                            Text("手动修音符")
                        }
                    }

                    // Collapsible 3x2 fine-tune drawer
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .clickable { showPolishDrawer = !showPolishDrawer }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text("精调参数（高音支撑 · 房间除闷 · 空间混响）", style = MaterialTheme.typography.labelMedium)
                        Icon(
                            imageVector = if (showPolishDrawer) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                            contentDescription = null,
                        )
                    }

                    if (showPolishDrawer) {
                        LabeledSlider(
                            title = "修音强度",
                            valueText = "${(polishCfg.pitchAmount * 100f).roundToInt()}%",
                            value = polishCfg.pitchAmount,
                            range = 0f..1f,
                            tint = SingeeColors.VocalAccent,
                            onValueChange = { v -> onUpdatePolishSlider { it.copy(pitchAmount = v) } },
                        )
                        LabeledSlider(
                            title = "过渡速度",
                            valueText = "${(polishCfg.pitchSpeed * 100f).roundToInt()}%",
                            value = polishCfg.pitchSpeed,
                            range = 0f..1f,
                            tint = SingeeColors.VocalAccent,
                            onValueChange = { v -> onUpdatePolishSlider { it.copy(pitchSpeed = v) } },
                        )
                        LabeledSlider(
                            title = "高音支撑",
                            valueText = "${(polishCfg.highNoteSupport * 100f).roundToInt()}%",
                            value = polishCfg.highNoteSupport,
                            range = 0f..1f,
                            tint = SingeeColors.VocalAccent,
                            onValueChange = { v -> onUpdatePolishSlider { it.copy(highNoteSupport = v) } },
                        )
                        LabeledSlider(
                            title = "房间除闷",
                            valueText = "${(polishCfg.roomClarity * 100f).roundToInt()}%",
                            value = polishCfg.roomClarity,
                            range = 0f..1f,
                            tint = SingeeColors.BgmAccent,
                            onValueChange = { v -> onUpdatePolishSlider { it.copy(roomClarity = v) } },
                        )
                        LabeledSlider(
                            title = "高频通透",
                            valueText = "${(polishCfg.clarity * 100f).roundToInt()}%",
                            value = polishCfg.clarity,
                            range = 0f..1f,
                            tint = SingeeColors.BgmAccent,
                            onValueChange = { v -> onUpdatePolishSlider { it.copy(clarity = v) } },
                        )
                        LabeledSlider(
                            title = "空间混响",
                            valueText = "${(polishCfg.reverb * 100f).roundToInt()}%",
                            value = polishCfg.reverb,
                            range = 0f..1f,
                            tint = SingeeColors.BgmAccent,
                            onValueChange = { v -> onUpdatePolishSlider { it.copy(reverb = v) } },
                        )
                        LabeledSlider(
                            title = "伴奏融合度",
                            valueText = "${(polishCfg.mixGlue * 100f).roundToInt()}%",
                            value = polishCfg.mixGlue,
                            range = 0f..1f,
                            tint = SingeeColors.BgmAccent,
                            onValueChange = { v -> onUpdatePolishSlider { it.copy(mixGlue = v) } },
                        )
                    }
                }
            }
        }

        // Export card
        Card(
            shape = RoundedCornerShape(16.dp),
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text("无损导出", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Button(
                        onClick = onExportWav,
                        enabled = !state.isExporting,
                        modifier = Modifier.weight(1f),
                    ) {
                        Text(if (state.isExporting) "正在导出…" else "导出 48 kHz 无损 WAV")
                    }
                    val exportPath = state.lastExportPath
                    if (exportPath != null) {
                        FilledTonalButton(onClick = { onShareExport(exportPath) }) {
                            Icon(Icons.Rounded.Share, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("分享")
                        }
                    }
                }
                if (state.lastExportSummary != null) {
                    Text(
                        text = state.lastExportSummary,
                        style = MaterialTheme.typography.bodySmall,
                        color = SingeeColors.OkGreen,
                    )
                }
            }
        }

        Spacer(modifier = Modifier.height(16.dp))
    }

    if (showRenameDialog) {
        AlertDialog(
            onDismissRequest = { showRenameDialog = false },
            title = { Text("重命名作品") },
            text = {
                OutlinedTextField(
                    value = renameDraft,
                    onValueChange = { renameDraft = it },
                    singleLine = true,
                    label = { Text("作品名称") },
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    showRenameDialog = false
                    onRenameProject(renameDraft)
                }) {
                    Text("确定")
                }
            },
            dismissButton = {
                TextButton(onClick = { showRenameDialog = false }) {
                    Text("取消")
                }
            },
        )
    }

    if (showDeleteDialog) {
        AlertDialog(
            onDismissRequest = { showDeleteDialog = false },
            title = { Text("删除作品") },
            text = { Text("确定要永久删除「${selected.displayName ?: selected.projectId}」及其原始分轨文件吗？") },
            confirmButton = {
                TextButton(onClick = {
                    showDeleteDialog = false
                    onDeleteProject()
                }) {
                    Text("删除", color = SingeeColors.DangerRed)
                }
            },
            dismissButton = {
                TextButton(onClick = { showDeleteDialog = false }) {
                    Text("取消")
                }
            },
        )
    }

    if (showNoteSheet) {
        NoteTuningSheet(
            notes = state.polishResult?.notes.orEmpty(),
            edits = state.polishConfig?.noteEdits.orEmpty(),
            isPolishing = state.isPolishing,
            onUpdateEdit = onUpdateNoteEdit,
            onResetAll = onResetAllNoteEdits,
            onDismiss = { showNoteSheet = false },
        )
    }
}

@Composable
private fun LabeledSlider(
    title: String,
    valueText: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    tint: androidx.compose.ui.graphics.Color,
    onValueChange: (Float) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(title, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(
                valueText,
                style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                fontWeight = FontWeight.SemiBold,
            )
        }
        Slider(
            value = value.coerceIn(range.start, range.endInclusive),
            onValueChange = onValueChange,
            valueRange = range,
            colors = SliderDefaults.colors(
                thumbColor = tint,
                activeTrackColor = tint,
            ),
        )
    }
}
