// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.singee.android.R
import uniffi.singee_bridge.MusicalScale
import uniffi.singee_bridge.NoteEditMode
import uniffi.singee_bridge.VocalPolishConfig
import uniffi.singee_bridge.VocalPolishPreset

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ProjectsScreen(
    state: SingeeUiState,
    onGoToRecord: () -> Unit,
    onOpenProject: (String) -> Unit,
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
    onChangeUseCleanVocal: (Boolean) -> Unit = {},
    onCommitMixSilently: (Boolean) -> Unit,
    onRunOneClickOptimize: () -> Unit,
    onApplyAutoBalance: () -> Unit = {},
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
    initialTrimMode: Boolean = false,
    initialFineTuneExpanded: Boolean = false,
) {
    val context = LocalContext.current
    val selected = state.editingProjectId?.let { id ->
        state.projects.firstOrNull { it.projectId == id }
    }

    if (state.projects.isEmpty()) {
        Box(
            modifier = modifier
                .fillMaxSize()
                .background(MaterialTheme.colorScheme.background)
                .padding(horizontal = 24.dp),
            contentAlignment = Alignment.Center,
        ) {
            StudioSurfaceCard(
                cornerRadius = 28.dp,
                contentPadding = PaddingValues(horizontal = 24.dp, vertical = 32.dp),
            ) {
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(72.dp)
                            .clip(RoundedCornerShape(22.dp))
                            .background(MaterialTheme.colorScheme.primaryContainer),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Mic,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onPrimaryContainer,
                            modifier = Modifier.size(34.dp),
                        )
                    }
                    Text(
                        text = singeeString(R.string.projects_empty_title),
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurface,
                        textAlign = TextAlign.Center,
                    )
                    Text(
                        text = singeeString(R.string.projects_empty_subtitle),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                    )
                    Spacer(modifier = Modifier.height(6.dp))
                    Button(
                        onClick = onGoToRecord,
                        shape = CircleShape,
                        contentPadding = PaddingValues(horizontal = 24.dp, vertical = 12.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = MaterialTheme.colorScheme.primary,
                            contentColor = MaterialTheme.colorScheme.onPrimary,
                        ),
                    ) {
                        Text(
                            text = singeeString(R.string.projects_empty_cta),
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }
            }
        }
        return
    }

    if (selected == null) {
        LazyColumn(
            modifier = modifier
                .fillMaxSize()
                .background(MaterialTheme.colorScheme.background),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            itemsIndexed(state.projects, key = { _, p -> p.projectId }) { index, project ->
                val title = SingeeViewModel.displayProjectTitle(project, context)
                val dateShort = SingeeViewModel.formatCreatedAtShort(project.createdAt, project.projectId)
                val duration = SingeeViewModel.formatDurationMs(
                    maxOf(project.vocalDurationMs, project.bgmDurationMs).toLong(),
                )
                val isPolished = project.hasPolishedVocal && project.usePolishedVocal
                val statusTags = buildList<Pair<String, Color>> {
                    if (isPolished) {
                        add(singeeString(R.string.projects_tag_polished) to MaterialTheme.colorScheme.primary)
                    }
                    if (project.hasCleanVocal) {
                        add(singeeString(R.string.projects_tag_clean_vocal) to SingeeColors.OkGreen)
                    }
                    if (project.hasBgmInstrumental) {
                        add(singeeString(R.string.projects_tag_instrumental) to MaterialTheme.colorScheme.secondary)
                    }
                }
                val modeLabel = singeeString(SingeeViewModel.modeShortLabelRes(project.accompanimentMode))
                val metaText = listOf(dateShort, modeLabel).filter { it.isNotEmpty() }.joinToString(" · ")

                StudioSegmentedCardItem(
                    index = index,
                    count = state.projects.size,
                    outerRadius = 24.dp,
                    innerRadius = 8.dp,
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
                    onClick = { onOpenProject(project.projectId) },
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(14.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(48.dp)
                                .clip(RoundedCornerShape(16.dp))
                                .background(
                                    if (isPolished) {
                                        MaterialTheme.colorScheme.primaryContainer
                                    } else {
                                        MaterialTheme.colorScheme.surfaceContainerHigh
                                    },
                                ),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.GraphicEq,
                                contentDescription = null,
                                tint = if (isPolished) {
                                    MaterialTheme.colorScheme.onPrimaryContainer
                                } else {
                                    MaterialTheme.colorScheme.primary
                                },
                                modifier = Modifier.size(22.dp),
                            )
                        }

                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Text(
                                text = title,
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurface,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                text = metaText,
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (statusTags.isNotEmpty()) {
                                FlowRow(
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    verticalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    statusTags.forEach { (tag, tint) ->
                                        StudioStatusPill(text = tag, tint = tint)
                                    }
                                }
                            }
                        }

                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Box(
                                modifier = Modifier
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(MaterialTheme.colorScheme.surfaceContainerHigh)
                                    .padding(horizontal = 8.dp, vertical = 4.dp),
                            ) {
                                Text(
                                    text = duration,
                                    style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                                    color = MaterialTheme.colorScheme.onSurface,
                                    maxLines = 1,
                                )
                            }
                            Icon(
                                imageVector = Icons.Rounded.ChevronRight,
                                contentDescription = singeeString(R.string.projects_open_editor_cd),
                                tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f),
                                modifier = Modifier.size(20.dp),
                            )
                        }
                    }
                }
            }
        }
        return
    }

    ProjectEditorScreen(
        state = state,
        selected = selected,
        initialTrimMode = initialTrimMode,
        initialFineTuneExpanded = initialFineTuneExpanded,
        onCloseEditor = onCloseEditor,
        onTogglePlayback = onTogglePlayback,
        onSeekPlayback = onSeekPlayback,
        onUpdateTrimRange = onUpdateTrimRange,
        onResetTrimRange = onResetTrimRange,
        onPreviewTrimRange = onPreviewTrimRange,
        onChangeVocalGainDb = onChangeVocalGainDb,
        onChangeBgmGainDb = onChangeBgmGainDb,
        onChangeAlignmentOffsetMs = onChangeAlignmentOffsetMs,
        onChangeOriginalVocalMix = onChangeOriginalVocalMix,
        onChangeUseCleanVocal = onChangeUseCleanVocal,
        onCommitMixSilently = onCommitMixSilently,
        onRunOneClickOptimize = onRunOneClickOptimize,
        onApplyAutoBalance = onApplyAutoBalance,
        onCancelAiJob = onCancelAiJob,
        onToggleVocalMute = onToggleVocalMute,
        onToggleBgmMute = onToggleBgmMute,
        onToggleSolo = onToggleSolo,
        onSelectPolishPreset = onSelectPolishPreset,
        onUpdatePolishSlider = onUpdatePolishSlider,
        onUpdatePolishKey = onUpdatePolishKey,
        onToggleDryCompare = onToggleDryCompare,
        onEnsureNotesAnalyzed = onEnsureNotesAnalyzed,
        onUpdateNoteEdit = onUpdateNoteEdit,
        onResetAllNoteEdits = onResetAllNoteEdits,
        onShareExport = onShareExport,
        modifier = modifier,
    )
}
