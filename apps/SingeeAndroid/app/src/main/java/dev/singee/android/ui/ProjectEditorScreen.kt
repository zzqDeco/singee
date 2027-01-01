// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoFixHigh
import androidx.compose.material.icons.rounded.ContentCut
import androidx.compose.material.icons.rounded.ExpandMore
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
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.singee.android.R
import uniffi.singee_bridge.MusicalScale
import uniffi.singee_bridge.NoteEditMode
import uniffi.singee_bridge.ProjectSummary
import uniffi.singee_bridge.VocalPolishConfig
import uniffi.singee_bridge.VocalPolishPreset
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Material 3 Expressive Project Editor with a **pinned dual-track waveform & transport stage**
 * anchored above a scrollable studio stack (Smart Optimize, Vocal Polish, Mix & Alignment).
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ProjectEditorScreen(
    state: SingeeUiState,
    selected: ProjectSummary,
    initialTrimMode: Boolean = false,
    initialFineTuneExpanded: Boolean = false,
    onCloseEditor: () -> Unit,
    onTogglePlayback: () -> Unit,
    onSeekPlayback: (Double) -> Unit,
    onUpdateTrimRange: (Double, Double?, Boolean) -> Unit,
    onResetTrimRange: () -> Unit,
    onPreviewTrimRange: () -> Unit,
    onChangeVocalGainDb: (Double) -> Unit,
    onChangeBgmGainDb: (Double) -> Unit,
    onChangeAlignmentOffsetMs: (Double) -> Unit,
    onChangeOriginalVocalMix: (Double) -> Unit,
    onChangeUseCleanVocal: (Boolean) -> Unit,
    onCommitMixSilently: (Boolean) -> Unit,
    onRunOneClickOptimize: () -> Unit,
    onApplyAutoBalance: () -> Unit,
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
    BackHandler(onBack = onCloseEditor)

    var showPolishDrawer by remember(selected.projectId, initialFineTuneExpanded) {
        mutableStateOf(initialFineTuneExpanded)
    }
    var showNoteSheet by remember(selected.projectId) { mutableStateOf(false) }
    var showKeyMenu by remember { mutableStateOf(false) }
    var isTrimMode by remember(selected.projectId, initialTrimMode) {
        mutableStateOf(initialTrimMode)
    }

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
    val hasTrim = state.hasActiveTrim(maxDuration)
    val effectiveTrimEnd = state.effectiveTrimEndSec(maxDuration)

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background),
    ) {
        // =========================================================================
        // 1. PINNED TOP PLAYBACK & TIMELINE STAGE (stays visible while scrolling)
        // =========================================================================
        Surface(
            color = MaterialTheme.colorScheme.surfaceContainerLow,
            shadowElevation = 2.dp,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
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
                    trimStartSec = state.mixTrimStartSec,
                    trimEndSec = state.mixTrimEndSec,
                    isTrimEditing = isTrimMode,
                    onChangeTrim = { s, e -> onUpdateTrimRange(s, e, false) },
                    onCommitTrim = { s, e -> onUpdateTrimRange(s, e, true) },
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

                // Primary Play/Pause + Timecode + Trim / Dry-Compare actions
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    val playCorner by animateDpAsState(
                        targetValue = if (state.playback.isPlaying) 14.dp else 24.dp,
                        animationSpec = SingeeMotion.fastSpatialSpec(),
                        label = "play-corner",
                    )
                    Surface(
                        onClick = onTogglePlayback,
                        shape = RoundedCornerShape(playCorner),
                        color = MaterialTheme.colorScheme.primary,
                        contentColor = MaterialTheme.colorScheme.onPrimary,
                        modifier = Modifier.size(48.dp),
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Icon(
                                imageVector = if (state.playback.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                                contentDescription = singeeString(
                                    if (state.playback.isPlaying) R.string.player_pause_cd else R.string.player_play_cd,
                                ),
                                modifier = Modifier.size(26.dp),
                            )
                        }
                    }

                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(12.dp))
                            .background(MaterialTheme.colorScheme.surfaceContainerHigh)
                            .padding(horizontal = 10.dp, vertical = 6.dp),
                    ) {
                        Text(
                            text = "${SingeeViewModel.formatDurationSec(displayedTime)} / ${SingeeViewModel.formatDurationSec(maxDuration)}",
                            style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                            maxLines = 1,
                        )
                    }

                    if (hasTrim && !isTrimMode) {
                        val clipText = SingeeViewModel.formatDurationSec(
                            (effectiveTrimEnd - state.mixTrimStartSec).coerceAtLeast(0.0),
                        )
                        StudioStatusPill(
                            text = singeeString(R.string.trim_badge_active_fmt, clipText),
                            tint = SingeeColors.TrimAmber,
                        )
                    }

                    Spacer(modifier = Modifier.weight(1f))

                    // Trim toggle pill
                    StageTogglePill(
                        label = singeeString(if (isTrimMode) R.string.trim_done else R.string.trim_button),
                        icon = Icons.Rounded.ContentCut,
                        active = isTrimMode,
                        tinted = hasTrim,
                        accent = SingeeColors.TrimAmber,
                        enabled = maxDuration > 0.25 && !state.isBusyProcessingAi,
                        onClick = { isTrimMode = !isTrimMode },
                    )
                }

                // Track Solo/Mute + Dry-Compare (compact single-row fit in zh/en, wraps safely at 1.45x)
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    TrackSoloMuteCapsule(
                        label = singeeString(R.string.track_vocal),
                        soloActive = state.soloTrack == AndroidSoloTrack.VOCAL,
                        mutedActive = state.mixVocalMuted,
                        accent = MaterialTheme.colorScheme.primary,
                        onSolo = { onToggleSolo(AndroidSoloTrack.VOCAL) },
                        onMute = onToggleVocalMute,
                    )

                    if (selected.hasBgm) {
                        TrackSoloMuteCapsule(
                            label = singeeString(R.string.track_bgm_short),
                            soloActive = state.soloTrack == AndroidSoloTrack.BGM,
                            mutedActive = state.mixBgmMuted,
                            accent = MaterialTheme.colorScheme.secondary,
                            onSolo = { onToggleSolo(AndroidSoloTrack.BGM) },
                            onMute = onToggleBgmMute,
                        )
                    }

                    if (state.polishConfig?.enabled == true && selected.hasPolishedVocal) {
                        StageTogglePill(
                            label = singeeString(
                                if (state.isComparingDryVocal) {
                                    R.string.projects_compare_dry_active
                                } else {
                                    R.string.projects_compare_dry
                                },
                            ),
                            icon = null,
                            active = state.isComparingDryVocal,
                            tinted = true,
                            accent = SingeeColors.TrimAmber,
                            enabled = true,
                            onClick = onToggleDryCompare,
                        )
                    }
                }

                // Animated Trim Action Bar
                AnimatedVisibility(
                    visible = isTrimMode && maxDuration > 0.25,
                    enter = fadeIn() + expandVertically(),
                    exit = fadeOut() + shrinkVertically(),
                ) {
                    val clipDur = (effectiveTrimEnd - state.mixTrimStartSec).coerceAtLeast(0.0)
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(16.dp))
                            .background(MaterialTheme.colorScheme.surfaceContainerHigh)
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        FlowRow(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Text(
                                text = "${singeeString(R.string.trim_start_label)} ${SingeeViewModel.formatDurationSec(state.mixTrimStartSec)} → ${singeeString(R.string.trim_end_label)} ${SingeeViewModel.formatDurationSec(effectiveTrimEnd)}",
                                style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Text(
                                text = "${singeeString(R.string.trim_duration_label)} ${SingeeViewModel.formatDurationSec(clipDur)}",
                                style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                                fontWeight = FontWeight.Bold,
                                color = SingeeColors.TrimAmber,
                            )
                        }
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            TonalUtilityChip(singeeString(R.string.trim_set_start)) {
                                val nextStart = minOf(displayedTime, (effectiveTrimEnd - 0.25).coerceAtLeast(0.0))
                                onUpdateTrimRange(nextStart, state.mixTrimEndSec, true)
                            }
                            TonalUtilityChip(singeeString(R.string.trim_set_end)) {
                                val nextEnd = maxOf(displayedTime, minOf(maxDuration, state.mixTrimStartSec + 0.25))
                                onUpdateTrimRange(state.mixTrimStartSec, nextEnd, true)
                            }
                            TonalUtilityChip(singeeString(R.string.trim_preview)) {
                                onPreviewTrimRange()
                            }
                            if (hasTrim) {
                                TonalUtilityChip(singeeString(R.string.trim_reset)) {
                                    onResetTrimRange()
                                }
                            }
                        }
                    }
                }
            }
        }

        HorizontalDivider(
            thickness = 0.5.dp,
            color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.4f),
        )

        // =========================================================================
        // 2. SCROLLABLE STUDIO CONTROLS BELOW PINNED STAGE
        // =========================================================================
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            // Card 1: Smart AI One-Tap Optimization (Expressive Tertiary Violet Banner)
            val alreadyOptimized = selected.hasBgmInstrumental || selected.hasCleanVocal || selected.hasPolishedVocal
            StudioSurfaceCard(
                cornerRadius = 24.dp,
                containerColor = MaterialTheme.colorScheme.surfaceContainer,
                borderColor = MaterialTheme.colorScheme.tertiary.copy(alpha = 0.24f),
                contentPadding = PaddingValues(16.dp),
            ) {
                if (state.isSeparatingStem || state.isExtractingCleanVocal) {
                    val activeStep = when {
                        state.isSeparatingStem -> 0
                        state.isExtractingCleanVocal -> 1
                        else -> 2
                    }
                    FlowRow(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        listOf(
                            singeeString(R.string.projects_step_1_stem),
                            singeeString(R.string.projects_step_2_denoise),
                            singeeString(R.string.projects_step_3_polish),
                        ).forEachIndexed { idx, stepName ->
                            val tint = when {
                                idx < activeStep -> SingeeColors.OkGreen
                                idx == activeStep -> MaterialTheme.colorScheme.tertiary
                                else -> MaterialTheme.colorScheme.onSurfaceVariant
                            }
                            StudioStatusPill(text = stepName, tint = tint, pulsing = idx == activeStep)
                        }
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            text = state.aiJobStatusText.ifEmpty { singeeString(R.string.projects_ai_processing_default) },
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.weight(1f),
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Surface(
                            onClick = onCancelAiJob,
                            shape = CircleShape,
                            color = MaterialTheme.colorScheme.errorContainer,
                            modifier = Modifier.minimumInteractiveComponentSize(),
                        ) {
                            Text(
                                text = singeeString(R.string.common_cancel),
                                style = MaterialTheme.typography.labelMedium,
                                fontWeight = FontWeight.Bold,
                                color = MaterialTheme.colorScheme.onErrorContainer,
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp),
                            )
                        }
                    }
                    LinearProgressIndicator(
                        progress = { state.aiJobProgress.coerceIn(0f, 1f) },
                        color = MaterialTheme.colorScheme.tertiary,
                        trackColor = MaterialTheme.colorScheme.surfaceContainerHighest,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(6.dp)
                            .clip(CircleShape),
                    )
                } else {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(40.dp)
                                .clip(RoundedCornerShape(13.dp))
                                .background(MaterialTheme.colorScheme.tertiaryContainer),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.AutoFixHigh,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onTertiaryContainer,
                                modifier = Modifier.size(20.dp),
                            )
                        }

                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                text = singeeString(R.string.projects_optimize_title),
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.Bold,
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
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }

                        Button(
                            onClick = onRunOneClickOptimize,
                            enabled = !state.isBusyProcessingAi,
                            shape = CircleShape,
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 9.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = MaterialTheme.colorScheme.tertiary,
                                contentColor = MaterialTheme.colorScheme.onTertiary,
                            ),
                        ) {
                            Text(
                                text = singeeString(
                                    if (alreadyOptimized) R.string.projects_optimize_rerun else R.string.projects_optimize_run,
                                ),
                                style = MaterialTheme.typography.labelLarge,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    }
                }
            }

            // Card 2: Pitch Correction Style, Key Selector, Auto-Centering Preset Strip & Fine-Tuning
            val polishCfg = state.polishConfig
            if (polishCfg != null) {
                val presetOrder = listOf(
                    null,
                    VocalPolishPreset.NATURAL,
                    VocalPolishPreset.POP_KTV,
                    VocalPolishPreset.STUDIO,
                    VocalPolishPreset.WARM_FOLK,
                    VocalPolishPreset.LIGHT_ELECTRO,
                )
                val activePresetIdx = if (!polishCfg.enabled) {
                    0
                } else {
                    presetOrder.indexOf(polishCfg.preset).coerceAtLeast(0)
                }
                val presetListState = rememberLazyListState()
                LaunchedEffect(activePresetIdx) {
                    presetListState.animateScrollToItem((activePresetIdx - 1).coerceAtLeast(0))
                }

                StudioSurfaceCard(cornerRadius = 24.dp, contentPadding = PaddingValues(16.dp)) {
                    // Header row: Title + Cents pill on left, Alignment badge + Key dropdown on right
                    FlowRow(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = singeeString(R.string.projects_polish_title),
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.Bold,
                            )
                            if (state.isPolishing) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(16.dp),
                                    strokeWidth = 2.dp,
                                    color = MaterialTheme.colorScheme.primary,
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

                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            if (selected.hasBgm && abs(state.mixAlignmentOffsetMs) >= 0.5) {
                                StudioStatusPill(
                                    text = SingeeViewModel.formatSignedMs(state.mixAlignmentOffsetMs),
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }

                            Box {
                                val majorLabel = singeeString(R.string.scale_major)
                                val minorLabel = singeeString(R.string.scale_minor)
                                val chromaticShortLabel = singeeString(R.string.scale_chromatic_short)
                                val keyLabel = if (!polishCfg.keyManual) {
                                    val det = state.polishResult
                                    if (det != null) {
                                        val name = SingeeViewModel.PITCH_CLASS_NAMES.getOrElse(
                                            det.detectedKeyRootPitchClass.toInt(),
                                        ) { "C" }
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
                                    val name = SingeeViewModel.PITCH_CLASS_NAMES.getOrElse(
                                        polishCfg.keyRoot?.toInt() ?: 0,
                                    ) { "C" }
                                    val sName = if (polishCfg.scale == MusicalScale.MINOR) minorLabel else majorLabel
                                    singeeString(R.string.projects_key_manual_fmt, name, sName)
                                }

                                Surface(
                                    onClick = { showKeyMenu = true },
                                    shape = CircleShape,
                                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                                    modifier = Modifier.heightIn(min = 36.dp),
                                ) {
                                    Row(
                                        modifier = Modifier.padding(start = 12.dp, end = 8.dp, top = 7.dp, bottom = 7.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                                    ) {
                                        Text(
                                            text = keyLabel,
                                            style = MaterialTheme.typography.labelMedium,
                                            fontWeight = FontWeight.SemiBold,
                                            color = MaterialTheme.colorScheme.onSurface,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        Icon(
                                            imageVector = Icons.Rounded.KeyboardArrowDown,
                                            contentDescription = singeeString(R.string.projects_select_key_cd),
                                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                            modifier = Modifier.size(16.dp),
                                        )
                                    }
                                }

                                DropdownMenu(
                                    expanded = showKeyMenu,
                                    onDismissRequest = { showKeyMenu = false },
                                    shape = RoundedCornerShape(20.dp),
                                    containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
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
                                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f))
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
                    }

                    // Auto-scrolling Expressive shape-morphing Preset Strip
                    LazyRow(
                        state = presetListState,
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        itemsIndexed(presetOrder) { _, preset ->
                            val isSelected = if (preset == null) {
                                !polishCfg.enabled
                            } else {
                                polishCfg.enabled && polishCfg.preset == preset
                            }
                            val label = if (preset == null) {
                                singeeString(R.string.preset_original)
                            } else {
                                singeeString(SingeeViewModel.presetLabelRes(preset))
                            }
                            StudioPresetChip(
                                label = label,
                                selected = isSelected,
                                accent = MaterialTheme.colorScheme.tertiary,
                                selectedContainerColor = MaterialTheme.colorScheme.tertiaryContainer,
                                selectedContentColor = MaterialTheme.colorScheme.onTertiaryContainer,
                                onClick = { onSelectPolishPreset(preset) },
                            )
                        }
                    }

                    // Direct studio actions: Manual Note Tuning + Auto-Balance
                    FlowRow(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        FilledTonalButton(
                            onClick = {
                                onEnsureNotesAnalyzed()
                                showNoteSheet = true
                            },
                            shape = CircleShape,
                            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 9.dp),
                        ) {
                            Icon(Icons.Rounded.Tune, contentDescription = null, modifier = Modifier.size(17.dp))
                            Spacer(modifier = Modifier.width(6.dp))
                            Text(
                                text = singeeString(R.string.projects_manual_note_tuning_cta),
                                style = MaterialTheme.typography.labelLarge,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                            )
                        }

                        if (state.polishResult != null) {
                            TonalUtilityChip(
                                label = singeeString(R.string.editor_menu_auto_balance),
                                onClick = onApplyAutoBalance,
                            )
                        }
                    }

                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f))

                    // Fine-Tuning disclosure header with animated chevron
                    val chevronRotation by animateFloatAsState(
                        targetValue = if (showPolishDrawer) 180f else 0f,
                        animationSpec = SingeeMotion.fastSpatialSpec(),
                        label = "chevron-rot",
                    )
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 44.dp)
                            .clip(RoundedCornerShape(14.dp))
                            .clickable { showPolishDrawer = !showPolishDrawer }
                            .padding(horizontal = 4.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = singeeString(R.string.projects_polish_fine_tune_toggle),
                            style = MaterialTheme.typography.labelLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Icon(
                            imageVector = Icons.Rounded.ExpandMore,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier
                                .size(22.dp)
                                .rotate(chevronRotation),
                        )
                    }

                    AnimatedVisibility(
                        visible = showPolishDrawer,
                        enter = fadeIn() + expandVertically(),
                        exit = fadeOut() + shrinkVertically(),
                    ) {
                        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            StudioLabeledSlider(
                                title = singeeString(R.string.polish_slider_pitch_amount),
                                valueText = "${(polishCfg.pitchAmount * 100f).roundToInt()}%",
                                value = polishCfg.pitchAmount,
                                range = 0f..1f,
                                tint = MaterialTheme.colorScheme.primary,
                                onValueChange = { v -> onUpdatePolishSlider { it.copy(pitchAmount = v) } },
                            )
                            StudioLabeledSlider(
                                title = singeeString(R.string.polish_slider_pitch_speed),
                                valueText = "${(polishCfg.pitchSpeed * 100f).roundToInt()}%",
                                value = polishCfg.pitchSpeed,
                                range = 0f..1f,
                                tint = MaterialTheme.colorScheme.primary,
                                onValueChange = { v -> onUpdatePolishSlider { it.copy(pitchSpeed = v) } },
                            )
                            StudioLabeledSlider(
                                title = singeeString(R.string.polish_slider_high_note_support),
                                valueText = "${(polishCfg.highNoteSupport * 100f).roundToInt()}%",
                                value = polishCfg.highNoteSupport,
                                range = 0f..1f,
                                tint = MaterialTheme.colorScheme.primary,
                                onValueChange = { v -> onUpdatePolishSlider { it.copy(highNoteSupport = v) } },
                            )
                            StudioLabeledSlider(
                                title = singeeString(R.string.polish_slider_room_clarity),
                                valueText = "${(polishCfg.roomClarity * 100f).roundToInt()}%",
                                value = polishCfg.roomClarity,
                                range = 0f..1f,
                                tint = MaterialTheme.colorScheme.secondary,
                                onValueChange = { v -> onUpdatePolishSlider { it.copy(roomClarity = v) } },
                            )
                            StudioLabeledSlider(
                                title = singeeString(R.string.polish_slider_clarity),
                                valueText = "${(polishCfg.clarity * 100f).roundToInt()}%",
                                value = polishCfg.clarity,
                                range = 0f..1f,
                                tint = MaterialTheme.colorScheme.secondary,
                                onValueChange = { v -> onUpdatePolishSlider { it.copy(clarity = v) } },
                            )
                            StudioLabeledSlider(
                                title = singeeString(R.string.polish_slider_reverb),
                                valueText = "${(polishCfg.reverb * 100f).roundToInt()}%",
                                value = polishCfg.reverb,
                                range = 0f..1f,
                                tint = MaterialTheme.colorScheme.secondary,
                                onValueChange = { v -> onUpdatePolishSlider { it.copy(reverb = v) } },
                            )
                            StudioLabeledSlider(
                                title = singeeString(R.string.polish_slider_mix_glue),
                                valueText = "${(polishCfg.mixGlue * 100f).roundToInt()}%",
                                value = polishCfg.mixGlue,
                                range = 0f..1f,
                                tint = MaterialTheme.colorScheme.tertiary,
                                onValueChange = { v -> onUpdatePolishSlider { it.copy(mixGlue = v) } },
                            )
                        }
                    }
                }
            }

            // Card 3: Mix & Alignment Card
            StudioSurfaceCard(cornerRadius = 24.dp, contentPadding = PaddingValues(16.dp)) {
                Text(
                    text = singeeString(R.string.projects_mix_section_title),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold,
                )

                if (selected.hasCleanVocal) {
                    StudioSegmentedControl(
                        options = listOf(
                            true to singeeString(R.string.projects_tag_ai_clean_vocal),
                            false to singeeString(R.string.preset_original),
                        ),
                        selected = state.mixUseCleanVocal,
                        onSelect = onChangeUseCleanVocal,
                    )
                }

                StudioLabeledSlider(
                    title = singeeString(R.string.projects_mix_vocal_volume),
                    valueText = SingeeViewModel.formatSignedDb(state.mixVocalGainDb),
                    value = state.mixVocalGainDb.toFloat(),
                    range = -24f..18f,
                    tint = MaterialTheme.colorScheme.primary,
                    onValueChange = { onChangeVocalGainDb(it.toDouble()) },
                    onValueChangeFinished = { onCommitMixSilently(false) },
                )

                if (selected.hasBgm) {
                    StudioLabeledSlider(
                        title = singeeString(R.string.projects_mix_bgm_volume),
                        valueText = SingeeViewModel.formatSignedDb(state.mixBgmGainDb),
                        value = state.mixBgmGainDb.toFloat(),
                        range = -24f..18f,
                        tint = MaterialTheme.colorScheme.secondary,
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
                            tint = MaterialTheme.colorScheme.secondary,
                            onValueChange = { onChangeOriginalVocalMix(it.toDouble()) },
                            onValueChangeFinished = { onCommitMixSilently(false) },
                        )
                    }

                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f))

                    Text(
                        text = singeeString(R.string.projects_mix_alignment_title),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                    )

                    StudioLabeledSlider(
                        title = singeeString(R.string.projects_mix_fine_offset),
                        valueText = SingeeViewModel.formatSignedMs(state.mixAlignmentOffsetMs),
                        value = state.mixAlignmentOffsetMs.toFloat(),
                        range = -600f..600f,
                        tint = MaterialTheme.colorScheme.primary,
                        onValueChange = { onChangeAlignmentOffsetMs(it.toDouble()) },
                        onValueChangeFinished = { onCommitMixSilently(true) },
                    )

                    // Full-width 3-button accessible 44.dp alignment nudge strip
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        AlignmentNudgeButton(
                            label = "-10 ms",
                            modifier = Modifier.weight(1f),
                        ) {
                            onChangeAlignmentOffsetMs(state.mixAlignmentOffsetMs - 10.0)
                            onCommitMixSilently(true)
                        }
                        AlignmentNudgeButton(
                            label = singeeString(R.string.projects_align_reset),
                            modifier = Modifier.weight(1f),
                        ) {
                            onChangeAlignmentOffsetMs(0.0)
                            onCommitMixSilently(true)
                        }
                        AlignmentNudgeButton(
                            label = "+10 ms",
                            modifier = Modifier.weight(1f),
                        ) {
                            onChangeAlignmentOffsetMs(state.mixAlignmentOffsetMs + 10.0)
                            onCommitMixSilently(true)
                        }
                    }
                }
            }

            // Session export confirmation card
            val exportPath = state.lastExportPath
            val exportSummary = state.lastExportSummary
            if (exportPath != null && exportSummary != null) {
                Surface(
                    onClick = { onShareExport(exportPath) },
                    shape = RoundedCornerShape(20.dp),
                    color = SingeeColors.OkGreen.copy(alpha = 0.14f),
                    border = BorderStroke(0.5.dp, SingeeColors.OkGreen.copy(alpha = 0.35f)),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = exportSummary,
                            style = MaterialTheme.typography.labelLarge,
                            color = SingeeColors.OkGreen,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f).padding(end = 8.dp),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Share,
                                contentDescription = null,
                                tint = SingeeColors.OkGreen,
                                modifier = Modifier.size(17.dp),
                            )
                            Text(
                                text = singeeString(R.string.common_share),
                                style = MaterialTheme.typography.labelLarge,
                                color = SingeeColors.OkGreen,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    }
                }
            }

            Spacer(modifier = Modifier.height(20.dp))
        }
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
private fun StageTogglePill(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector?,
    active: Boolean,
    tinted: Boolean,
    accent: Color,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val containerColor = when {
        active -> accent
        tinted -> accent.copy(alpha = 0.16f)
        else -> MaterialTheme.colorScheme.surfaceContainerHigh
    }
    val contentColor = when {
        active -> Color.White
        tinted -> accent
        else -> MaterialTheme.colorScheme.onSurface
    }
    Surface(
        onClick = onClick,
        enabled = enabled,
        shape = CircleShape,
        color = if (enabled) containerColor else containerColor.copy(alpha = 0.45f),
        modifier = Modifier.heightIn(min = 38.dp),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            if (icon != null) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = if (enabled) contentColor else contentColor.copy(alpha = 0.45f),
                    modifier = Modifier.size(15.dp),
                )
            }
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.Bold,
                color = if (enabled) contentColor else contentColor.copy(alpha = 0.45f),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun TrackSoloMuteCapsule(
    label: String,
    soloActive: Boolean,
    mutedActive: Boolean,
    accent: Color,
    onSolo: () -> Unit,
    onMute: () -> Unit,
) {
    val soloDesc = "$label ${singeeString(R.string.track_solo)}"
    val muteDesc = "$label ${singeeString(R.string.track_mute)}"
    Row(
        modifier = Modifier
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.surfaceContainerHigh)
            .padding(start = 11.dp, end = 4.dp, top = 3.dp, bottom = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
        )
        TrackSMChip(
            text = "S",
            accessibilityLabel = soloDesc,
            active = soloActive,
            activeColor = accent,
            onClick = onSolo,
        )
        TrackSMChip(
            text = "M",
            accessibilityLabel = muteDesc,
            active = mutedActive,
            activeColor = SingeeColors.TrimAmber,
            onClick = onMute,
        )
    }
}

@Composable
private fun TrackSMChip(
    text: String,
    accessibilityLabel: String,
    active: Boolean,
    activeColor: Color,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .size(32.dp)
            .clip(CircleShape)
            .background(if (active) activeColor else MaterialTheme.colorScheme.surfaceContainerHighest)
            .semantics { contentDescription = accessibilityLabel }
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall.copy(fontSize = 11.sp),
            fontWeight = FontWeight.Bold,
            color = if (active) Color.White else MaterialTheme.colorScheme.onSurface,
        )
    }
}

@Composable
private fun TonalUtilityChip(
    label: String,
    onClick: () -> Unit,
) {
    Surface(
        onClick = onClick,
        shape = CircleShape,
        color = MaterialTheme.colorScheme.surfaceContainerHighest,
        modifier = Modifier.heightIn(min = 38.dp),
    ) {
        Box(
            modifier = Modifier.padding(horizontal = 13.dp, vertical = 8.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun AlignmentNudgeButton(
    label: String,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        modifier = modifier.heightIn(min = 44.dp),
    ) {
        Box(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 10.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}
