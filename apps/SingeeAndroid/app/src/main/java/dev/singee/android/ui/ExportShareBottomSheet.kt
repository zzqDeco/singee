// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Album
import androidx.compose.material.icons.rounded.Image
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.singee.android.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ExportShareBottomSheet(
    state: SingeeUiState,
    songTitle: String,
    coverUri: Uri?,
    onPickCoverPhoto: () -> Unit,
    onResetCoverPhoto: () -> Unit,
    onExportAndShareWav: () -> Unit,
    onExportAndShareVinyl: () -> Unit,
    onCancelVinylExport: () -> Unit,
    onShareExistingVideo: (String) -> Unit,
    onDismiss: () -> Unit,
    initialSelectedTab: Int = 0,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = {
            if (state.isExportingVinyl) {
                onCancelVinylExport()
            }
            onDismiss()
        },
        sheetState = sheetState,
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
    ) {
        ExportShareSheetContent(
            state = state,
            songTitle = songTitle,
            coverUri = coverUri,
            onPickCoverPhoto = onPickCoverPhoto,
            onResetCoverPhoto = onResetCoverPhoto,
            onExportAndShareWav = onExportAndShareWav,
            onExportAndShareVinyl = onExportAndShareVinyl,
            onCancelVinylExport = onCancelVinylExport,
            onShareExistingVideo = onShareExistingVideo,
            initialSelectedTab = initialSelectedTab,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ExportShareSheetContent(
    state: SingeeUiState,
    songTitle: String,
    coverUri: Uri?,
    onPickCoverPhoto: () -> Unit,
    onResetCoverPhoto: () -> Unit,
    onExportAndShareWav: () -> Unit,
    onExportAndShareVinyl: () -> Unit,
    onCancelVinylExport: () -> Unit,
    onShareExistingVideo: (String) -> Unit,
    modifier: Modifier = Modifier,
    initialSelectedTab: Int = 0,
) {
    var selectedMode by remember(initialSelectedTab) { mutableStateOf(initialSelectedTab) }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp)
            .padding(bottom = 28.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = singeeString(R.string.export_sheet_title),
            style = MaterialTheme.typography.titleLarge,
            fontWeight = FontWeight.Bold,
            modifier = Modifier.fillMaxWidth(),
        )

        StudioSegmentedControl(
            options = listOf(
                0 to singeeString(R.string.export_tab_audio),
                1 to singeeString(R.string.export_tab_vinyl),
            ),
            selected = selectedMode,
            onSelect = {
                if (!state.isExporting && !state.isExportingVinyl) {
                    selectedMode = it
                }
            },
        )

        if (selectedMode == 0) {
            StudioSurfaceCard(
                cornerRadius = 24.dp,
                contentPadding = PaddingValues(18.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(46.dp)
                            .clip(RoundedCornerShape(14.dp))
                            .background(MaterialTheme.colorScheme.primaryContainer),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.MusicNote,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onPrimaryContainer,
                            modifier = Modifier.size(22.dp),
                        )
                    }
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            text = songTitle,
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = singeeString(R.string.export_tab_audio),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }

                Button(
                    onClick = onExportAndShareWav,
                    enabled = !state.isBusyProcessingAi,
                    shape = CircleShape,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = MaterialTheme.colorScheme.primary,
                        contentColor = MaterialTheme.colorScheme.onPrimary,
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(52.dp),
                ) {
                    if (state.isExporting) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(18.dp),
                            strokeWidth = 2.dp,
                            color = MaterialTheme.colorScheme.onPrimary,
                        )
                        Spacer(modifier = Modifier.width(8.dp))
                    } else {
                        Icon(Icons.Rounded.Share, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(modifier = Modifier.width(8.dp))
                    }
                    Text(
                        text = singeeString(R.string.editor_export_share_cd),
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
        } else {
            AndroidSpinningVinylPreview(
                coverUri = coverUri,
                title = songTitle,
            )

            Text(
                text = singeeString(R.string.vinyl_subtitle),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )

            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                OutlinedButton(
                    onClick = onPickCoverPhoto,
                    enabled = !state.isExportingVinyl,
                    shape = CircleShape,
                ) {
                    Icon(Icons.Rounded.Image, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(
                        text = singeeString(
                            if (coverUri == null) R.string.vinyl_pick_cover else R.string.vinyl_change_cover,
                        ),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                if (coverUri != null) {
                    OutlinedButton(
                        onClick = onResetCoverPhoto,
                        enabled = !state.isExportingVinyl,
                        shape = CircleShape,
                    ) {
                        Text(singeeString(R.string.vinyl_reset_cover))
                    }
                }
            }

            if (state.isExportingVinyl) {
                StudioSurfaceCard(
                    cornerRadius = 20.dp,
                    contentPadding = PaddingValues(14.dp),
                ) {
                    LinearProgressIndicator(
                        progress = { state.vinylExportProgress.coerceIn(0f, 1f) },
                        color = MaterialTheme.colorScheme.primary,
                        trackColor = MaterialTheme.colorScheme.surfaceContainerHighest,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(6.dp)
                            .clip(CircleShape),
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = singeeString(
                                R.string.vinyl_exporting_fmt,
                                (state.vinylExportProgress * 100f).roundToInt(),
                            ),
                            style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Surface(
                            onClick = onCancelVinylExport,
                            shape = CircleShape,
                            color = MaterialTheme.colorScheme.errorContainer,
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
                }
            } else {
                Button(
                    onClick = onExportAndShareVinyl,
                    enabled = !state.isBusyProcessingAi,
                    shape = CircleShape,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = MaterialTheme.colorScheme.primary,
                        contentColor = MaterialTheme.colorScheme.onPrimary,
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(52.dp),
                ) {
                    Icon(Icons.Rounded.Album, contentDescription = null, modifier = Modifier.size(19.dp))
                    Spacer(modifier = Modifier.width(8.dp))
                    Text(
                        text = singeeString(R.string.vinyl_export_share_action),
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.Bold,
                    )
                }

                val existingMp4 = state.lastVinylExportPath
                if (existingMp4 != null) {
                    FilledTonalButton(
                        onClick = { onShareExistingVideo(existingMp4) },
                        shape = CircleShape,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(48.dp),
                    ) {
                        Icon(Icons.Rounded.Share, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(modifier = Modifier.width(6.dp))
                        Text(singeeString(R.string.share_video_chooser_title), fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }
}

@Composable
private fun AndroidSpinningVinylPreview(
    coverUri: Uri?,
    title: String,
) {
    val context = LocalContext.current
    var coverBitmap by remember(coverUri) { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(coverUri) {
        coverBitmap = if (coverUri == null) {
            null
        } else {
            withContext(Dispatchers.IO) {
                runCatching {
                    val src = ImageDecoder.createSource(context.contentResolver, coverUri)
                    ImageDecoder.decodeBitmap(src) { decoder, info, _ ->
                        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                        val side = minOf(info.size.width, info.size.height)
                        if (side > 384) {
                            val scale = 384f / side.toFloat()
                            decoder.setTargetSize(
                                (info.size.width * scale).roundToInt().coerceAtLeast(1),
                                (info.size.height * scale).roundToInt().coerceAtLeast(1),
                            )
                        }
                    }
                }.getOrNull()
            }
        }
    }

    val infinite = rememberInfiniteTransition(label = "vinyl-spin")
    val angle by infinite.animateFloat(
        initialValue = 0f,
        targetValue = 360f,
        animationSpec = infiniteRepeatable(
            animation = tween(durationMillis = 2200, easing = LinearEasing),
            repeatMode = RepeatMode.Restart,
        ),
        label = "vinyl-angle",
    )

    Box(
        modifier = Modifier
            .size(228.dp)
            .clip(RoundedCornerShape(26.dp))
            .background(
                Brush.linearGradient(
                    colors = listOf(Color(0xFF2B1226), Color(0xFF141322), Color(0xFF0A0C15)),
                ),
            )
            .border(1.dp, Color.White.copy(alpha = 0.14f), RoundedCornerShape(26.dp)),
        contentAlignment = Alignment.Center,
    ) {
        // Rotating LP disc
        Box(
            modifier = Modifier
                .padding(bottom = 16.dp)
                .size(152.dp)
                .graphicsLayer { rotationZ = angle },
            contentAlignment = Alignment.Center,
        ) {
            Canvas(modifier = Modifier.fillMaxSize()) {
                val r = size.minDimension * 0.5f
                drawCircle(
                    brush = Brush.radialGradient(
                        colors = listOf(Color(0xFF282932), Color(0xFF121319), Color(0xFF0B0C10), Color(0xFF1E2029)),
                    ),
                    radius = r,
                )
                for (i in 0 until 8) {
                    val gr = r * (0.56f + i * 0.05f)
                    drawCircle(
                        color = Color.White.copy(alpha = if (i % 2 == 0) 0.09f else 0.04f),
                        radius = gr,
                        style = Stroke(width = 1.2f),
                    )
                }
                drawCircle(
                    color = Color.White.copy(alpha = 0.20f),
                    radius = r - 1f,
                    style = Stroke(width = 1.5f),
                )
            }

            // Center album cover art
            Box(
                modifier = Modifier
                    .size(76.dp)
                    .clip(CircleShape)
                    .background(
                        Brush.linearGradient(
                            colors = listOf(SingeeColors.VocalAccent, SingeeColors.AiAccent),
                        ),
                    )
                    .border(1.5.dp, Color.Black.copy(alpha = 0.55f), CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                val bmp = coverBitmap
                if (bmp != null) {
                    Image(
                        bitmap = bmp.asImageBitmap(),
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize(),
                    )
                } else {
                    Icon(
                        imageVector = Icons.Rounded.MusicNote,
                        contentDescription = null,
                        tint = Color.White.copy(alpha = 0.94f),
                        modifier = Modifier.size(30.dp),
                    )
                }
            }

            // Spindle hole
            Box(
                modifier = Modifier
                    .size(12.dp)
                    .clip(CircleShape)
                    .background(Color(0xFF1D1F28))
                    .border(1.dp, Color.White.copy(alpha = 0.35f), CircleShape),
            )
        }

        // Tonearm overlay
        Canvas(modifier = Modifier.fillMaxSize()) {
            val pivot = Offset(size.width * 0.855f, size.height * 0.15f)
            val elbow = Offset(size.width * 0.805f, size.height * 0.425f)
            val head = Offset(size.width * 0.715f, size.height * 0.495f)
            drawLine(Color(0xFFDCE0E8), pivot, elbow, strokeWidth = 4.2f)
            drawLine(Color(0xFFDCE0E8), elbow, head, strokeWidth = 4.2f)
            drawCircle(Color(0xFF34363E), radius = 11f, center = pivot)
            drawCircle(Color(0xFFC3C8D2), radius = 5f, center = pivot)
        }

        if (title.isNotBlank()) {
            Text(
                text = title,
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.SemiBold,
                color = Color.White.copy(alpha = 0.94f),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(horizontal = 16.dp, vertical = 12.dp),
            )
        }
    }
}
