// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.annotation.StringRes
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.singee.android.R
import kotlin.math.abs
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

/**
 * Material 3 Expressive tonal container card (`surfaceContainer`, 24.dp corners by default).
 */
@Composable
fun StudioSurfaceCard(
    modifier: Modifier = Modifier,
    cornerRadius: Dp = 24.dp,
    containerColor: Color = MaterialTheme.colorScheme.surfaceContainer,
    borderColor: Color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.34f),
    contentPadding: PaddingValues = PaddingValues(16.dp),
    content: @Composable ColumnScope.() -> Unit,
) {
    val shape = RoundedCornerShape(cornerRadius)
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = shape,
        color = containerColor,
        border = BorderStroke(0.5.dp, borderColor),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(contentPadding),
            verticalArrangement = Arrangement.spacedBy(12.dp),
            content = content,
        )
    }
}

/**
 * Material 3 Expressive segmented grouped list item (24.dp outer corners, 6.dp inner corners).
 */
@Composable
fun StudioSegmentedCardItem(
    index: Int,
    count: Int,
    modifier: Modifier = Modifier,
    outerRadius: Dp = 24.dp,
    innerRadius: Dp = 6.dp,
    containerColor: Color = MaterialTheme.colorScheme.surfaceContainer,
    contentPadding: PaddingValues = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
    onClick: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val shape: Shape = singeeSegmentedItemShape(
        index = index,
        count = count,
        outerRadius = outerRadius,
        innerRadius = innerRadius,
    )
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = shape,
        color = containerColor,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.24f)),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
                .padding(contentPadding),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            content = content,
        )
    }
}

/**
 * Material 3 Expressive multi-segment selector with spring-animated squircle/pill active indicator
 * and accessible 44.dp+ touch height.
 */
