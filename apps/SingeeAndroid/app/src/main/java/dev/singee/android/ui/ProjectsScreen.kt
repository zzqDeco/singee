// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoFixHigh
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import uniffi.singee_bridge.MusicalScale
import uniffi.singee_bridge.NoteEditMode
import uniffi.singee_bridge.VocalPolishConfig
import uniffi.singee_bridge.VocalPolishPreset
import java.util.Locale
import kotlin.math.roundToInt

@Composable
fun ProjectsScreen(
    state: SingeeUiState,
    onGoToRecord: () -> Unit,
    onOpenProject: (String) -> Unit,
    onCloseEditor: () -> Unit,
    onTogglePlayback: () -> Unit,
    onSeekPlayback: (Double) -> Unit,
    onChangeVocalGainDb: (Double) -> Unit,
    onChangeBgmGainDb: (Double) -> Unit,
    onChangeAlignmentOffsetMs: (Double) -> Unit,
    onChangeOriginalVocalMix: (Double) -> Unit,
    onCommitMixSilently: (Boolean) -> Unit,
    onRunOneClickOptimize: () -> Unit,
    onCancelAiJob: () -> Unit,
    onToggleVocalMute: () -> Unit,
    onToggleBgmMute: () -> Unit,
    onToggleSolo: (AndroidSoloTrack) -> Unit,
    onSelectPolishPreset: (VocalPolishPreset?) -> Unit,
    onUpdatePolishSlider: ((VocalPolishConfig) -> VocalPolishConfig) -> Unit,
    onUpdatePolishKey: (UByte?, MusicalScale, Boolean) -> Unit,
    onToggleDryCompare: () -> Unit,
    onEnsureNotesAnalyzed: () -> Unit,
    onUpdateNoteEdit: (UInt, Int, NoteEditMode) -> Unit,
    onResetAllNoteEdits: () -> Unit,
    onShareExport: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val selected = state.editingProjectId?.let { id ->
        state.projects.firstOrNull { it.projectId == id }
    }
    var showPolishDrawer by remember { mutableStateOf(false) }
    var showNoteSheet by remember { mutableStateOf(false) }
    var showKeyMenu by remember { mutableStateOf(false) }

    if (state.projects.isEmpty()) {
        Column(
            modifier = modifier
                .fillMaxSize()
                .background(MaterialTheme.colorScheme.background)
                .padding(horizontal = 32.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Box(
                modifier = Modifier
                    .size(64.dp)
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.surface)
                    .border(1.dp, MaterialTheme.colorScheme.outlineVariant, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Rounded.GraphicEq,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(30.dp),
                )
            }
            Spacer(modifier = Modifier.height(14.dp))
            Text(
                text = "暂无作品",
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onBackground,
            )
            Spacer(modifier = Modifier.height(4.dp))
            Text(
                text = "完成录制后，双轨无损作品会自动保存在这里。",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(modifier = Modifier.height(18.dp))
            Button(
                onClick = onGoToRecord,
                shape = CircleShape,
                colors = ButtonDefaults.buttonColors(containerColor = SingeeColors.VocalAccent),
            ) {
                Text("前往录音", fontWeight = FontWeight.SemiBold)
            }
        }
        return
    }

    // Project list view
    if (selected == null) {
        LazyColumn(
            modifier = modifier
                .fillMaxSize()
                .background(MaterialTheme.colorScheme.background),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            items(state.projects, key = { it.projectId }) { project ->
                val title = SingeeViewModel.displayProjectTitle(project)
                val dateShort = SingeeViewModel.formatCreatedAtShort(project.createdAt, project.projectId)
                val duration = SingeeViewModel.formatDurationMs(maxOf(project.vocalDurationMs, project.bgmDurationMs).toLong())
                val statusTag: Pair<String, Color>? = when {
                    project.hasPolishedVocal && project.usePolishedVocal -> "已修音" to SingeeColors.VocalAccent
                    project.hasCleanVocal -> "已净声" to SingeeColors.OkGreen
                    project.hasBgmInstrumental -> "已去原唱" to SingeeColors.BgmAccent
                    else -> null
                }

                StudioSurfaceCard(
                    cornerRadius = 16.dp,
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 13.dp),
                    modifier = Modifier.clickable { onOpenProject(project.projectId) },
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(38.dp)
                                .clip(CircleShape)
                                .background(SingeeColors.VocalAccent.copy(alpha = 0.12f)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.GraphicEq,
                                contentDescription = null,
                                tint = SingeeColors.VocalAccent,
                                modifier = Modifier.size(19.dp),
                            )
                        }

                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Text(
                                text = title,
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurface,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                val metaText = listOf(dateShort, SingeeViewModel.modeShortLabel(project.accompanimentMode))
                                    .filter { it.isNotEmpty() }
                                    .joinToString(" · ")
                                Text(
                                    text = metaText,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1,
                                )
                                if (statusTag != null) {
                                    StudioStatusPill(text = statusTag.first, tint = statusTag.second)
                                }
                            }
                        }

                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Text(
                                text = duration,
                                style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Icon(
                                imageVector = Icons.Rounded.ChevronRight,
                                contentDescription = "进入编辑",
                                tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f),
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    }
                }
            }
        }
        return
    }

    // Unified single-screen project editor subpage
    BackHandler(onBack = onCloseEditor)
    val vocalMuted = (state.soloTrack == AndroidSoloTrack.NONE && state.mixVocalMuted) ||
        (state.soloTrack == AndroidSoloTrack.BGM)
    val bgmMuted = !selected.hasBgm ||
        (state.soloTrack == AndroidSoloTrack.NONE && state.mixBgmMuted) ||
        (state.soloTrack == AndroidSoloTrack.VOCAL)
    var isScrubbing by remember { mutableStateOf(false) }
    var scrubSec by remember { mutableStateOf(0.0) }
    val displayedTime = if (isScrubbing) scrubSec else state.playback.currentTimeSec
    val maxDuration = state.playback.durationSec.coerceAtLeast(
        maxOf(selected.vocalDurationMs, selected.bgmDurationMs).toDouble() / 1000.0,
    ).coerceAtLeast(0.1)

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // 1. Waveform Timeline Player Card
        StudioSurfaceCard(cornerRadius = 18.dp, contentPadding = PaddingValues(12.dp)) {
            DualTrackWaveformTimeline(
                vocalPeaks = state.editorVocalPeaks,
                bgmPeaks = state.editorBgmPeaks,
                hasBgm = selected.hasBgm,
                currentTimeSec = displayedTime,
                durationSec = maxDuration,
                alignmentOffsetMs = state.mixAlignmentOffsetMs,
                vocalMuted = vocalMuted,
                bgmMuted = bgmMuted,
                isComparingDry = state.isComparingDryVocal,
                onScrub = { newSec ->
                    isScrubbing = true
                    scrubSec = newSec
                },
                onScrubFinished = { finalSec ->
                    isScrubbing = false
                    scrubSec = finalSec
                    onSeekPlayback(finalSec)
                },
            )

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .background(SingeeColors.VocalAccent)
                        .clickable(onClick = onTogglePlayback),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = if (state.playback.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                        contentDescription = if (state.playback.isPlaying) "暂停" else "播放",
                        tint = Color.White,
                        modifier = Modifier.size(22.dp),
                    )
                }

                Text(
                    text = "${SingeeViewModel.formatDurationSec(displayedTime)} / ${SingeeViewModel.formatDurationSec(maxDuration)}",
                    style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )

                Spacer(modifier = Modifier.weight(1f))

                TrackMiniToggle(
                    label = "人声",
                    soloActive = state.soloTrack == AndroidSoloTrack.VOCAL,
                    mutedActive = state.mixVocalMuted,
                    accent = SingeeColors.VocalAccent,
                    onSolo = { onToggleSolo(AndroidSoloTrack.VOCAL) },
                    onMute = onToggleVocalMute,
                )
                if (selected.hasBgm) {
                    TrackMiniToggle(
                        label = "伴奏",
                        soloActive = state.soloTrack == AndroidSoloTrack.BGM,
                        mutedActive = state.mixBgmMuted,
                        accent = SingeeColors.BgmAccent,
                        onSolo = { onToggleSolo(AndroidSoloTrack.BGM) },
                        onMute = onToggleBgmMute,
                    )
                }
            }

            if (state.polishConfig?.enabled == true && selected.hasPolishedVocal) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.End,
                ) {
                    Box(
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(
                                if (state.isComparingDryVocal) {
                                    SingeeColors.WarnAmber
                                } else {
                                    SingeeColors.WarnAmber.copy(alpha = 0.14f)
                                },
                            )
                            .clickable(onClick = onToggleDryCompare)
                            .padding(horizontal = 11.dp, vertical = 5.dp),
                    ) {
                        Text(
                            text = if (state.isComparingDryVocal) "正在对比原声" else "对比原声",
                            style = MaterialTheme.typography.labelSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = if (state.isComparingDryVocal) Color.White else SingeeColors.WarnAmber,
                        )
                    }
                }
            }
        }

        // 2. Smart AI One-Tap Optimization Row (morphs into 3-stage stepper while busy)
        val alreadyOptimized = selected.hasBgmInstrumental || selected.hasCleanVocal || selected.hasPolishedVocal
        StudioSurfaceCard(cornerRadius = 18.dp, contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp)) {
            if (state.isSeparatingStem || state.isExtractingCleanVocal) {
                val activeStep = when {
                    state.isSeparatingStem -> 0
                    state.isExtractingCleanVocal -> 1
                    else -> 2
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    listOf("1 去原唱", "2 深度净噪", "3 修音融合").forEachIndexed { idx, stepName ->
                        val tint = when {
                            idx < activeStep -> SingeeColors.OkGreen
                            idx == activeStep -> SingeeColors.VocalAccent
                            else -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f)
                        }
                        Text(
                            text = stepName,
                            style = MaterialTheme.typography.labelSmall,
                            fontWeight = if (idx == activeStep) FontWeight.SemiBold else FontWeight.Medium,
                            color = tint,
                        )
                    }
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = state.aiJobStatusText.ifEmpty { "正在处理…" },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = "取消",
                        style = MaterialTheme.typography.labelSmall,
                        fontWeight = FontWeight.SemiBold,
                        color = SingeeColors.DangerRed,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(SingeeColors.DangerRed.copy(alpha = 0.12f))
                            .clickable(onClick = onCancelAiJob)
                            .padding(horizontal = 10.dp, vertical = 4.dp),
                    )
                }
                LinearProgressIndicator(
                    progress = { state.aiJobProgress.coerceIn(0f, 1f) },
                    color = SingeeColors.VocalAccent,
                    trackColor = MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(5.dp)
                        .clip(CircleShape),
                )
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(36.dp)
                            .clip(CircleShape)
                            .background(SingeeColors.VocalAccent.copy(alpha = 0.12f)),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.AutoFixHigh,
                            contentDescription = null,
                            tint = SingeeColors.VocalAccent,
                            modifier = Modifier.size(19.dp),
                        )
                    }

                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            text = "智能优化",
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        val summaryParts = buildList {
                            if (selected.hasBgmInstrumental) add("已去原唱")
                            if (selected.hasCleanVocal) add("AI 净声")
                            if (selected.hasPolishedVocal && selected.usePolishedVocal) add("已修音")
                        }
                        Text(
                            text = if (summaryParts.isNotEmpty()) {
                                summaryParts.joinToString(" · ")
                            } else {
                                "一键去原唱 · 净噪 · 自动修音配平"
                            },
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }

                    Button(
                        onClick = onRunOneClickOptimize,
                        enabled = !state.isBusyProcessingAi,
                        shape = CircleShape,
                        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 7.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = if (alreadyOptimized) SingeeColors.BgmAccent else SingeeColors.VocalAccent,
                        ),
                    ) {
                        Text(
                            text = if (alreadyOptimized) "重新优化" else "一键优化",
                            style = MaterialTheme.typography.labelMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
            }
        }

        // 3. Vocal Style & Collapsible Fine-Tuning Card
        val polishCfg = state.polishConfig
        if (polishCfg != null) {
            StudioSurfaceCard(cornerRadius = 18.dp, contentPadding = PaddingValues(14.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            text = "修音风格",
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                        )
                        if (state.isPolishing) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(14.dp),
                                strokeWidth = 2.dp,
                                color = SingeeColors.VocalAccent,
                            )
                        } else if (state.polishResult != null) {
                            StudioStatusPill(
                                text = String.format(
                                    Locale.US,
                                    "%.0f¢ → %.0f¢",
                                    state.polishResult.medianAbsCentsBefore,
                                    state.polishResult.medianAbsCentsAfter,
                                ),
                                tint = SingeeColors.OkGreen,
                            )
                        }
                    }

                    Box {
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
                        } else if (polishCfg.scale == MusicalScale.CHROMATIC) {
                            "半音阶"
                        } else {
                            val name = SingeeViewModel.PITCH_CLASS_NAMES.getOrElse(polishCfg.keyRoot?.toInt() ?: 0) { "C" }
                            val sName = if (polishCfg.scale == MusicalScale.MINOR) "小调" else "大调"
                            "$name $sName"
                        }
                        Row(
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                .clickable { showKeyMenu = true }
                                .padding(start = 10.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Text(
                                text = keyLabel,
                                style = MaterialTheme.typography.labelSmall,
                                fontWeight = FontWeight.Medium,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            Icon(
                                imageVector = Icons.Rounded.KeyboardArrowDown,
                                contentDescription = "选择调性",
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.size(15.dp),
                            )
                        }

                        DropdownMenu(
                            expanded = showKeyMenu,
                            onDismissRequest = { showKeyMenu = false },
                            containerColor = MaterialTheme.colorScheme.surface,
                        ) {
                            DropdownMenuItem(
                                text = { Text("自动识别调性") },
                                onClick = {
                                    showKeyMenu = false
                                    onUpdatePolishKey(null, MusicalScale.MAJOR, false)
                                },
                            )
                            DropdownMenuItem(
                                text = { Text("半音阶（不限调）") },
                                onClick = {
                                    showKeyMenu = false
                                    onUpdatePolishKey(null, MusicalScale.CHROMATIC, true)
                                },
                            )
                            HorizontalDivider()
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
                }

                // Clean preset capsule strip (no checkmarks)
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    StudioPresetChip(
                        label = "原声",
                        selected = !polishCfg.enabled,
                        onClick = { onSelectPolishPreset(null) },
                    )
                    listOf(
                        VocalPolishPreset.NATURAL to "自然微修",
                        VocalPolishPreset.POP_KTV to "流行 KTV",
                        VocalPolishPreset.STUDIO to "录音棚",
                        VocalPolishPreset.WARM_FOLK to "温暖民谣",
                        VocalPolishPreset.LIGHT_ELECTRO to "轻电音",
                    ).forEach { (preset, label) ->
                        StudioPresetChip(
                            label = label,
                            selected = polishCfg.enabled && polishCfg.preset == preset,
                            onClick = { onSelectPolishPreset(preset) },
                        )
                    }
                }

                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.65f))

                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .clickable { showPolishDrawer = !showPolishDrawer }
                        .padding(vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "细节微调与音符精修",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        fontWeight = FontWeight.Medium,
                    )
                    Icon(
                        imageVector = if (showPolishDrawer) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(18.dp),
                    )
                }

                if (showPolishDrawer) {
                    StudioLabeledSlider(
                        title = "修音强度",
                        valueText = "${(polishCfg.pitchAmount * 100f).roundToInt()}%",
                        value = polishCfg.pitchAmount,
                        range = 0f..1f,
                        tint = SingeeColors.VocalAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(pitchAmount = v) } },
                    )
                    StudioLabeledSlider(
                        title = "过渡速度",
                        valueText = "${(polishCfg.pitchSpeed * 100f).roundToInt()}%",
                        value = polishCfg.pitchSpeed,
                        range = 0f..1f,
                        tint = SingeeColors.VocalAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(pitchSpeed = v) } },
                    )
                    StudioLabeledSlider(
                        title = "高音支撑",
                        valueText = "${(polishCfg.highNoteSupport * 100f).roundToInt()}%",
                        value = polishCfg.highNoteSupport,
                        range = 0f..1f,
                        tint = SingeeColors.VocalAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(highNoteSupport = v) } },
                    )
                    StudioLabeledSlider(
                        title = "房间除闷",
                        valueText = "${(polishCfg.roomClarity * 100f).roundToInt()}%",
                        value = polishCfg.roomClarity,
                        range = 0f..1f,
                        tint = SingeeColors.BgmAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(roomClarity = v) } },
                    )
                    StudioLabeledSlider(
                        title = "高频通透",
                        valueText = "${(polishCfg.clarity * 100f).roundToInt()}%",
                        value = polishCfg.clarity,
                        range = 0f..1f,
                        tint = SingeeColors.BgmAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(clarity = v) } },
                    )
                    StudioLabeledSlider(
                        title = "空间混响",
                        valueText = "${(polishCfg.reverb * 100f).roundToInt()}%",
                        value = polishCfg.reverb,
                        range = 0f..1f,
                        tint = SingeeColors.BgmAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(reverb = v) } },
                    )
                    StudioLabeledSlider(
                        title = "伴奏融合度",
                        valueText = "${(polishCfg.mixGlue * 100f).roundToInt()}%",
                        value = polishCfg.mixGlue,
                        range = 0f..1f,
                        tint = SingeeColors.BgmAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(mixGlue = v) } },
                    )

                    FilledTonalButton(
                        onClick = {
                            onEnsureNotesAnalyzed()
                            showNoteSheet = true
                        },
                        shape = CircleShape,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Icon(Icons.Rounded.Tune, contentDescription = null, modifier = Modifier.size(17.dp))
                        Spacer(modifier = Modifier.width(6.dp))
                        Text("手动音符微调…")
                    }
                }
            }
        }

        // 4. Mix & Alignment Card (auto-saves silently on slider release)
        StudioSurfaceCard(cornerRadius = 18.dp, contentPadding = PaddingValues(14.dp)) {
            Text(
                text = "混音与对齐",
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
            )

            StudioLabeledSlider(
                title = "人声音量",
                valueText = SingeeViewModel.formatSignedDb(state.mixVocalGainDb),
                value = state.mixVocalGainDb.toFloat(),
                range = -24f..18f,
                tint = SingeeColors.VocalAccent,
                onValueChange = { onChangeVocalGainDb(it.toDouble()) },
                onValueChangeFinished = { onCommitMixSilently(false) },
            )

            if (selected.hasBgm) {
                StudioLabeledSlider(
                    title = "伴奏音量",
                    valueText = SingeeViewModel.formatSignedDb(state.mixBgmGainDb),
                    value = state.mixBgmGainDb.toFloat(),
                    range = -24f..18f,
                    tint = SingeeColors.BgmAccent,
                    onValueChange = { onChangeBgmGainDb(it.toDouble()) },
                    onValueChangeFinished = { onCommitMixSilently(false) },
                )

                if (selected.hasBgmInstrumental) {
                    StudioLabeledSlider(
                        title = "原唱保留",
                        valueText = if (state.mixOriginalVocalMix <= 0.005) {
                            "纯伴奏"
                        } else {
                            "${(state.mixOriginalVocalMix * 100.0).roundToInt()}%"
                        },
                        value = state.mixOriginalVocalMix.toFloat(),
                        range = 0f..1f,
                        tint = SingeeColors.BgmAccent,
                        onValueChange = { onChangeOriginalVocalMix(it.toDouble()) },
                        onValueChangeFinished = { onCommitMixSilently(false) },
                    )
                }

                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.65f))

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "人声对齐",
                        style = MaterialTheme.typography.bodySmall,
                        fontWeight = FontWeight.Medium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        AlignNudgePill("-10 ms") {
                            onChangeAlignmentOffsetMs(state.mixAlignmentOffsetMs - 10.0)
                            onCommitMixSilently(true)
                        }
                        AlignNudgePill("归零") {
                            onChangeAlignmentOffsetMs(0.0)
                            onCommitMixSilently(true)
                        }
                        AlignNudgePill("+10 ms") {
                            onChangeAlignmentOffsetMs(state.mixAlignmentOffsetMs + 10.0)
                            onCommitMixSilently(true)
                        }
                    }
                }
                StudioLabeledSlider(
                    title = "精细偏移",
                    valueText = SingeeViewModel.formatSignedMs(state.mixAlignmentOffsetMs),
                    value = state.mixAlignmentOffsetMs.toFloat(),
                    range = -600f..600f,
                    tint = SingeeColors.VocalAccent,
                    onValueChange = { onChangeAlignmentOffsetMs(it.toDouble()) },
                    onValueChangeFinished = { onCommitMixSilently(true) },
                )
            }
        }

        // Compact last-export chip (if user exported during this session)
        val exportPath = state.lastExportPath
        val exportSummary = state.lastExportSummary
        if (exportPath != null && exportSummary != null) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(SingeeColors.OkGreen.copy(alpha = 0.10f))
                    .clickable { onShareExport(exportPath) }
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = exportSummary,
                    style = MaterialTheme.typography.labelMedium,
                    color = SingeeColors.OkGreen,
                    fontWeight = FontWeight.SemiBold,
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Share,
                        contentDescription = null,
                        tint = SingeeColors.OkGreen,
                        modifier = Modifier.size(16.dp),
                    )
                    Text(
                        text = "分享",
                        style = MaterialTheme.typography.labelMedium,
                        color = SingeeColors.OkGreen,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }

        Spacer(modifier = Modifier.height(16.dp))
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
private fun TrackMiniToggle(
    label: String,
    soloActive: Boolean,
    mutedActive: Boolean,
    accent: Color,
    onSolo: () -> Unit,
    onMute: () -> Unit,
) {
    Row(
        modifier = Modifier
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .padding(horizontal = 6.dp, vertical = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp),
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        MiniSMButton("S", soloActive, accent, onSolo)
        MiniSMButton("M", mutedActive, SingeeColors.WarnAmber, onMute)
    }
}

@Composable
private fun MiniSMButton(
    text: String,
    active: Boolean,
    activeColor: Color,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .size(22.dp)
            .clip(CircleShape)
            .background(if (active) activeColor else Color.Transparent)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp),
            fontWeight = FontWeight.Bold,
            color = if (active) Color.White else MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun AlignNudgePill(
    label: String,
    onClick: () -> Unit,
) {
    Text(
        text = label,
        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace, fontSize = 11.sp),
        fontWeight = FontWeight.Medium,
        color = MaterialTheme.colorScheme.onSurface,
        modifier = Modifier
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .clickable(onClick = onClick)
            .padding(horizontal = 9.dp, vertical = 4.dp),
    )
}
