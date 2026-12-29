// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.annotation.StringRes
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.singee.android.R
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Resolves a localized string resource from the current Compose `LocalContext` (provided by
 * `SingeeI18n`), safely stringifying all format arguments to match `%1$s`, `%2$s`, ...
 */
@Composable
fun singeeString(@StringRes id: Int, vararg args: Any): String {
    val ctx = LocalContext.current
    return if (args.isEmpty()) {
        ctx.getString(id)
    } else {
        val stringArgs = Array<Any>(args.size) { idx -> args[idx].toString() }
        ctx.getString(id, *stringArgs)
    }
}

@Composable
fun StudioSurfaceCard(
    modifier: Modifier = Modifier,
    cornerRadius: Dp = 18.dp,
    contentPadding: PaddingValues = PaddingValues(14.dp),
    content: @Composable ColumnScope.() -> Unit,
) {
    val shape = RoundedCornerShape(cornerRadius)
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(MaterialTheme.colorScheme.surface)
            .border(
                width = 1.dp,
                color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.85f),
                shape = shape,
            )
            .padding(contentPadding),
        verticalArrangement = Arrangement.spacedBy(10.dp),
        content = content,
    )
}

@Composable
fun <T> StudioSegmentedControl(
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        options.forEach { (value, label) ->
            val isSelected = value == selected
            Box(
                modifier = Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(9.dp))
                    .background(if (isSelected) MaterialTheme.colorScheme.surface else Color.Transparent)
                    .then(
                        if (isSelected) {
                            Modifier.border(
                                width = 0.75.dp,
                                color = MaterialTheme.colorScheme.outlineVariant,
                                shape = RoundedCornerShape(9.dp),
                            )
                        } else {
                            Modifier
                        },
                    )
                    .clickable { onSelect(value) }
                    .padding(vertical = 7.dp, horizontal = 4.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                    color = if (isSelected) {
                        MaterialTheme.colorScheme.onSurface
                    } else {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    },
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
fun StudioPresetChip(
    label: String,
    selected: Boolean,
    enabled: Boolean = true,
    accent: Color = SingeeColors.VocalAccent,
    onClick: () -> Unit,
) {
    val bg = when {
        selected -> accent
        else -> MaterialTheme.colorScheme.surfaceVariant
    }
    val fg = when {
        selected -> Color.White
        enabled -> MaterialTheme.colorScheme.onSurface
        else -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f)
    }
    Box(
        modifier = Modifier
            .clip(RoundedCornerShape(999.dp))
            .background(if (enabled) bg else bg.copy(alpha = 0.55f))
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 7.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
            color = fg,
            maxLines = 1,
        )
    }
}

@Composable
fun StudioStatusPill(
    text: String,
    tint: Color,
    modifier: Modifier = Modifier,
) {
    Text(
        text = text,
        style = MaterialTheme.typography.labelSmall.copy(fontSize = 11.sp),
        color = tint,
        fontWeight = FontWeight.SemiBold,
        maxLines = 1,
        modifier = modifier
            .clip(RoundedCornerShape(999.dp))
            .background(tint.copy(alpha = 0.13f))
            .padding(horizontal = 8.dp, vertical = 3.dp),
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun StudioLabeledSlider(
    title: String,
    valueText: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    tint: Color,
    onValueChange: (Float) -> Unit,
    onValueChangeFinished: (() -> Unit)? = null,
) {
    val clamped = value.coerceIn(range.start, range.endInclusive)
    val span = (range.endInclusive - range.start).coerceAtLeast(1e-6f)
    val fraction = ((clamped - range.start) / span).coerceIn(0f, 1f)
    val trackBg = MaterialTheme.colorScheme.surfaceVariant
    val interactionSource = remember { MutableInteractionSource() }

    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodySmall,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Text(
                text = valueText,
                style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
            )
        }
        Slider(
            value = clamped,
            onValueChange = onValueChange,
            onValueChangeFinished = onValueChangeFinished,
            valueRange = range,
            interactionSource = interactionSource,
            colors = SliderDefaults.colors(
                thumbColor = tint,
                activeTrackColor = tint,
                inactiveTrackColor = trackBg,
            ),
            thumb = {
                Box(
                    modifier = Modifier
                        .size(18.dp)
                        .shadow(2.dp, CircleShape, clip = false)
                        .clip(CircleShape)
                        .background(Color.White)
                        .border(2.dp, tint, CircleShape),
                )
            },
            track = {
                Canvas(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(4.dp),
                ) {
                    val r = CornerRadius(size.height * 0.5f, size.height * 0.5f)
                    drawRoundRect(
                        color = trackBg,
                        topLeft = Offset.Zero,
                        size = size,
                        cornerRadius = r,
                    )
                    if (fraction > 0f) {
                        drawRoundRect(
                            color = tint,
                            topLeft = Offset.Zero,
                            size = Size(size.width * fraction, size.height),
                            cornerRadius = r,
                        )
                    }
                }
            },
            modifier = Modifier.height(28.dp),
        )
    }
}

/**
 * Interactive dual-track waveform timeline matching the iOS Touch Studio aesthetic.
 * Supports both tap-to-seek and horizontal drag scrubbing.
 */
@Composable
fun DualTrackWaveformTimeline(
    vocalPeaks: List<Float>,
    bgmPeaks: List<Float>,
    hasBgm: Boolean,
    currentTimeSec: Double,
    durationSec: Double,
    alignmentOffsetMs: Double,
    vocalMuted: Boolean,
    bgmMuted: Boolean,
    isComparingDry: Boolean,
    onScrub: (Double) -> Unit,
    onScrubFinished: (Double) -> Unit,
    modifier: Modifier = Modifier,
    trimStartSec: Double = 0.0,
    trimEndSec: Double? = null,
    isTrimEditing: Boolean = false,
    onChangeTrim: ((Double, Double) -> Unit)? = null,
    onCommitTrim: ((Double, Double) -> Unit)? = null,
) {
    val safeDuration = durationSec.coerceAtLeast(0.1)
    val minTrimSpan = minOf(0.25, safeDuration)
    val effectiveTrimStart = trimStartSec.coerceIn(0.0, (safeDuration - minTrimSpan).coerceAtLeast(0.0))
    val effectiveTrimEnd = (trimEndSec ?: safeDuration).coerceIn(minOf(safeDuration, effectiveTrimStart + minTrimSpan), safeDuration)
    val hasVisualTrim = isTrimEditing || effectiveTrimStart > 0.05 || effectiveTrimEnd < safeDuration - 0.05
    val trimStartFrac = (effectiveTrimStart / safeDuration).toFloat().coerceIn(0f, 1f)
    val trimEndFrac = (effectiveTrimEnd / safeDuration).toFloat().coerceIn(0f, 1f)

    val latestOnScrub by rememberUpdatedState(onScrub)
    val latestOnScrubFinished by rememberUpdatedState(onScrubFinished)
    val latestOnChangeTrim by rememberUpdatedState(onChangeTrim)
    val latestOnCommitTrim by rememberUpdatedState(onCommitTrim)
    val latestIsTrimEditing by rememberUpdatedState(isTrimEditing)
    val latestTrimStart by rememberUpdatedState(effectiveTrimStart)
    val latestTrimEnd by rememberUpdatedState(effectiveTrimEnd)

    val playFraction = (currentTimeSec / safeDuration).toFloat().coerceIn(0f, 1f)
    val offsetFraction = ((alignmentOffsetMs / 1000.0) / safeDuration).toFloat().coerceIn(-0.45f, 0.45f)
    val vocalActiveColor = if (isComparingDry) SingeeColors.WarnAmber else SingeeColors.VocalAccent
    val bgColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f)
    val dividerColor = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.8f)

    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(if (hasBgm) 104.dp else 72.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(bgColor)
            .pointerInput(safeDuration) {
                detectTapGestures { offset ->
                    val frac = (offset.x / max(size.width.toFloat(), 1f)).coerceIn(0f, 1f)
                    val t = frac * safeDuration
                    latestOnScrub(t)
                    latestOnScrubFinished(t)
                }
            }
            .pointerInput(safeDuration) {
                var dragMode = 0 // 0=scrub, 1=trimStart, 2=trimEnd
                var lastDragTimeSec = 0.0
                var lastStartSec = 0.0
                var lastEndSec = safeDuration
                detectHorizontalDragGestures(
                    onDragStart = { offset ->
                        val w = max(size.width.toFloat(), 1f)
                        val curStartX = (latestTrimStart / safeDuration).toFloat() * w
                        val curEndX = (latestTrimEnd / safeDuration).toFloat() * w
                        val handleHitPx = 30.dp.toPx()
                        lastStartSec = latestTrimStart
                        lastEndSec = latestTrimEnd
                        dragMode = if (latestIsTrimEditing && (latestOnChangeTrim != null || latestOnCommitTrim != null)) {
                            val dStart = kotlin.math.abs(offset.x - curStartX)
                            val dEnd = kotlin.math.abs(offset.x - curEndX)
                            when {
                                dStart <= handleHitPx && dStart <= dEnd -> 1
                                dEnd <= handleHitPx -> 2
                                else -> 0
                            }
                        } else {
                            0
                        }
                        val frac = (offset.x / w).coerceIn(0f, 1f)
                        val t = (frac * safeDuration).coerceIn(0.0, safeDuration)
                        when (dragMode) {
                            1 -> {
                                lastStartSec = t.coerceIn(0.0, (lastEndSec - minTrimSpan).coerceAtLeast(0.0))
                                latestOnChangeTrim?.invoke(lastStartSec, lastEndSec)
                            }
                            2 -> {
                                lastEndSec = t.coerceIn(minOf(safeDuration, lastStartSec + minTrimSpan), safeDuration)
                                latestOnChangeTrim?.invoke(lastStartSec, lastEndSec)
                            }
                            else -> {
                                lastDragTimeSec = t
                                latestOnScrub(lastDragTimeSec)
                            }
                        }
                    },
                    onDragEnd = {
                        when (dragMode) {
                            1, 2 -> latestOnCommitTrim?.invoke(lastStartSec, lastEndSec)
                            else -> latestOnScrubFinished(lastDragTimeSec.coerceIn(0.0, safeDuration))
                        }
                    },
                    onDragCancel = {
                        when (dragMode) {
                            1, 2 -> latestOnCommitTrim?.invoke(lastStartSec, lastEndSec)
                            else -> latestOnScrubFinished(lastDragTimeSec.coerceIn(0.0, safeDuration))
                        }
                    },
                    onHorizontalDrag = { change, _ ->
                        change.consume()
                        val w = max(size.width.toFloat(), 1f)
                        val frac = (change.position.x / w).coerceIn(0f, 1f)
                        val t = (frac * safeDuration).coerceIn(0.0, safeDuration)
                        when (dragMode) {
                            1 -> {
                                lastStartSec = t.coerceIn(0.0, (lastEndSec - minTrimSpan).coerceAtLeast(0.0))
                                latestOnChangeTrim?.invoke(lastStartSec, lastEndSec)
                            }
                            2 -> {
                                lastEndSec = t.coerceIn(minOf(safeDuration, lastStartSec + minTrimSpan), safeDuration)
                                latestOnChangeTrim?.invoke(lastStartSec, lastEndSec)
                            }
                            else -> {
                                lastDragTimeSec = t
                                latestOnScrub(lastDragTimeSec)
                            }
                        }
                    },
                )
            },
    ) {
        Canvas(
            modifier = Modifier
                .fillMaxWidth()
                .height(if (hasBgm) 104.dp else 72.dp)
                .padding(horizontal = 8.dp, vertical = 10.dp),
        ) {
            val width = size.width
            val height = size.height
            val playX = width * playFraction

            // Subtle lane divider for dual-track layout
            if (hasBgm) {
                drawLine(
                    color = dividerColor,
                    start = Offset(0f, height * 0.5f),
                    end = Offset(width, height * 0.5f),
                    strokeWidth = 1f,
                )
            }

            // Upper vocal lane
            val vCenterY = if (hasBgm) height * 0.25f else height * 0.5f
            val vMaxHalf = if (hasBgm) height * 0.20f else height * 0.38f
            val vCount = max(vocalPeaks.size, 1)
            val vSlot = width / vCount.toFloat()
            val vBarW = max(vSlot * 0.56f, 2.2f)
            val shiftPx = width * offsetFraction
            val vAlphaBase = if (vocalMuted) 0.22f else 1f
            for (i in vocalPeaks.indices) {
                val x = i * vSlot + (vSlot - vBarW) * 0.5f + shiftPx
                if (x + vBarW < 0f || x > width) continue
                val amp = vocalPeaks[i].coerceIn(0f, 1f)
                val halfH = max(2f, amp * vMaxHalf)
                val isPlayed = x + vBarW * 0.5f <= playX
                drawRoundRect(
                    color = vocalActiveColor.copy(alpha = (if (isPlayed) 0.95f else 0.42f) * vAlphaBase),
                    topLeft = Offset(x, vCenterY - halfH),
                    size = Size(vBarW, halfH * 2f),
                    cornerRadius = CornerRadius(vBarW * 0.5f, vBarW * 0.5f),
                )
            }

            // Lower accompaniment lane
            if (hasBgm && bgmPeaks.isNotEmpty()) {
                val bCenterY = height * 0.75f
                val bMaxHalf = height * 0.20f
                val bCount = max(bgmPeaks.size, 1)
                val bSlot = width / bCount.toFloat()
                val bBarW = max(bSlot * 0.56f, 2.2f)
                val bAlphaBase = if (bgmMuted) 0.20f else 1f
                for (i in bgmPeaks.indices) {
                    val x = i * bSlot + (bSlot - bBarW) * 0.5f
                    val amp = bgmPeaks[i].coerceIn(0f, 1f)
                    val halfH = max(2f, amp * bMaxHalf)
                    val isPlayed = x + bBarW * 0.5f <= playX
                    drawRoundRect(
                        color = SingeeColors.BgmAccent.copy(alpha = (if (isPlayed) 0.90f else 0.36f) * bAlphaBase),
                        topLeft = Offset(x, bCenterY - halfH),
                        size = Size(bBarW, halfH * 2f),
                        cornerRadius = CornerRadius(bBarW * 0.5f, bBarW * 0.5f),
                    )
                }
            }

            // Non-destructive trim overlay shading + amber handles
            if (hasVisualTrim) {
                val trimStartX = width * trimStartFrac
                val trimEndX = width * trimEndFrac
                val maskColor = Color.Black.copy(alpha = 0.36f)
                if (trimStartX > 1f) {
                    drawRect(
                        color = maskColor,
                        topLeft = Offset(-8f, -10f),
                        size = Size(trimStartX + 8f, height + 20f),
                    )
                }
                if (trimEndX < width - 1f) {
                    drawRect(
                        color = maskColor,
                        topLeft = Offset(trimEndX, -10f),
                        size = Size(width - trimEndX + 8f, height + 20f),
                    )
                }
                val bracketColor = SingeeColors.WarnAmber
                val strokeW = if (isTrimEditing) 4f else 2.2f
                drawLine(
                    color = bracketColor,
                    start = Offset(trimStartX, -8f),
                    end = Offset(trimStartX, height + 8f),
                    strokeWidth = strokeW,
                )
                drawLine(
                    color = bracketColor,
                    start = Offset(trimEndX, -8f),
                    end = Offset(trimEndX, height + 8f),
                    strokeWidth = strokeW,
                )
                if (isTrimEditing) {
                    drawLine(
                        color = bracketColor,
                        start = Offset(trimStartX, -8f),
                        end = Offset(trimEndX, -8f),
                        strokeWidth = 3f,
                    )
                    drawLine(
                        color = bracketColor,
                        start = Offset(trimStartX, height + 8f),
                        end = Offset(trimEndX, height + 8f),
                        strokeWidth = 3f,
                    )
                    val handleW = 14f
                    val handleH = (height * 0.56f).coerceIn(26f, 54f)
                    val handleTop = (height - handleH) * 0.5f
                    drawRoundRect(
                        color = bracketColor,
                        topLeft = Offset((trimStartX - handleW * 0.3f).coerceIn(0f, width - handleW), handleTop),
                        size = Size(handleW, handleH),
                        cornerRadius = CornerRadius(5f, 5f),
                    )
                    drawRoundRect(
                        color = bracketColor,
                        topLeft = Offset((trimEndX - handleW * 0.7f).coerceIn(0f, width - handleW), handleTop),
                        size = Size(handleW, handleH),
                        cornerRadius = CornerRadius(5f, 5f),
                    )
                }
            }

            // Playhead needle with circular top cap
            drawLine(
                color = vocalActiveColor,
                start = Offset(playX, -6f),
                end = Offset(playX, height + 6f),
                strokeWidth = 3f,
            )
            drawCircle(
                color = vocalActiveColor,
                radius = 5.5f,
                center = Offset(playX, -2f),
            )
        }

        // Tiny unobtrusive lane tags positioned clear of playhead at t=0
        Text(
            text = singeeString(if (isComparingDry) R.string.track_dry_short else R.string.track_vocal),
            style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp),
            color = if (vocalMuted) MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f) else vocalActiveColor,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier
                .align(Alignment.TopStart)
                .padding(start = 14.dp, top = 3.dp),
        )
        if (hasBgm) {
            Text(
                text = singeeString(R.string.track_bgm_short),
                style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp),
                color = if (bgmMuted) MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f) else SingeeColors.BgmAccent,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(start = 14.dp, bottom = 3.dp),
            )
        }
    }
}

