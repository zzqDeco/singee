// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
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
    val editById = edits.associateBy { it.noteId }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = MaterialTheme.colorScheme.surface,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("手动音符微调", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                Row {
                    TextButton(onClick = onResetAll, enabled = edits.isNotEmpty()) {
                        Text("重置")
                    }
                    TextButton(onClick = onDismiss) {
                        Text("完成", fontWeight = FontWeight.SemiBold)
                    }
                }
            }

            if (isPolishing && notes.isEmpty()) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(140.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    CircularProgressIndicator(color = SingeeColors.VocalAccent)
                }
            } else if (notes.isEmpty()) {
                Text(
                    text = "暂未检测到有效音符，请确认人声干轨包含清晰唱段。",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(vertical = 24.dp),
                )
            } else {
                LazyColumn(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 440.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    items(notes, key = { it.noteId.toLong() }) { note ->
                        val edit = editById[note.noteId]
                        val offset = edit?.semitoneOffset ?: 0
                        val mode = edit?.mode ?: note.mode
                        StudioSurfaceCard(
                            cornerRadius = 14.dp,
                            contentPadding = PaddingValues(12.dp),
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Text(
                                        text = SingeeViewModel.formatDurationMs(note.startMs.toLong()),
                                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                    StudioStatusPill(
                                        text = midiNoteName(note.effectiveTargetMidi),
                                        tint = SingeeColors.VocalAccent,
                                    )
                                }

                                val refText = note.referenceMidi?.let { "原唱 ${midiNoteName(it.roundToInt())}" }
                                Text(
                                    text = refText ?: "实唱 ${midiNoteName(note.medianMidi.roundToInt())}",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }

                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                // Compact semitone stepper capsule
                                Row(
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(MaterialTheme.colorScheme.surfaceVariant)
                                        .padding(horizontal = 4.dp, vertical = 3.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        text = "-1",
                                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                        fontWeight = FontWeight.SemiBold,
                                        modifier = Modifier
                                            .clip(CircleShape)
                                            .clickable { onUpdateEdit(note.noteId, offset - 1, mode) }
                                            .padding(horizontal = 8.dp, vertical = 4.dp),
                                    )
                                    Text(
                                        text = if (offset > 0) "+${offset}st" else "${offset}st",
                                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                        fontWeight = FontWeight.Bold,
                                        textAlign = TextAlign.Center,
                                        modifier = Modifier.width(38.dp),
                                    )
                                    Text(
                                        text = "+1",
                                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                        fontWeight = FontWeight.SemiBold,
                                        modifier = Modifier
                                            .clip(CircleShape)
                                            .clickable { onUpdateEdit(note.noteId, offset + 1, mode) }
                                            .padding(horizontal = 8.dp, vertical = 4.dp),
                                    )
                                }

                                StudioSegmentedControl(
                                    options = listOf(
                                        NoteEditMode.AUTO to "自动",
                                        NoteEditMode.FLATTEN to "抹平",
                                        NoteEditMode.BYPASS to "原声",
                                    ),
                                    selected = mode,
                                    onSelect = { nextMode -> onUpdateEdit(note.noteId, offset, nextMode) },
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                    }
                }
            }
            Spacer(modifier = Modifier.height(16.dp))
        }
    }
}

private fun midiNoteName(midi: Int): String {
    val pc = ((midi % 12) + 12) % 12
    val octave = (midi / 12) - 1
    return "${SingeeViewModel.PITCH_CLASS_NAMES[pc]}$octave"
}
