// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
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

    ModalBottomSheet(onDismissRequest = onDismiss) {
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
                Text("手动修音符（非破坏性）", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                Row {
                    TextButton(onClick = onResetAll, enabled = edits.isNotEmpty()) {
                        Text("重置")
                    }
                    TextButton(onClick = onDismiss) {
                        Text("完成")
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
                    CircularProgressIndicator()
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
                        .heightIn(max = 420.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    items(notes, key = { it.noteId.toLong() }) { note ->
                        val edit = editById[note.noteId]
                        val offset = edit?.semitoneOffset ?: 0
                        val mode = edit?.mode ?: note.mode
                        Card(
                            shape = RoundedCornerShape(12.dp),
                            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                        ) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(10.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        text = "${SingeeViewModel.formatDurationMs(note.startMs.toLong())} · ${midiNoteName(note.effectiveTargetMidi)}",
                                        style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                                        fontWeight = FontWeight.SemiBold,
                                    )
                                    val refText = note.referenceMidi?.let { "原唱 ${midiNoteName(it.roundToInt())}" }
                                    Text(
                                        text = refText ?: "实唱 ${midiNoteName(note.medianMidi.roundToInt())}",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }

                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    OutlinedButton(onClick = { onUpdateEdit(note.noteId, offset - 1, mode) }) {
                                        Text("-1")
                                    }
                                    Text(
                                        text = if (offset > 0) "+${offset}st" else "${offset}st",
                                        style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                                    )
                                    OutlinedButton(onClick = { onUpdateEdit(note.noteId, offset + 1, mode) }) {
                                        Text("+1")
                                    }
                                    Spacer(modifier = Modifier.weight(1f))
                                    FilterChip(
                                        selected = mode == NoteEditMode.AUTO,
                                        onClick = { onUpdateEdit(note.noteId, offset, NoteEditMode.AUTO) },
                                        label = { Text("自动") },
                                    )
                                    FilterChip(
                                        selected = mode == NoteEditMode.FLATTEN,
                                        onClick = { onUpdateEdit(note.noteId, offset, NoteEditMode.FLATTEN) },
                                        label = { Text("抹平") },
                                    )
                                    FilterChip(
                                        selected = mode == NoteEditMode.BYPASS,
                                        onClick = { onUpdateEdit(note.noteId, offset, NoteEditMode.BYPASS) },
                                        label = { Text("原声") },
                                    )
                                }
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