@Composable
fun FloatingToastBanner(
    message: String?,
    isError: Boolean,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    AnimatedVisibility(
        visible = message != null,
        enter = fadeIn() + slideInVertically { -it / 2 },
        exit = fadeOut() + slideOutVertically { -it / 2 },
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 6.dp),
    ) {
        val text = message.orEmpty()
        val accent = if (isError) SingeeColors.DangerRed else SingeeColors.OkGreen
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .shadow(8.dp, RoundedCornerShape(14.dp), clip = false)
                .clip(RoundedCornerShape(14.dp))
                .background(MaterialTheme.colorScheme.surface)
                .border(
                    width = 1.dp,
                    color = accent.copy(alpha = 0.45f),
                    shape = RoundedCornerShape(14.dp),
                )
                .clickable(onClick = onDismiss)
                .padding(start = 12.dp, end = 6.dp, top = 8.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(
                imageVector = if (isError) Icons.Rounded.ErrorOutline else Icons.Rounded.CheckCircle,
                contentDescription = null,
                tint = accent,
                modifier = Modifier.size(18.dp),
            )
            Text(
                text = text,
                style = MaterialTheme.typography.bodySmall,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f),
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Box(
                modifier = Modifier
                    .size(30.dp)
                    .clip(CircleShape)
                    .clickable(onClick = onDismiss),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = singeeString(R.string.common_dismiss_notice),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(16.dp),
                )
            }
        }
    }
}

internal fun formatPeakLabel(peak: Float): String {
    if (peak <= 0.001f) return "-∞"
    val db = (20.0 * kotlin.math.log10(peak.toDouble())).coerceAtLeast(-60.0)
    return "${db.roundToInt()} dB"
}
