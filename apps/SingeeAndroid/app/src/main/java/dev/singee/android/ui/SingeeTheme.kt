// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import android.app.Activity
import androidx.annotation.StringRes
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.spring
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import dev.singee.android.R

enum class AppearanceMode(@StringRes val labelRes: Int) {
    SYSTEM(R.string.settings_appearance_system),
    LIGHT(R.string.settings_appearance_light),
    DARK(R.string.settings_appearance_dark),
}

object SingeeColors {
    // Harmonized studio brand accents (Rose vocal, Sky-Indigo accompaniment, Violet AI)
    val VocalAccent = Color(0xFFF43F5E)
    val BgmAccent = Color(0xFF0EA5E9)
    val AiAccent = Color(0xFF8B5CF6)
    val TrimAmber = Color(0xFFF59E0B)
    val WarnAmber = TrimAmber
    val OkGreen = Color(0xFF10B981)
    val DangerRed = Color(0xFFEF4444)
}

private val SingeeLightColors = lightColorScheme(
    primary = Color(0xFFE11D48),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFFFE1E7),
    onPrimaryContainer = Color(0xFF4C0519),
    secondary = Color(0xFF0284C7),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0xFFDDF2FF),
    onSecondaryContainer = Color(0xFF072F49),
    tertiary = Color(0xFF6D28D9),
    onTertiary = Color(0xFFFFFFFF),
    tertiaryContainer = Color(0xFFEDE7FF),
    onTertiaryContainer = Color(0xFF280D59),
    error = Color(0xFFDC2626),
    onError = Color(0xFFFFFFFF),
    errorContainer = Color(0xFFFEE2E2),
    onErrorContainer = Color(0xFF7F1D1D),
    background = Color(0xFFF6F7FB),
    onBackground = Color(0xFF11131B),
    surface = Color(0xFFF9FAFD),
    onSurface = Color(0xFF11131B),
    surfaceVariant = Color(0xFFE4E8F2),
    onSurfaceVariant = Color(0xFF525A6E),
    surfaceTint = Color.Transparent,
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFF0F2F8),
    surfaceContainer = Color(0xFFE9ECF4),
    surfaceContainerHigh = Color(0xFFE1E5F0),
    surfaceContainerHighest = Color(0xFFD7DCEA),
    inverseSurface = Color(0xFF1B1F2C),
    inverseOnSurface = Color(0xFFF3F5FA),
    outline = Color(0xFF757D94),
    outlineVariant = Color(0xFFCBD1E1),
)

private val SingeeDarkColors = darkColorScheme(
    primary = Color(0xFFFB7185),
    onPrimary = Color(0xFF4C0519),
    primaryContainer = Color(0xFF5A1026),
    onPrimaryContainer = Color(0xFFFFD9E0),
    secondary = Color(0xFF38BDF8),
    onSecondary = Color(0xFF062C43),
    secondaryContainer = Color(0xFF0E3A57),
    onSecondaryContainer = Color(0xFFD0EFFF),
    tertiary = Color(0xFFA78BFA),
    onTertiary = Color(0xFF271052),
    tertiaryContainer = Color(0xFF351F66),
    onTertiaryContainer = Color(0xFFEDE4FF),
    error = Color(0xFFF87171),
    onError = Color(0xFF450A0A),
    errorContainer = Color(0xFF5C1518),
    onErrorContainer = Color(0xFFFECACA),
    background = Color(0xFF090B10),
    onBackground = Color(0xFFF2F4FA),
    surface = Color(0xFF0E1017),
    onSurface = Color(0xFFF2F4FA),
    surfaceVariant = Color(0xFF202534),
    onSurfaceVariant = Color(0xFF9AA3B8),
    surfaceTint = Color.Transparent,
    surfaceContainerLowest = Color(0xFF07080C),
    surfaceContainerLow = Color(0xFF11141D),
    surfaceContainer = Color(0xFF171B26),
    surfaceContainerHigh = Color(0xFF202534),
    surfaceContainerHighest = Color(0xFF2B3144),
    inverseSurface = Color(0xFFE7EAF4),
    inverseOnSurface = Color(0xFF161924),
    outline = Color(0xFF636B82),
    outlineVariant = Color(0xFF2E3548),
)

val SingeeShapes = Shapes(
    extraSmall = RoundedCornerShape(8.dp),
    small = RoundedCornerShape(12.dp),
    medium = RoundedCornerShape(16.dp),
    large = RoundedCornerShape(24.dp),
    extraLarge = RoundedCornerShape(28.dp),
)

