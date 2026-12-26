// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import android.app.Activity
import androidx.annotation.StringRes
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalView
import androidx.core.view.WindowCompat
import dev.singee.android.R

enum class AppearanceMode(@StringRes val labelRes: Int) {
    SYSTEM(R.string.settings_appearance_system),
    LIGHT(R.string.settings_appearance_light),
    DARK(R.string.settings_appearance_dark),
}

object SingeeColors {
    val VocalAccent = Color(0xFFE05A47)
    val BgmAccent = Color(0xFF4A82F6)
    val OkGreen = Color(0xFF2FA866)
    val WarnAmber = Color(0xFFE09A24)
    val DangerRed = Color(0xFFE5484D)
}

private val SingeeLightColors = lightColorScheme(
    primary = SingeeColors.VocalAccent,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFFCE8E4),
    onPrimaryContainer = Color(0xFF6B1E14),
    secondary = SingeeColors.BgmAccent,
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFE8F0FE),
    onSecondaryContainer = Color(0xFF143A82),
    tertiary = SingeeColors.OkGreen,
    onTertiary = Color.White,
    background = Color(0xFFF4F5F7),
    onBackground = Color(0xFF14161A),
    surface = Color(0xFFFFFFFF),
    onSurface = Color(0xFF14161A),
    surfaceVariant = Color(0xFFECEEF2),
    onSurfaceVariant = Color(0xFF5A606D),
    surfaceTint = Color.Transparent,
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFF9FAFB),
    surfaceContainer = Color(0xFFFFFFFF),
    surfaceContainerHigh = Color(0xFFF1F2F5),
    surfaceContainerHighest = Color(0xFFE8EAEE),
    outline = Color(0xFFD3D8E0),
    outlineVariant = Color(0xFFE2E5EB),
)

private val SingeeDarkColors = darkColorScheme(
    primary = SingeeColors.VocalAccent,
    onPrimary = Color.White,
    primaryContainer = Color(0xFF3A1D19),
    onPrimaryContainer = Color(0xFFFFCFC7),
    secondary = SingeeColors.BgmAccent,
    onSecondary = Color.White,
    secondaryContainer = Color(0xFF192842),
    onSecondaryContainer = Color(0xFFC2D7FF),
    tertiary = SingeeColors.OkGreen,
    onTertiary = Color.White,
    background = Color(0xFF0C0E12),
    onBackground = Color(0xFFF1F3F7),
    surface = Color(0xFF151820),
    onSurface = Color(0xFFF1F3F7),
    surfaceVariant = Color(0xFF202530),
    onSurfaceVariant = Color(0xFF969EAD),
    surfaceTint = Color.Transparent,
    surfaceContainerLowest = Color(0xFF0A0C10),
    surfaceContainerLow = Color(0xFF12151C),
    surfaceContainer = Color(0xFF151820),
    surfaceContainerHigh = Color(0xFF1C202A),
    surfaceContainerHighest = Color(0xFF242936),
    outline = Color(0xFF303746),
    outlineVariant = Color(0xFF232834),
)

@Composable
fun SingeeTheme(
    appearanceMode: AppearanceMode = AppearanceMode.SYSTEM,
    content: @Composable () -> Unit,
) {
    val darkTheme = when (appearanceMode) {
        AppearanceMode.SYSTEM -> isSystemInDarkTheme()
        AppearanceMode.LIGHT -> false
        AppearanceMode.DARK -> true
    }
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
        content = content,
    )
}
