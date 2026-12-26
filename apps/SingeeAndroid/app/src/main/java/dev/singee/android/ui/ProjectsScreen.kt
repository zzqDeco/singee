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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.singee.android.R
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
    val context = LocalContext.current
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
                text = singeeString(R.string.projects_empty_title),
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onBackground,
            )
            Spacer(modifier = Modifier.height(4.dp))
            Text(
                text = singeeString(R.string.projects_empty_subtitle),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(modifier = Modifier.height(18.dp))
            Button(
                onClick = onGoToRecord,
                shape = CircleShape,
                colors = ButtonDefaults.buttonColors(containerColor = SingeeColors.VocalAccent),
            ) {
                Text(singeeString(R.string.projects_empty_cta), fontWeight = FontWeight.SemiBold)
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
                val title = SingeeViewModel.displayProjectTitle(project, context)
                val dateShort = SingeeViewModel.formatCreatedAtShort(project.createdAt, project.projectId)
                val duration = SingeeViewModel.formatDurationMs(maxOf(project.vocalDurationMs, project.bgmDurationMs).toLong())
                val statusTag: Pair<String, Color>? = when {
                    project.hasPolishedVocal && project.usePolishedVocal ->
                        singeeString(R.string.projects_tag_polished) to SingeeColors.VocalAccent
                    project.hasCleanVocal ->
                        singeeString(R.string.projects_tag_clean_vocal) to SingeeColors.OkGreen
                    project.hasBgmInstrumental ->
                        singeeString(R.string.projects_tag_instrumental) to SingeeColors.BgmAccent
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
                                val modeLabel = singeeString(SingeeViewModel.modeShortLabelRes(project.accompanimentMode))
                                val metaText = listOf(dateShort, modeLabel)
                                    .filter { it.isNotEmpty() }
                                    .joinToString(" · ")
                                Text(
                                    text = metaText,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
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
                                contentDescription = singeeString(R.string.projects_open_editor_cd),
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
                        contentDescription = singeeString(
                            if (state.playback.isPlaying) R.string.player_pause_cd else R.string.player_play_cd,
                        ),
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
                    label = singeeString(R.string.track_vocal),
                    soloActive = state.soloTrack == AndroidSoloTrack.VOCAL,
                    mutedActive = state.mixVocalMuted,
                    accent = SingeeColors.VocalAccent,
                    onSolo = { onToggleSolo(AndroidSoloTrack.VOCAL) },
                    onMute = onToggleVocalMute,
                )
                if (selected.hasBgm) {
                    TrackMiniToggle(
                        label = singeeString(R.string.track_bgm_short),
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
                            text = singeeString(
                                if (state.isComparingDryVocal) {
                                    R.string.projects_compare_dry_active
                                } else {
                                    R.string.projects_compare_dry
                                },
                            ),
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
                    listOf(
                        singeeString(R.string.projects_step_1_stem),
                        singeeString(R.string.projects_step_2_denoise),
                        singeeString(R.string.projects_step_3_polish),
                    ).forEachIndexed { idx, stepName ->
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
                        text = state.aiJobStatusText.ifEmpty { singeeString(R.string.projects_ai_processing_default) },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = singeeString(R.string.common_cancel),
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
                            text = singeeString(R.string.projects_optimize_title),
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        val instTag = singeeString(R.string.projects_tag_instrumental)
                        val cleanTag = singeeString(R.string.projects_tag_ai_clean_vocal)
                        val polishedTag = singeeString(R.string.projects_tag_polished)
                        val summaryParts = buildList {
                            if (selected.hasBgmInstrumental) add(instTag)
                            if (selected.hasCleanVocal) add(cleanTag)
                            if (selected.hasPolishedVocal && selected.usePolishedVocal) add(polishedTag)
                        }
                        Text(
                            text = if (summaryParts.isNotEmpty()) {
                                summaryParts.joinToString(" · ")
                            } else {
                                singeeString(R.string.projects_optimize_subtitle_default)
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
                            text = singeeString(
                                if (alreadyOptimized) R.string.projects_optimize_rerun else R.string.projects_optimize_run,
                            ),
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
                            text = singeeString(R.string.projects_polish_title),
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
                        val majorLabel = singeeString(R.string.scale_major)
                        val minorLabel = singeeString(R.string.scale_minor)
                        val chromaticShortLabel = singeeString(R.string.scale_chromatic_short)
                        val keyLabel = if (!polishCfg.keyManual) {
                            val det = state.polishResult
                            if (det != null) {
                                val name = SingeeViewModel.PITCH_CLASS_NAMES.getOrElse(det.detectedKeyRootPitchClass.toInt()) { "C" }
                                val sName = when (det.detectedScale) {
                                    MusicalScale.MAJOR -> majorLabel
                                    MusicalScale.MINOR -> minorLabel
                                    MusicalScale.CHROMATIC -> chromaticShortLabel
                                }
                                singeeString(R.string.projects_key_auto_detected_fmt, name, sName)
                            } else {
                                singeeString(R.string.projects_key_auto)
                            }
                        } else if (polishCfg.scale == MusicalScale.CHROMATIC) {
                            singeeString(R.string.projects_key_chromatic)
                        } else {
                            val name = SingeeViewModel.PITCH_CLASS_NAMES.getOrElse(polishCfg.keyRoot?.toInt() ?: 0) { "C" }
                            val sName = if (polishCfg.scale == MusicalScale.MINOR) minorLabel else majorLabel
                            singeeString(R.string.projects_key_manual_fmt, name, sName)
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
                                contentDescription = singeeString(R.string.projects_select_key_cd),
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
                                text = { Text(singeeString(R.string.projects_key_menu_auto)) },
                                onClick = {
                                    showKeyMenu = false
                                    onUpdatePolishKey(null, MusicalScale.MAJOR, false)
                                },
                            )
                            DropdownMenuItem(
                                text = { Text(singeeString(R.string.projects_key_menu_chromatic)) },
                                onClick = {
                                    showKeyMenu = false
                                    onUpdatePolishKey(null, MusicalScale.CHROMATIC, true)
                                },
                            )
                            HorizontalDivider()
                            SingeeViewModel.PITCH_CLASS_NAMES.forEachIndexed { idx, name ->
                                DropdownMenuItem(
                                    text = { Text(singeeString(R.string.projects_key_manual_fmt, name, majorLabel)) },
                                    onClick = {
                                        showKeyMenu = false
                                        onUpdatePolishKey(idx.toUByte(), MusicalScale.MAJOR, true)
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text(singeeString(R.string.projects_key_manual_fmt, name, minorLabel)) },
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
                        label = singeeString(R.string.preset_original),
                        selected = !polishCfg.enabled,
                        onClick = { onSelectPolishPreset(null) },
                    )
                    listOf(
                        VocalPolishPreset.NATURAL,
                        VocalPolishPreset.POP_KTV,
                        VocalPolishPreset.STUDIO,
                        VocalPolishPreset.WARM_FOLK,
                        VocalPolishPreset.LIGHT_ELECTRO,
                    ).forEach { preset ->
                        StudioPresetChip(
                            label = singeeString(SingeeViewModel.presetLabelRes(preset)),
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
                        text = singeeString(R.string.projects_polish_fine_tune_toggle),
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
                        title = singeeString(R.string.polish_slider_pitch_amount),
                        valueText = "${(polishCfg.pitchAmount * 100f).roundToInt()}%",
                        value = polishCfg.pitchAmount,
                        range = 0f..1f,
                        tint = SingeeColors.VocalAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(pitchAmount = v) } },
                    )
                    StudioLabeledSlider(
                        title = singeeString(R.string.polish_slider_pitch_speed),
                        valueText = "${(polishCfg.pitchSpeed * 100f).roundToInt()}%",
                        value = polishCfg.pitchSpeed,
                        range = 0f..1f,
                        tint = SingeeColors.VocalAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(pitchSpeed = v) } },
                    )
                    StudioLabeledSlider(
                        title = singeeString(R.string.polish_slider_high_note_support),
                        valueText = "${(polishCfg.highNoteSupport * 100f).roundToInt()}%",
                        value = polishCfg.highNoteSupport,
                        range = 0f..1f,
                        tint = SingeeColors.VocalAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(highNoteSupport = v) } },
                    )
                    StudioLabeledSlider(
                        title = singeeString(R.string.polish_slider_room_clarity),
                        valueText = "${(polishCfg.roomClarity * 100f).roundToInt()}%",
                        value = polishCfg.roomClarity,
                        range = 0f..1f,
                        tint = SingeeColors.BgmAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(roomClarity = v) } },
                    )
                    StudioLabeledSlider(
                        title = singeeString(R.string.polish_slider_clarity),
                        valueText = "${(polishCfg.clarity * 100f).roundToInt()}%",
                        value = polishCfg.clarity,
                        range = 0f..1f,
                        tint = SingeeColors.BgmAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(clarity = v) } },
                    )
                    StudioLabeledSlider(
                        title = singeeString(R.string.polish_slider_reverb),
                        valueText = "${(polishCfg.reverb * 100f).roundToInt()}%",
                        value = polishCfg.reverb,
                        range = 0f..1f,
                        tint = SingeeColors.BgmAccent,
                        onValueChange = { v -> onUpdatePolishSlider { it.copy(reverb = v) } },
                    )
                    StudioLabeledSlider(
                        title = singeeString(R.string.polish_slider_mix_glue),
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
                        Text(singeeString(R.string.projects_manual_note_tuning_cta))
                    }
                }
            }
        }

        // 4. Mix & Alignment Card (auto-saves silently on slider release)
        StudioSurfaceCard(cornerRadius = 18.dp, contentPadding = PaddingValues(14.dp)) {
            Text(
                text = singeeString(R.string.projects_mix_section_title),
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
            )

            StudioLabeledSlider(
                title = singeeString(R.string.projects_mix_vocal_volume),
                valueText = SingeeViewModel.formatSignedDb(state.mixVocalGainDb),
                value = state.mixVocalGainDb.toFloat(),
                range = -24f..18f,
                tint = SingeeColors.VocalAccent,
                onValueChange = { onChangeVocalGainDb(it.toDouble()) },
                onValueChangeFinished = { onCommitMixSilently(false) },
            )

            if (selected.hasBgm) {
                StudioLabeledSlider(
                    title = singeeString(R.string.projects_mix_bgm_volume),
                    valueText = SingeeViewModel.formatSignedDb(state.mixBgmGainDb),
                    value = state.mixBgmGainDb.toFloat(),
                    range = -24f..18f,
                    tint = SingeeColors.BgmAccent,
                    onValueChange = { onChangeBgmGainDb(it.toDouble()) },
                    onValueChangeFinished = { onCommitMixSilently(false) },
                )

                if (selected.hasBgmInstrumental) {
                    StudioLabeledSlider(
                        title = singeeString(R.string.projects_mix_original_vocal_keep),
                        valueText = if (state.mixOriginalVocalMix <= 0.005) {
                            singeeString(R.string.projects_mix_pure_instrumental)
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
                        text = singeeString(R.string.projects_mix_alignment_title),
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
                        AlignNudgePill(singeeString(R.string.projects_align_reset)) {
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
                    title = singeeString(R.string.projects_mix_fine_offset),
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
                        text = singeeString(R.string.common_share),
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
    val soloDesc = singeeString(R.string.track_solo)
    val muteDesc = singeeString(R.string.track_mute)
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
        MiniSMButton("S", soloDesc, soloActive, accent, onSolo)
        MiniSMButton("M", muteDesc, mutedActive, SingeeColors.WarnAmber, onMute)
    }
}

@Composable
private fun MiniSMButton(
    text: String,
    accessibilityLabel: String,
    active: Boolean,
    activeColor: Color,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .size(22.dp)
            .clip(CircleShape)
            .background(if (active) activeColor else Color.Transparent)
            .semantics { contentDescription = accessibilityLabel }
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