val SingeeTypography = Typography(
    displayLarge = TextStyle(
        fontSize = 56.sp,
        lineHeight = 62.sp,
        fontWeight = FontWeight.Bold,
        letterSpacing = (-1.2).sp,
        fontFeatureSettings = "tnum",
    ),
    displayMedium = TextStyle(
        fontSize = 44.sp,
        lineHeight = 50.sp,
        fontWeight = FontWeight.Bold,
        letterSpacing = (-0.8).sp,
        fontFeatureSettings = "tnum",
    ),
    headlineSmall = TextStyle(
        fontSize = 24.sp,
        lineHeight = 30.sp,
        fontWeight = FontWeight.Bold,
        letterSpacing = (-0.25).sp,
    ),
    titleLarge = TextStyle(
        fontSize = 22.sp,
        lineHeight = 28.sp,
        fontWeight = FontWeight.Bold,
        letterSpacing = (-0.2).sp,
    ),
    titleMedium = TextStyle(
        fontSize = 17.sp,
        lineHeight = 23.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.sp,
    ),
    titleSmall = TextStyle(
        fontSize = 14.sp,
        lineHeight = 20.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.1.sp,
    ),
    bodyLarge = TextStyle(
        fontSize = 16.sp,
        lineHeight = 23.sp,
        fontWeight = FontWeight.Normal,
    ),
    bodyMedium = TextStyle(
        fontSize = 14.sp,
        lineHeight = 20.sp,
        fontWeight = FontWeight.Normal,
    ),
    bodySmall = TextStyle(
        fontSize = 12.sp,
        lineHeight = 17.sp,
        fontWeight = FontWeight.Normal,
    ),
    labelLarge = TextStyle(
        fontSize = 14.sp,
        lineHeight = 20.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.1.sp,
    ),
    labelMedium = TextStyle(
        fontSize = 12.sp,
        lineHeight = 16.sp,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.2.sp,
    ),
    labelSmall = TextStyle(
        fontSize = 11.sp,
        lineHeight = 15.sp,
        fontWeight = FontWeight.Medium,
        letterSpacing = 0.25.sp,
    ),
)

/**
 * Material 3 Expressive segmented grouped container shape:
 * outer group edges use [outerRadius] (24.dp), adjacent interior corners use [innerRadius] (6.dp).
 */
fun singeeSegmentedItemShape(
    index: Int,
    count: Int,
    outerRadius: Dp = 24.dp,
    innerRadius: Dp = 6.dp,
): Shape {
    if (count <= 1) return RoundedCornerShape(outerRadius)
    return when (index) {
        0 -> RoundedCornerShape(
            topStart = outerRadius,
            topEnd = outerRadius,
            bottomStart = innerRadius,
            bottomEnd = innerRadius,
        )

        count - 1 -> RoundedCornerShape(
            topStart = innerRadius,
            topEnd = innerRadius,
            bottomStart = outerRadius,
            bottomEnd = outerRadius,
        )

        else -> RoundedCornerShape(innerRadius)
    }
}

@Composable
fun isSingeeDarkTheme(appearanceMode: AppearanceMode): Boolean = when (appearanceMode) {
    AppearanceMode.SYSTEM -> isSystemInDarkTheme()
    AppearanceMode.LIGHT -> false
    AppearanceMode.DARK -> true
}

/**
 * Official Material 3 Expressive spring motion specifications matching AOSP
 * `MotionScheme.expressive()` physics (bouncier spatial springs, zero-overshoot effect springs).
 */
object SingeeMotion {
    fun <T> fastSpatialSpec(): FiniteAnimationSpec<T> = spring(dampingRatio = 0.6f, stiffness = 800f)
    fun <T> defaultSpatialSpec(): FiniteAnimationSpec<T> = spring(dampingRatio = 0.8f, stiffness = 380f)
    fun <T> slowSpatialSpec(): FiniteAnimationSpec<T> = spring(dampingRatio = 0.8f, stiffness = 200f)
    fun <T> fastEffectsSpec(): FiniteAnimationSpec<T> = spring(dampingRatio = 1.0f, stiffness = 3800f)
    fun <T> defaultEffectsSpec(): FiniteAnimationSpec<T> = spring(dampingRatio = 1.0f, stiffness = 1600f)
}

@Composable
fun SingeeTheme(
    appearanceMode: AppearanceMode = AppearanceMode.SYSTEM,
    content: @Composable () -> Unit,
) {
    val darkTheme = isSingeeDarkTheme(appearanceMode)
    val view = LocalView.current
    if (!view.isInEditMode) {
        SideEffect {
            val window = (view.context as? Activity)?.window ?: return@SideEffect
            val controller = WindowCompat.getInsetsController(window, view)
            controller.isAppearanceLightStatusBars = !darkTheme
            controller.isAppearanceLightNavigationBars = !darkTheme
        }
    }
    MaterialTheme(
        colorScheme = if (darkTheme) SingeeDarkColors else SingeeLightColors,
        shapes = SingeeShapes,
        typography = SingeeTypography,
        content = content,
    )
}
