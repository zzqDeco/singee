// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.Cast
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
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
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.singee.android.R
import uniffi.singee_bridge.AccompanimentMode
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Airy, centered Touch Studio recording screen for Android 10+.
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
    val isDefaultMode = state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background),
    ) {
        // 1. Minimal top context bar (quality/status pill + compact mode capsule)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val (badgeText, badgeTint) = when {
                    state.telemetry.isRecording -> singeeString(R.string.record_badge_recording) to SingeeColors.DangerRed
                    state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH &&
                        state.telemetry.isSystemCaptureAuthorized -> singeeString(R.string.record_badge_system_ready) to SingeeColors.OkGreen
                    state.telemetry.isMonitoring -> singeeString(R.string.record_badge_monitoring) to SingeeColors.OkGreen
                    else -> singeeString(R.string.record_badge_idle) to MaterialTheme.colorScheme.onSurfaceVariant
                }
                Row(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(MaterialTheme.colorScheme.surface)
                        .border(0.75.dp, MaterialTheme.colorScheme.outlineVariant, CircleShape)
                        .padding(horizontal = 11.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(6.dp)
                            .clip(CircleShape)
                            .background(badgeTint),
                    )
                    Text(
                        text = badgeText,
                        style = MaterialTheme.typography.labelSmall,
                        fontWeight = FontWeight.Medium,
                        color = if (state.telemetry.isRecording) SingeeColors.DangerRed else MaterialTheme.colorScheme.onSurface,
                    )
                }

                if (state.telemetry.vocalClipped && (state.telemetry.isRecording || state.telemetry.isMonitoring)) {
                    StudioStatusPill(text = singeeString(R.string.record_badge_clipping), tint = SingeeColors.DangerRed)
                }
            }

            if (state.availableModes.size > 1) {
                val canSwitchMode = !state.telemetry.isRecording && !state.isLoadingFile
                val chipBg = if (isDefaultMode) {
                    MaterialTheme.colorScheme.surface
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
                            .clip(CircleShape)
                            .background(chipBg)
                            .then(
                                if (isDefaultMode) {
                                    Modifier.border(0.75.dp, MaterialTheme.colorScheme.outlineVariant, CircleShape)
                                } else {
                                    Modifier
                                },
                            )
                            .clickable(enabled = canSwitchMode) { showModeMenu = true }
                            .padding(start = 12.dp, end = 8.dp, top = 6.dp, bottom = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Text(
                            text = singeeString(SingeeViewModel.modeShortLabelRes(state.selectedMode)),
                            style = MaterialTheme.typography.labelSmall,
                            fontWeight = FontWeight.SemiBold,
                            color = if (canSwitchMode) chipFg else chipFg.copy(alpha = 0.45f),
                        )
                        Icon(
                            imageVector = Icons.Rounded.KeyboardArrowDown,
                            contentDescription = singeeString(R.string.record_switch_mode_cd),
                            tint = if (canSwitchMode) chipFg else chipFg.copy(alpha = 0.45f),
                            modifier = Modifier.size(15.dp),
                        )
                    }

                    DropdownMenu(
                        expanded = showModeMenu,
                        onDismissRequest = { showModeMenu = false },
                        containerColor = MaterialTheme.colorScheme.surface,
                    ) {
                        state.availableModes.forEach { mode ->
                            val itemLabel = if (mode == AccompanimentMode.SYSTEM_PASSTHROUGH) {
                                singeeString(R.string.mode_system_passthrough_default)
                            } else {
                                singeeString(SingeeViewModel.modeShortLabelRes(mode))
                            }
                            DropdownMenuItem(
                                text = { Text(itemLabel) },
                                trailingIcon = if (state.selectedMode == mode) {
                                    {
                                        Icon(
                                            imageVector = Icons.Rounded.Check,
                                            contentDescription = null,
                                            tint = SingeeColors.VocalAccent,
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

        // 2. Lightweight contextual mode strip (matches iOS)
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 10.dp),
            contentAlignment = Alignment.Center,
        ) {
            when (state.selectedMode) {
                AccompanimentMode.SYSTEM_PASSTHROUGH -> {
                    val ready = state.telemetry.isSystemCaptureAuthorized
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(6.dp)
                                .clip(CircleShape)
                                .background(
                                    if (ready) SingeeColors.OkGreen else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f),
                                ),
                        )
                        Text(
                            text = singeeString(
                                if (ready) {
                                    R.string.record_hint_system_ready
                                } else {
                                    R.string.record_hint_system_setup
                                },
                            ),
                            style = MaterialTheme.typography.bodySmall,
                            color = if (ready) SingeeColors.OkGreen else MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }

                AccompanimentMode.FILE_PLAYBACK -> {
                    FileStripCard(
                        fileName = state.loadedFileName,
                        durationSec = state.loadedFileDurationSec,
                        isLoading = state.isLoadingFile,
                        recording = state.telemetry.isRecording,
                        onImport = onImportAccompaniment,
                    )
                }

                else -> {
                    Text(
                        text = singeeString(R.string.record_hint_vocal_only),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }

        Spacer(modifier = Modifier.weight(1f))

        // 3. Vertically centered Hero Stopwatch + Live Dual-Lane Waveform Stage
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    text = if (state.telemetry.isRecording) {
                        SingeeViewModel.formatStopwatch(state.telemetry.recordedVocalFrames)
                    } else {
                        "00:00.0"
                    },
                    style = MaterialTheme.typography.displayMedium.copy(
                        fontSize = 48.sp,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.Light,
                        letterSpacing = 1.sp,
                    ),
                    color = if (state.telemetry.isRecording) {
                        SingeeColors.DangerRed
                    } else {
                        MaterialTheme.colorScheme.onBackground
                    },
                )
                Text(
                    text = singeeString(
                        when {
                            state.telemetry.isRecording -> R.string.record_status_recording
                            state.telemetry.isMonitoring -> R.string.record_status_monitoring
                            else -> R.string.record_status_idle
                        },
                    ),
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            StudioSurfaceCard(
                cornerRadius = 20.dp,
                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 14.dp),
            ) {
                LiveLaneSection(
                    label = singeeString(R.string.track_vocal),
                    accent = SingeeColors.VocalAccent,
                    peak = state.telemetry.vocalPeak,
                    history = state.vocalWaveHistory,
                    active = state.telemetry.isMonitoring || state.telemetry.isRecording,
                )

                if (showBgmLane) {
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.7f))
                    LiveLaneSection(
                        label = singeeString(
                            if (state.selectedMode == AccompanimentMode.SYSTEM_PASSTHROUGH) {
                                R.string.record_lane_system_bgm
                            } else {
                                R.string.mode_file_playback
                            },
                        ),
                        accent = SingeeColors.BgmAccent,
                        peak = state.telemetry.bgmPeak,
                        history = state.bgmWaveHistory,
                        active = state.telemetry.isMonitoring || state.telemetry.isRecording || state.telemetry.isSystemCaptureAuthorized,
                    )
                }
            }
        }

        Spacer(modifier = Modifier.weight(1f))

        // 4. Clean bottom thumb-zone transport dock
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 24.dp, vertical = 20.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            DockActionButton(
                icon = Icons.Rounded.GraphicEq,
                label = singeeString(
                    if (state.telemetry.isMonitoring) {
                        R.string.record_action_monitoring
                    } else {
                        R.string.record_action_level_check
                    },
                ),
                active = state.telemetry.isMonitoring,
                accent = SingeeColors.VocalAccent,
                enabled = !state.telemetry.isRecording && !state.isFinishingRecording,
                onClick = onToggleLevelPreview,
            )

            // Hero concentric Record / Stop trigger
            val recording = state.telemetry.isRecording
            val recEnabled = !state.isFinishingRecording && !state.isLoadingFile
            Box(
                modifier = Modifier
                    .size(82.dp)
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.surface)
                    .border(
                        width = 3.dp,
                        color = if (recording) {
                            SingeeColors.DangerRed.copy(alpha = 0.55f)
                        } else {
                            SingeeColors.VocalAccent.copy(alpha = 0.28f)
                        },
                        shape = CircleShape,
                    )
                    .clickable(enabled = recEnabled) { onToggleRecording() },
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    modifier = Modifier
                        .size(if (recording) 28.dp else 60.dp)
                        .shadow(
                            elevation = if (recEnabled) 4.dp else 0.dp,
                            shape = if (recording) RoundedCornerShape(8.dp) else CircleShape,
                            clip = false,
                        )
                        .clip(if (recording) RoundedCornerShape(8.dp) else CircleShape)
                        .background(
                            if (recording) SingeeColors.DangerRed else SingeeColors.VocalAccent,
                        ),
                )
            }

            when (state.selectedMode) {
                AccompanimentMode.FILE_PLAYBACK -> {
                    DockActionButton(
                        icon = Icons.AutoMirrored.Rounded.VolumeUp,
                        label = singeeString(R.string.record_action_bgm_volume),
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
                        label = singeeString(
                            if (active) {
                                R.string.record_action_stop_capture
                            } else {
                                R.string.record_action_start_capture
                            },
                        ),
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
                        label = singeeString(R.string.record_action_library),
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
        ModalBottomSheet(
            onDismissRequest = { showBgmVolumeSheet = false },
            containerColor = MaterialTheme.colorScheme.surface,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(modifier = Modifier.weight(1f).padding(end = 8.dp)) {
                        Text(
                            singeeString(R.string.record_bgm_volume_sheet_title),
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            singeeString(R.string.record_bgm_volume_sheet_subtitle),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Text(
                        "${(state.bgmPlaybackGain * 100f).roundToInt()}%",
                        style = MaterialTheme.typography.labelLarge.copy(fontFamily = FontFamily.Monospace),
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Slider(
                    value = state.bgmPlaybackGain,
                    onValueChange = onChangeBgmPlaybackGain,
                    valueRange = 0f..2f,
                    colors = SliderDefaults.colors(
                        thumbColor = SingeeColors.BgmAccent,
                        activeTrackColor = SingeeColors.BgmAccent,
                        inactiveTrackColor = MaterialTheme.colorScheme.surfaceVariant,
                    ),
                )
                Spacer(modifier = Modifier.height(16.dp))
            }
        }
    }
}

@Composable
private fun LiveLaneSection(
    label: String,
    accent: Color,
    peak: Float,
    history: List<Float>,
    active: Boolean,
) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(accent),
                )
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
            }
            Text(
                text = if (active) formatPeakLabel(peak) else singeeString(R.string.record_lane_standby),
                style = MaterialTheme.typography.labelSmall.copy(
                    fontFamily = FontFamily.Monospace,
                    fontSize = 11.sp,
                ),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }

        val guideColor = accent.copy(alpha = 0.28f)
        Canvas(
            modifier = Modifier
                .fillMaxWidth()
                .height(62.dp),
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
            val barW = max(slotW * 0.54f, 2f)
            for (i in history.indices) {
                val amp = history[i].coerceIn(0f, 1f)
                if (amp <= 0.008f) continue
                val halfH = max(2.5f, amp * maxHalf)
                val x = i * slotW + (slotW - barW) * 0.5f
                drawRoundRect(
                    color = accent.copy(alpha = 0.88f),
                    topLeft = Offset(x, midY - halfH),
                    size = Size(barW, halfH * 2f),
                    cornerRadius = CornerRadius(barW * 0.5f, barW * 0.5f),
                )
            }
        }
    }
}

@Composable
private fun FileStripCard(
    fileName: String?,
    durationSec: Double?,
    isLoading: Boolean,
    recording: Boolean,
    onImport: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(MaterialTheme.colorScheme.surface)
            .border(0.75.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(14.dp))
            .clickable(enabled = !recording && !isLoading, onClick = onImport)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            modifier = Modifier
                .size(30.dp)
                .clip(CircleShape)
                .background(SingeeColors.BgmAccent.copy(alpha = 0.14f)),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = if (fileName == null) Icons.Rounded.FolderOpen else Icons.Rounded.MusicNote,
                contentDescription = null,
                tint = SingeeColors.BgmAccent,
                modifier = Modifier.size(16.dp),
            )
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = when {
                    isLoading -> singeeString(R.string.record_file_loading)
                    fileName != null -> fileName
                    else -> singeeString(R.string.record_file_pick_prompt)
                },
                style = MaterialTheme.typography.bodySmall,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (durationSec != null && fileName != null) {
                Text(
                    text = SingeeViewModel.formatDurationSec(durationSec),
                    style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        Text(
            text = singeeString(if (fileName == null) R.string.record_file_import else R.string.record_file_replace),
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            color = SingeeColors.BgmAccent,
            modifier = Modifier
                .clip(CircleShape)
                .background(SingeeColors.BgmAccent.copy(alpha = 0.12f))
                .padding(horizontal = 10.dp, vertical = 5.dp),
        )
    }
}

@Composable
private fun DockActionButton(
    icon: ImageVector,
    label: String,
    active: Boolean,
    accent: Color,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier
            .width(84.dp)
            .clickable(enabled = enabled, onClick = onClick),
    ) {
        Box(
            modifier = Modifier
                .size(54.dp)
                .clip(CircleShape)
                .background(
                    if (active) accent.copy(alpha = 0.16f) else MaterialTheme.colorScheme.surface,
                )
                .border(
                    width = 1.dp,
                    color = if (active) accent.copy(alpha = 0.5f) else MaterialTheme.colorScheme.outlineVariant,
                    shape = CircleShape,
                ),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = label,
                tint = when {
                    !enabled -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.4f)
                    active -> accent
                    else -> MaterialTheme.colorScheme.onSurface
                },
                modifier = Modifier.size(22.dp),
            )
        }
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium,
            color = when {
                !enabled -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f)
                active -> accent
                else -> MaterialTheme.colorScheme.onSurfaceVariant
            },
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
