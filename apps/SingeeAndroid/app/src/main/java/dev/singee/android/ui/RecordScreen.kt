// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.Cast
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.singee.android.R
import uniffi.singee_bridge.AccompanimentMode
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Native Material 3 Expressive studio recording screen for Android 10+.
 *
 * Strictly honors `PlatformCapabilities` (`state.availableModes` only: `SYSTEM_PASSTHROUGH`,
 * `FILE_PLAYBACK`, `EXTERNAL_MIX_VOCAL_ONLY`) and omits live vocal ear-return UI completely
 * (`supportsLiveVocalMonitoring == false`).
 */
@OptIn(
    ExperimentalMaterial3Api::class,
    ExperimentalLayoutApi::class,
)
@Composable
fun RecordScreen(
    state: SingeeUiState,
    onSelectMode: (AccompanimentMode) -> Unit,
    onImportAccompaniment: () -> Unit,
    onChangeBgmPlaybackGain: (Float) -> Unit,
    onToggleLevelPreview: () -> Unit,
    onToggleRecording: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var showBgmVolumeSheet by remember { mutableStateOf(false) }
    var showModeMenu by remember { mutableStateOf(false) }
    val showBgmLane = state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH ||
        state.selectedMode == AccompanimentMode.FILE_PLAYBACK
    val isDefaultMode = state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH
    val recording = state.telemetry.isRecording
    val monitoring = state.telemetry.isMonitoring

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background),
    ) {
        // 1. Overflow-safe Expressive Context Header (status pills + mode selector capsule)
        FlowRow(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalArrangement = Arrangement.spacedBy(8.dp),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    val (badgeText, badgeTint, isPulsing) = when {
                        recording -> Triple(
                            singeeString(R.string.record_badge_recording),
                            SingeeColors.DangerRed,
                            true,
                        )

                        state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH &&
                            state.telemetry.isSystemCaptureAuthorized -> Triple(
                            singeeString(R.string.record_badge_system_ready),
                            SingeeColors.OkGreen,
                            false,
                        )

                        monitoring -> Triple(
                            singeeString(R.string.record_badge_monitoring),
                            MaterialTheme.colorScheme.secondary,
                            true,
                        )

                        else -> Triple(
                            singeeString(R.string.record_badge_idle),
                            MaterialTheme.colorScheme.onSurfaceVariant,
                            false,
                        )
                    }

                    StudioStatusPill(
                        text = badgeText,
                        tint = badgeTint,
                        pulsing = isPulsing,
                    )

                    if (state.telemetry.vocalClipped && (recording || monitoring)) {
                        StudioStatusPill(
                            text = singeeString(R.string.record_badge_clipping),
                            tint = SingeeColors.DangerRed,
                            pulsing = true,
                        )
                    }
                }

                if (state.availableModes.size > 1) {
                    val canSwitchMode = !recording && !state.isLoadingFile
                    val chipContainer = if (isDefaultMode) {
                        MaterialTheme.colorScheme.surfaceContainerHigh
                    } else {
                        MaterialTheme.colorScheme.primaryContainer
                    }
                    val chipContent = if (isDefaultMode) {
                        MaterialTheme.colorScheme.onSurface
                    } else {
                        MaterialTheme.colorScheme.onPrimaryContainer
                    }

                    Box {
                        Surface(
                            shape = CircleShape,
                            color = if (canSwitchMode) chipContainer else chipContainer.copy(alpha = 0.55f),
                            border = BorderStroke(
                                0.5.dp,
                                MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f),
                            ),
                            onClick = { showModeMenu = true },
                            enabled = canSwitchMode,
                        ) {
                            Row(
                                modifier = Modifier
                                    .heightIn(min = 38.dp)
                                    .padding(start = 13.dp, end = 9.dp, top = 7.dp, bottom = 7.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Text(
                                    text = singeeString(SingeeViewModel.modeShortLabelRes(state.selectedMode)),
                                    style = MaterialTheme.typography.labelMedium,
                                    fontWeight = FontWeight.SemiBold,
                                    color = if (canSwitchMode) chipContent else chipContent.copy(alpha = 0.45f),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Icon(
                                    imageVector = Icons.Rounded.KeyboardArrowDown,
                                    contentDescription = singeeString(R.string.record_switch_mode_cd),
                                    tint = if (canSwitchMode) chipContent else chipContent.copy(alpha = 0.45f),
                                    modifier = Modifier.size(16.dp),
                                )
                            }
                        }

                        DropdownMenu(
                            expanded = showModeMenu,
                            onDismissRequest = { showModeMenu = false },
                            shape = RoundedCornerShape(20.dp),
                            containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                        ) {
                            state.availableModes.forEach { mode ->
                                val itemLabel = if (mode == AccompanimentMode.SYSTEM_PASSTHROUGH) {
                                    singeeString(R.string.mode_system_passthrough_default)
                                } else {
                                    singeeString(SingeeViewModel.modeShortLabelRes(mode))
                                }
                                DropdownMenuItem(
                                    text = {
                                        Text(
                                            text = itemLabel,
                                            fontWeight = if (state.selectedMode == mode) FontWeight.Bold else FontWeight.Normal,
                                        )
                                    },
                                    trailingIcon = if (state.selectedMode == mode) {
                                        {
                                            Icon(
                                                imageVector = Icons.Rounded.Check,
                                                contentDescription = null,
                                                tint = MaterialTheme.colorScheme.primary,
                                                modifier = Modifier.size(18.dp),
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

            // 2. Centered Hero Tabular Stopwatch + Dual-Lane Live Waveform Stage
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
            contentAlignment = Alignment.Center,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp, vertical = 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                val stopwatchColor by animateColorAsState(
                    targetValue = if (recording) {
                        MaterialTheme.colorScheme.primary
                    } else {
                        MaterialTheme.colorScheme.onBackground
                    },
                    animationSpec = SingeeMotion.fastEffectsSpec(),
                    label = "stopwatch-color",
                )
                Text(
                    text = if (recording) {
                        SingeeViewModel.formatStopwatch(state.telemetry.recordedVocalFrames)
                    } else {
                        "00:00.0"
                    },
                    style = MaterialTheme.typography.displayLarge.copy(
                        fontFeatureSettings = "tnum",
                    ),
                    color = stopwatchColor,
                    maxLines = 1,
                )
                Text(
                    text = singeeString(
                        when {
                            recording -> R.string.record_status_recording
                            monitoring -> R.string.record_status_monitoring
                            state.selectedMode == AccompanimentMode.EXTERNAL_MIX_VOCAL_ONLY -> R.string.record_hint_vocal_only
                            state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH &&
                                state.telemetry.isSystemCaptureAuthorized -> R.string.record_hint_system_ready
                            else -> R.string.record_status_idle
                        },
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(horizontal = 12.dp),
                )
            }

            // 3. Expressive Dual-Lane Live Waveform Stage Card
            StudioSurfaceCard(
                cornerRadius = 26.dp,
                contentPadding = PaddingValues(14.dp),
            ) {
                // Vocal live lane well
                LiveLaneWell(
                    icon = Icons.Rounded.Mic,
                    label = singeeString(R.string.track_vocal),
                    accent = MaterialTheme.colorScheme.primary,
                    peak = state.telemetry.vocalPeak,
                    history = state.vocalWaveHistory,
                    active = monitoring || recording,
                )

                // Accompaniment live lane well (System Capture or Imported Track)
                if (showBgmLane) {
                    LiveLaneWell(
                        icon = if (state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH) {
                            Icons.Rounded.Cast
                        } else {
                            Icons.Rounded.MusicNote
                        },
                        label = when {
                            state.selectedMode == AccompanimentMode.FILE_PLAYBACK && !state.loadedFileName.isNullOrBlank() ->
                                state.loadedFileName
                            state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH ->
                                singeeString(R.string.record_lane_system_bgm)
                            else ->
                                singeeString(R.string.mode_file_playback)
                        },
                        subtitle = if (state.selectedMode == AccompanimentMode.FILE_PLAYBACK) {
                            when {
                                state.isLoadingFile -> singeeString(R.string.record_file_loading)
                                state.loadedFileDurationSec != null -> SingeeViewModel.formatDurationSec(state.loadedFileDurationSec)
                                else -> singeeString(R.string.record_file_pick_prompt)
                            }
                        } else {
                            null
                        },
                        accent = MaterialTheme.colorScheme.secondary,
                        peak = state.telemetry.bgmPeak,
                        history = state.bgmWaveHistory,
                        active = monitoring || recording || state.telemetry.isSystemCaptureAuthorized,
                        actionLabel = if (state.selectedMode == AccompanimentMode.FILE_PLAYBACK) {
                            singeeString(
                                if (state.loadedFileName == null) R.string.record_file_import else R.string.record_file_replace,
                            )
                        } else {
                            null
                        },
                        actionEnabled = !recording && !state.isLoadingFile,
                        onAction = if (state.selectedMode == AccompanimentMode.FILE_PLAYBACK) {
                            onImportAccompaniment
                        } else {
                            null
                        },
                    )
                }
            }
            }
        }

        // 4. Collinear Thumb-Zone Transport Dock
        // Guarantees all 3 circular buttons share the exact same horizontal center axis across
        // all 7 locales and 1.45x+ font scales by dedicating an 88.dp top button lane above labels.
        Surface(
            color = MaterialTheme.colorScheme.background,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                // Left slot: Mic Level Check
                DockSlotColumn(
                    modifier = Modifier.weight(1f),
                    label = singeeString(
                        if (monitoring) R.string.record_action_monitoring else R.string.record_action_level_check,
                    ),
                    active = monitoring,
                    enabled = !recording && !state.isFinishingRecording,
                    activeLabelColor = MaterialTheme.colorScheme.secondary,
                ) {
                    val containerColor by animateColorAsState(
                        targetValue = if (monitoring) {
                            MaterialTheme.colorScheme.secondaryContainer
                        } else {
                            MaterialTheme.colorScheme.surfaceContainerHigh
                        },
                        animationSpec = SingeeMotion.fastEffectsSpec(),
                        label = "mic-btn-bg",
                    )
                    val cornerRadius by animateDpAsState(
                        targetValue = if (monitoring) 18.dp else 28.dp,
                        animationSpec = SingeeMotion.fastSpatialSpec(),
                        label = "mic-btn-radius",
                    )
                    val enabled = !recording && !state.isFinishingRecording
                    Surface(
                        onClick = onToggleLevelPreview,
                        enabled = enabled,
                        shape = RoundedCornerShape(cornerRadius),
                        color = if (enabled) containerColor else containerColor.copy(alpha = 0.5f),
                        modifier = Modifier.size(56.dp),
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Icon(
                                imageVector = Icons.Rounded.GraphicEq,
                                contentDescription = singeeString(
                                    if (monitoring) R.string.record_action_monitoring else R.string.record_action_level_check,
                                ),
                                tint = when {
                                    !enabled -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.38f)
                                    monitoring -> MaterialTheme.colorScheme.onSecondaryContainer
                                    else -> MaterialTheme.colorScheme.onSurface
                                },
                                modifier = Modifier.size(24.dp),
                            )
                        }
                    }
                }

                // Center slot: Hero Expressive Record / Stop Trigger with live peak reactive halo
                val recEnabled = !state.isFinishingRecording && !state.isLoadingFile
                val innerSize by animateDpAsState(
                    targetValue = if (recording) 32.dp else 64.dp,
                    animationSpec = SingeeMotion.fastSpatialSpec(),
                    label = "rec-inner-size",
                )
                val innerRadius by animateDpAsState(
                    targetValue = if (recording) 10.dp else 32.dp,
                    animationSpec = SingeeMotion.fastSpatialSpec(),
                    label = "rec-inner-radius",
                )
                val haloScale by animateFloatAsState(
                    targetValue = if (recording || monitoring) {
                        1.0f + (state.telemetry.vocalPeak.coerceIn(0f, 1f) * 0.09f)
                    } else {
                        1.0f
                    },
                    animationSpec = SingeeMotion.fastSpatialSpec(),
                    label = "rec-halo-scale",
                )

                Column(
                    modifier = Modifier.weight(1f),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Box(
                        modifier = Modifier.height(88.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        // Outer peak-reactive tonal halo
                        Box(
                            modifier = Modifier
                                .size(86.dp)
                                .scale(haloScale)
                                .clip(CircleShape)
                                .background(
                                    if (recording) {
                                        SingeeColors.DangerRed.copy(alpha = 0.16f)
                                    } else {
                                        MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.55f)
                                    },
                                ),
                        )
                        // Interactive outer ring + morphing inner squircle/circle
                        Box(
                            modifier = Modifier
                                .size(82.dp)
                                .clip(CircleShape)
                                .background(MaterialTheme.colorScheme.surfaceContainer)
                                .border(
                                    width = 3.dp,
                                    color = if (recording) {
                                        SingeeColors.DangerRed.copy(alpha = 0.72f)
                                    } else {
                                        MaterialTheme.colorScheme.primary.copy(alpha = 0.42f)
                                    },
                                    shape = CircleShape,
                                )
                                .clickable(enabled = recEnabled) { onToggleRecording() },
                            contentAlignment = Alignment.Center,
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(innerSize)
                                    .clip(RoundedCornerShape(innerRadius))
                                    .background(
                                        when {
                                            !recEnabled -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.35f)
                                            recording -> SingeeColors.DangerRed
                                            else -> SingeeColors.VocalAccent
                                        },
                                    ),
                            )
                        }
                    }
                }

                // Right slot: BGM Listening Gain (FILE_PLAYBACK only); empty balanced spacer otherwise
                if (state.selectedMode == AccompanimentMode.FILE_PLAYBACK) {
                    DockSlotColumn(
                        modifier = Modifier.weight(1f),
                        label = singeeString(R.string.record_action_bgm_volume),
                        active = false,
                        enabled = true,
                        activeLabelColor = MaterialTheme.colorScheme.secondary,
                    ) {
                        Surface(
                            onClick = { showBgmVolumeSheet = true },
                            shape = CircleShape,
                            color = MaterialTheme.colorScheme.surfaceContainerHigh,
                            modifier = Modifier.size(56.dp),
                        ) {
                            Box(contentAlignment = Alignment.Center) {
                                Icon(
                                    imageVector = Icons.AutoMirrored.Rounded.VolumeUp,
                                    contentDescription = singeeString(R.string.record_action_bgm_volume),
                                    tint = MaterialTheme.colorScheme.secondary,
                                    modifier = Modifier.size(24.dp),
                                )
                            }
                        }
                    }
                } else {
                    Spacer(modifier = Modifier.weight(1f))
                }
            }
        }
    }

    if (showBgmVolumeSheet && state.selectedMode == AccompanimentMode.FILE_PLAYBACK) {
        ModalBottomSheet(
            onDismissRequest = { showBgmVolumeSheet = false },
            shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
            containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp)
                    .padding(bottom = 28.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(
                    text = singeeString(R.string.record_bgm_volume_sheet_title),
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                )
                Text(
                    text = singeeString(R.string.record_bgm_volume_sheet_subtitle),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                StudioLabeledSlider(
                    title = singeeString(R.string.record_action_bgm_volume),
                    valueText = "${(state.bgmPlaybackGain * 100f).roundToInt()}%",
                    value = state.bgmPlaybackGain,
                    range = 0f..1.5f,
                    tint = MaterialTheme.colorScheme.secondary,
                    onValueChange = onChangeBgmPlaybackGain,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LiveLaneWell(
    icon: ImageVector,
    label: String,
    accent: Color,
    peak: Float,
    history: List<Float>,
    active: Boolean,
    subtitle: String? = null,
    actionLabel: String? = null,
    actionEnabled: Boolean = true,
    onAction: (() -> Unit)? = null,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(MaterialTheme.colorScheme.surfaceContainerHigh)
            .padding(horizontal = 12.dp, vertical = 9.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(28.dp)
                    .clip(RoundedCornerShape(9.dp))
                    .background(accent.copy(alpha = 0.16f)),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = accent,
                    modifier = Modifier.size(16.dp),
                )
            }

            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (subtitle != null) {
                    Text(
                        text = subtitle,
                        style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            Box(
                modifier = Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .background(MaterialTheme.colorScheme.surfaceContainerHighest)
                    .padding(horizontal = 8.dp, vertical = 3.dp),
            ) {
                Text(
                    text = if (active) formatPeakLabel(peak) else singeeString(R.string.record_lane_standby),
                    style = MaterialTheme.typography.labelSmall.copy(
                        fontFeatureSettings = "tnum",
                        fontSize = 11.sp,
                    ),
                    fontWeight = FontWeight.SemiBold,
                    color = if (active) accent else MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                )
            }
        }

        val guideColor = accent.copy(alpha = 0.22f)
        Canvas(
            modifier = Modifier
                .fillMaxWidth()
                .height(44.dp),
        ) {
            val midY = size.height * 0.5f
            val maxHalf = size.height * 0.44f
            drawLine(
                color = guideColor,
                start = Offset(0f, midY),
                end = Offset(size.width, midY),
                strokeWidth = 1.5f,
            )
            val count = max(history.size, 1)
            val slotW = size.width / count.toFloat()
            val barW = max(slotW * 0.56f, 2.2f)
            for (i in history.indices) {
                val amp = history[i].coerceIn(0f, 1f)
                if (amp <= 0.008f) continue
                val halfH = max(2.5f, amp * maxHalf)
                val x = i * slotW + (slotW - barW) * 0.5f
                drawRoundRect(
                    color = accent.copy(alpha = 0.90f),
                    topLeft = Offset(x, midY - halfH),
                    size = Size(barW, halfH * 2f),
                    cornerRadius = CornerRadius(barW * 0.5f, barW * 0.5f),
                )
            }
        }

        if (actionLabel != null && onAction != null) {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End,
            ) {
                Surface(
                    onClick = onAction,
                    enabled = actionEnabled,
                    shape = CircleShape,
                    color = accent.copy(alpha = if (actionEnabled) 0.16f else 0.08f),
                    modifier = Modifier.heightIn(min = 36.dp),
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 13.dp, vertical = 7.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Icon(
                            imageVector = if (icon == Icons.Rounded.Cast) Icons.Rounded.Cast else Icons.Rounded.FolderOpen,
                            contentDescription = null,
                            tint = if (actionEnabled) accent else accent.copy(alpha = 0.45f),
                            modifier = Modifier.size(15.dp),
                        )
                        Text(
                            text = actionLabel,
                            style = MaterialTheme.typography.labelMedium,
                            fontWeight = FontWeight.Bold,
                            color = if (actionEnabled) accent else accent.copy(alpha = 0.45f),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun DockSlotColumn(
    label: String,
    active: Boolean,
    enabled: Boolean,
    activeLabelColor: Color,
    modifier: Modifier = Modifier,
    buttonContent: @Composable () -> Unit,
) {
    Column(
        modifier = modifier,
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Box(
            modifier = Modifier.height(88.dp),
            contentAlignment = Alignment.Center,
        ) {
            buttonContent()
        }
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = if (active) FontWeight.Bold else FontWeight.Medium,
            color = when {
                !enabled -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.42f)
                active -> activeLabelColor
                else -> MaterialTheme.colorScheme.onSurfaceVariant
            },
            textAlign = TextAlign.Center,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
