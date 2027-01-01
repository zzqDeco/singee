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
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import dev.singee.android.R
import uniffi.singee_bridge.DetectedVocalNote
import uniffi.singee_bridge.NoteEdit
import uniffi.singee_bridge.NoteEditMode
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NoteTuningSheet(
    notes: List<DetectedVocalNote>,
    edits: List<NoteEdit>,
    isPolishing: Boolean,
    onUpdateEdit: (UInt, Int, NoteEditMode) -> Unit,
    onResetAll: () -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
    ) {
        NoteTuningSheetContent(
            notes = notes,
            edits = edits,
            isPolishing = isPolishing,
            onUpdateEdit = onUpdateEdit,
            onResetAll = onResetAll,
            onDismiss = onDismiss,
        )
    }
}

/**
 * Overflow-proof Material 3 Expressive manual note editor content.
 *
 * Uses a two-tier layout per note card (Row 1: pitch metadata + accessible semitone stepper;
 * Row 2: full-width 3-option mode selector) so German/French/English labels at 1.45x font scale
 * never clip or ellipsize.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun NoteTuningSheetContent(
    notes: List<DetectedVocalNote>,
    edits: List<NoteEdit>,
    isPolishing: Boolean,
    onUpdateEdit: (UInt, Int, NoteEditMode) -> Unit,
    onResetAll: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val editById = edits.associateBy { it.noteId }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalArrangement = Arrangement.spacedBy(4.dp),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = singeeString(R.string.note_tuning_title),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold,
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = onResetAll, enabled = edits.isNotEmpty()) {
                    Text(singeeString(R.string.common_reset))
                }
                TextButton(onClick = onDismiss) {
                    Text(singeeString(R.string.common_done), fontWeight = FontWeight.Bold)
                }
            }
        }

        if (isPolishing && notes.isEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(160.dp),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator(color = MaterialTheme.colorScheme.primary)
            }
        } else if (notes.isEmpty()) {
            StudioSurfaceCard(
                cornerRadius = 22.dp,
                contentPadding = PaddingValues(20.dp),
            ) {
                Text(
                    text = singeeString(R.string.note_tuning_empty),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        } else {
            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 560.dp),
                verticalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                itemsIndexed(notes, key = { _, n -> n.noteId.toLong() }) { index, note ->
                    val edit = editById[note.noteId]
                    val offset = edit?.semitoneOffset ?: 0
                    val mode = edit?.mode ?: note.mode
                    val refText = note.referenceMidi?.let {
                        singeeString(R.string.note_tuning_ref_fmt, midiNoteName(it.roundToInt()))
                    }
                    val sungText = singeeString(
                        R.string.note_tuning_sung_fmt,
                        midiNoteName(note.medianMidi.roundToInt()),
                    )

                    StudioSegmentedCardItem(
                        index = index,
                        count = notes.size,
                        outerRadius = 22.dp,
                        innerRadius = 8.dp,
                        contentPadding = PaddingValues(14.dp),
                    ) {
                        // Row 1: Time + Pitch badges on left, Semitone stepper on right (wraps cleanly if 1.5x)
                        FlowRow(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                            itemVerticalAlignment = Alignment.CenterVertically,
                        ) {
                            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Text(
                                        text = "${SingeeViewModel.formatDurationMs(note.startMs.toLong())}–${SingeeViewModel.formatDurationMs(note.endMs.toLong())}",
                                        style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                    StudioStatusPill(
                                        text = midiNoteName(note.effectiveTargetMidi),
                                        tint = MaterialTheme.colorScheme.primary,
                                    )
                                }
                                Text(
                                    text = refText ?: sungText,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }

                            // Accessible semitone stepper capsule
                            Row(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(MaterialTheme.colorScheme.surfaceContainerHigh)
                                    .padding(horizontal = 4.dp, vertical = 3.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Surface(
                                    onClick = { onUpdateEdit(note.noteId, offset - 1, mode) },
                                    shape = CircleShape,
                                    color = MaterialTheme.colorScheme.surfaceContainerHighest,
                                    modifier = Modifier
                                        .minimumInteractiveComponentSize()
                                        .size(36.dp),
                                ) {
                                    Box(contentAlignment = Alignment.Center) {
                                        Text(
                                            text = "-1",
                                            style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                                            fontWeight = FontWeight.Bold,
                                            color = MaterialTheme.colorScheme.onSurface,
                                        )
                                    }
                                }

                                Text(
                                    text = if (offset > 0) "+${offset}st" else "${offset}st",
                                    style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"),
                                    fontWeight = FontWeight.Bold,
                                    textAlign = TextAlign.Center,
                                    color = if (offset != 0) {
                                        MaterialTheme.colorScheme.primary
                                    } else {
                                        MaterialTheme.colorScheme.onSurface
                                    },
                                    modifier = Modifier.widthIn(min = 44.dp),
                                )

                                Surface(
                                    onClick = { onUpdateEdit(note.noteId, offset + 1, mode) },
                                    shape = CircleShape,
                                    color = MaterialTheme.colorScheme.surfaceContainerHighest,
                                    modifier = Modifier
                                        .minimumInteractiveComponentSize()
                                        .size(36.dp),
                                ) {
                                    Box(contentAlignment = Alignment.Center) {
                                        Text(
                                            text = "+1",
                                            style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                                            fontWeight = FontWeight.Bold,
                                            color = MaterialTheme.colorScheme.onSurface,
                                        )
                                    }
                                }
                            }
                        }

                        // Row 2: Full-width 3-option M3 Expressive mode selector (overflow-proof across all locales)
                        StudioSegmentedControl(
                            options = listOf(
                                NoteEditMode.AUTO to singeeString(R.string.note_mode_auto),
                                NoteEditMode.FLATTEN to singeeString(R.string.note_mode_flatten),
                                NoteEditMode.BYPASS to singeeString(R.string.note_mode_bypass),
                            ),
                            selected = mode,
                            onSelect = { nextMode -> onUpdateEdit(note.noteId, offset, nextMode) },
                            activeContainerColor = MaterialTheme.colorScheme.tertiaryContainer,
                            activeContentColor = MaterialTheme.colorScheme.onTertiaryContainer,
                        )
                    }
                }
            }
        }

        Spacer(modifier = Modifier.height(20.dp))
    }
}

private fun midiNoteName(midi: Int): String {
    val pc = ((midi % 12) + 12) % 12
    val octave = (midi / 12) - 1
    return "${SingeeViewModel.PITCH_CLASS_NAMES[pc]}$octave"
}