@Composable
fun <T> StudioSegmentedControl(
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
    activeContainerColor: Color = MaterialTheme.colorScheme.primaryContainer,
    activeContentColor: Color = MaterialTheme.colorScheme.onPrimaryContainer,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(22.dp))
            .background(MaterialTheme.colorScheme.surfaceContainerHigh)
            .padding(4.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        options.forEach { (value, label) ->
            val isSelected = value == selected
            val cornerRadius by animateDpAsState(
                targetValue = if (isSelected) 16.dp else 20.dp,
                animationSpec = SingeeMotion.fastSpatialSpec(),
                label = "seg-radius",
            )
            val bgColor by animateColorAsState(
                targetValue = if (isSelected) activeContainerColor else Color.Transparent,
                animationSpec = SingeeMotion.fastEffectsSpec(),
                label = "seg-bg",
            )
            val fgColor by animateColorAsState(
                targetValue = if (isSelected) activeContentColor else MaterialTheme.colorScheme.onSurfaceVariant,
                animationSpec = SingeeMotion.fastEffectsSpec(),
                label = "seg-fg",
            )
            Box(
                modifier = Modifier
                    .weight(1f)
                    .heightIn(min = 42.dp)
                    .clip(RoundedCornerShape(cornerRadius))
                    .background(bgColor)
                    .clickable { onSelect(value) }
                    .padding(horizontal = 8.dp, vertical = 9.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Medium,
                    color = fgColor,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

/**
 * Material 3 Expressive shape-morphing preset chip:
 * unselected = capsule (`22.dp`), selected = rounded squircle (`14.dp`) animated via
 * `SingeeMotion.fastSpatialSpec()`.
 */
@Composable
fun StudioPresetChip(
    label: String,
    selected: Boolean,
    enabled: Boolean = true,
    accent: Color = MaterialTheme.colorScheme.primary,
    selectedContainerColor: Color = MaterialTheme.colorScheme.primaryContainer,
    selectedContentColor: Color = MaterialTheme.colorScheme.onPrimaryContainer,
    showCheckWhenSelected: Boolean = true,
    onClick: () -> Unit,
) {
    val cornerRadius by animateDpAsState(
        targetValue = if (selected) 14.dp else 22.dp,
        animationSpec = SingeeMotion.fastSpatialSpec(),
        label = "chip-radius",
    )
    val bgColor by animateColorAsState(
        targetValue = if (selected) selectedContainerColor else MaterialTheme.colorScheme.surfaceContainerHigh,
        animationSpec = SingeeMotion.fastEffectsSpec(),
        label = "chip-bg",
    )
    val fgColor by animateColorAsState(
        targetValue = when {
            !enabled -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.42f)
            selected -> selectedContentColor
            else -> MaterialTheme.colorScheme.onSurface
        },
        animationSpec = SingeeMotion.fastEffectsSpec(),
        label = "chip-fg",
    )
    val shape = RoundedCornerShape(cornerRadius)
    Row(
        modifier = Modifier
            .heightIn(min = 40.dp)
            .clip(shape)
            .background(if (enabled) bgColor else bgColor.copy(alpha = 0.55f))
            .then(
                if (selected) {
                    Modifier.border(1.25.dp, accent.copy(alpha = 0.65f), shape)
                } else {
                    Modifier
                },
            )
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 15.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        if (selected && showCheckWhenSelected) {
            Icon(
                imageVector = Icons.Rounded.Check,
                contentDescription = null,
                tint = fgColor,
                modifier = Modifier.size(15.dp),
            )
        }
        Text(
            text = label,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
            color = fgColor,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
fun StudioStatusPill(
    text: String,
    tint: Color,
    modifier: Modifier = Modifier,
    pulsing: Boolean = false,
) {
    val dotAlpha = if (pulsing) {
        val infinite = rememberInfiniteTransition(label = "pill-pulse")
        infinite.animateFloat(
            initialValue = 0.35f,
            targetValue = 1.0f,
            animationSpec = infiniteRepeatable(
                animation = tween(durationMillis = 750),
                repeatMode = RepeatMode.Reverse,
            ),
            label = "pill-dot-alpha",
        ).value
    } else {
        1f
    }

    Row(
        modifier = modifier
            .clip(CircleShape)
            .background(tint.copy(alpha = 0.14f))
            .padding(horizontal = 10.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        if (pulsing) {
            Box(
                modifier = Modifier
                    .size(7.dp)
                    .clip(CircleShape)
                    .background(tint.copy(alpha = dotAlpha)),
            )
        }
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall.copy(
                fontSize = 11.5.sp,
                fontFeatureSettings = "tnum",
            ),
            color = tint,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/**
 * Material 3 1.4.0 native Expressive Slider with thick capsule track, vertical pill thumb,
 * and tabular-numeral tonal readout badge.
 */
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
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f).padding(end = 8.dp),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Box(
                modifier = Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .background(MaterialTheme.colorScheme.surfaceContainerHigh)
                    .padding(horizontal = 9.dp, vertical = 3.dp),
            ) {
                Text(
                    text = valueText,
                    style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onSurface,
                    maxLines = 1,
                )
            }
        }
        Slider(
            value = clamped,
            onValueChange = onValueChange,
            onValueChangeFinished = onValueChangeFinished,
            valueRange = range,
            colors = SliderDefaults.colors(
                thumbColor = tint,
                activeTrackColor = tint,
                inactiveTrackColor = MaterialTheme.colorScheme.surfaceContainerHighest,
                activeTickColor = Color.Transparent,
                inactiveTickColor = Color.Transparent,
            ),
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

/**
 * Interactive dual-track waveform timeline styled with Material 3 Expressive tonal surfaces.
 * Supports tap-to-seek, horizontal drag scrubbing, and draggable non-destructive trim handles.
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
    val effectiveTrimEnd = (trimEndSec ?: safeDuration).coerceIn(
        minOf(safeDuration, effectiveTrimStart + minTrimSpan),
        safeDuration,
    )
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
    val vocalActiveColor = if (isComparingDry) SingeeColors.TrimAmber else MaterialTheme.colorScheme.primary
    val bgmActiveColor = MaterialTheme.colorScheme.secondary
    val bgColor = MaterialTheme.colorScheme.surfaceContainerHigh
    val dividerColor = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f)
    val timelineHeight = if (hasBgm) 128.dp else 84.dp

    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(timelineHeight)
            .clip(RoundedCornerShape(18.dp))
            .background(bgColor)
            .border(0.5.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.35f), RoundedCornerShape(18.dp))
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
                            val dStart = abs(offset.x - curStartX)
                            val dEnd = abs(offset.x - curEndX)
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
                .height(timelineHeight)
                .padding(horizontal = 10.dp, vertical = 14.dp),
        ) {
            val width = size.width
            val height = size.height
            val playX = width * playFraction

            if (hasBgm) {
                drawLine(
                    color = dividerColor,
                    start = Offset(0f, height * 0.5f),
                    end = Offset(width, height * 0.5f),
                    strokeWidth = 1f,
                )
            }

            // Vocal lane
            val vCenterY = if (hasBgm) height * 0.25f else height * 0.5f
            val vMaxHalf = if (hasBgm) height * 0.19f else height * 0.36f
            val vCount = max(vocalPeaks.size, 1)
            val vSlot = width / vCount.toFloat()
            val vBarW = max(vSlot * 0.56f, 2.4f)
            val shiftPx = width * offsetFraction
            val vAlphaBase = if (vocalMuted) 0.20f else 1f
            for (i in vocalPeaks.indices) {
                val x = i * vSlot + (vSlot - vBarW) * 0.5f + shiftPx
                if (x + vBarW < 0f || x > width) continue
                val amp = vocalPeaks[i].coerceIn(0f, 1f)
                val halfH = max(2.2f, amp * vMaxHalf)
                val isPlayed = x + vBarW * 0.5f <= playX
                drawRoundRect(
                    color = vocalActiveColor.copy(alpha = (if (isPlayed) 0.96f else 0.40f) * vAlphaBase),
                    topLeft = Offset(x, vCenterY - halfH),
                    size = Size(vBarW, halfH * 2f),
                    cornerRadius = CornerRadius(vBarW * 0.5f, vBarW * 0.5f),
                )
            }

            // Accompaniment lane
            if (hasBgm && bgmPeaks.isNotEmpty()) {
                val bCenterY = height * 0.75f
                val bMaxHalf = height * 0.19f
                val bCount = max(bgmPeaks.size, 1)
                val bSlot = width / bCount.toFloat()
                val bBarW = max(bSlot * 0.56f, 2.4f)
                val bAlphaBase = if (bgmMuted) 0.18f else 1f
                for (i in bgmPeaks.indices) {
                    val x = i * bSlot + (bSlot - bBarW) * 0.5f
                    val amp = bgmPeaks[i].coerceIn(0f, 1f)
                    val halfH = max(2.2f, amp * bMaxHalf)
                    val isPlayed = x + bBarW * 0.5f <= playX
                    drawRoundRect(
                        color = bgmActiveColor.copy(alpha = (if (isPlayed) 0.90f else 0.34f) * bAlphaBase),
                        topLeft = Offset(x, bCenterY - halfH),
                        size = Size(bBarW, halfH * 2f),
                        cornerRadius = CornerRadius(bBarW * 0.5f, bBarW * 0.5f),
                    )
                }
            }

            // Non-destructive trim shading & amber handles
            if (hasVisualTrim) {
                val trimStartX = width * trimStartFrac
                val trimEndX = width * trimEndFrac
                val maskColor = Color.Black.copy(alpha = 0.38f)
                if (trimStartX > 1f) {
                    drawRect(
                        color = maskColor,
                        topLeft = Offset(-10f, -14f),
                        size = Size(trimStartX + 10f, height + 28f),
                    )
                }
                if (trimEndX < width - 1f) {
                    drawRect(
                        color = maskColor,
                        topLeft = Offset(trimEndX, -14f),
                        size = Size(width - trimEndX + 10f, height + 28f),
                    )
                }
                val bracketColor = SingeeColors.TrimAmber
                val strokeW = if (isTrimEditing) 4f else 2.2f
                drawLine(
                    color = bracketColor,
                    start = Offset(trimStartX, -10f),
                    end = Offset(trimStartX, height + 10f),
                    strokeWidth = strokeW,
                )
                drawLine(
                    color = bracketColor,
                    start = Offset(trimEndX, -10f),
                    end = Offset(trimEndX, height + 10f),
                    strokeWidth = strokeW,
                )
                if (isTrimEditing) {
                    drawLine(
                        color = bracketColor,
                        start = Offset(trimStartX, -10f),
                        end = Offset(trimEndX, -10f),
                        strokeWidth = 3f,
                    )
                    drawLine(
                        color = bracketColor,
                        start = Offset(trimStartX, height + 10f),
                        end = Offset(trimEndX, height + 10f),
                        strokeWidth = 3f,
                    )
                    val handleW = 14f
                    val handleH = (height * 0.56f).coerceIn(28f, 56f)
                    val handleTop = (height - handleH) * 0.5f
                    drawRoundRect(
                        color = bracketColor,
                        topLeft = Offset((trimStartX - handleW * 0.3f).coerceIn(0f, width - handleW), handleTop),
                        size = Size(handleW, handleH),
                        cornerRadius = CornerRadius(6f, 6f),
                    )
                    drawRoundRect(
                        color = bracketColor,
                        topLeft = Offset((trimEndX - handleW * 0.7f).coerceIn(0f, width - handleW), handleTop),
                        size = Size(handleW, handleH),
                        cornerRadius = CornerRadius(6f, 6f),
                    )
                }
            }

            // Crisp playhead needle + top handle pill
            drawLine(
                color = vocalActiveColor,
                start = Offset(playX, -8f),
                end = Offset(playX, height + 8f),
                strokeWidth = 3.2f,
            )
            drawRoundRect(
                color = vocalActiveColor,
                topLeft = Offset(playX - 6f, -12f),
                size = Size(12f, 8f),
                cornerRadius = CornerRadius(4f, 4f),
            )
        }

        // Subtle lane badges
        Box(
            modifier = Modifier
                .align(Alignment.TopStart)
                .padding(start = 10.dp, top = 6.dp)
                .clip(CircleShape)
                .background(MaterialTheme.colorScheme.surfaceContainerLowest.copy(alpha = 0.72f))
                .padding(horizontal = 7.dp, vertical = 2.dp),
        ) {
            Text(
                text = singeeString(if (isComparingDry) R.string.track_dry_short else R.string.track_vocal),
                style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp),
                color = if (vocalMuted) MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f) else vocalActiveColor,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
            )
        }

        if (hasBgm) {
            Box(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(start = 10.dp, bottom = 6.dp)
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.surfaceContainerLowest.copy(alpha = 0.72f))
                    .padding(horizontal = 7.dp, vertical = 2.dp),
            ) {
                Text(
                    text = singeeString(R.string.track_bgm_short),
                    style = MaterialTheme.typography.labelSmall.copy(fontSize = 10.sp),
                    color = if (bgmMuted) MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f) else bgmActiveColor,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                )
            }
        }
    }
}

/**
 * Floating Material 3 Expressive tonal notice toast (never shifts layout).
 */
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
            .padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        val text = message.orEmpty()
        val container = if (isError) {
            MaterialTheme.colorScheme.errorContainer
        } else {
            MaterialTheme.colorScheme.inverseSurface
        }
        val contentColor = if (isError) {
            MaterialTheme.colorScheme.onErrorContainer
        } else {
            MaterialTheme.colorScheme.inverseOnSurface
        }
        val iconTint = if (isError) MaterialTheme.colorScheme.error else SingeeColors.OkGreen

        Surface(
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(18.dp),
            color = container,
            shadowElevation = 6.dp,
            onClick = onDismiss,
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 14.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Icon(
                    imageVector = if (isError) Icons.Rounded.ErrorOutline else Icons.Rounded.CheckCircle,
                    contentDescription = null,
                    tint = iconTint,
                    modifier = Modifier.size(20.dp),
                )
                Text(
                    text = text,
                    style = MaterialTheme.typography.bodySmall,
                    fontWeight = FontWeight.Medium,
                    color = contentColor,
                    modifier = Modifier.weight(1f),
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                IconButton(onClick = onDismiss) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = singeeString(R.string.common_dismiss_notice),
                        tint = contentColor.copy(alpha = 0.8f),
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }
    }
}

internal fun formatPeakLabel(peak: Float): String {
    if (peak <= 0.001f) return "-∞ dB"
    val db = (20.0 * kotlin.math.log10(peak.toDouble())).coerceAtLeast(-60.0)
    return "${db.roundToInt()} dB"
}
