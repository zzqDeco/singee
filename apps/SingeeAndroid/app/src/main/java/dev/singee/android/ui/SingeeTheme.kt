// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

enum class AppearanceMode(val label: String) {
    SYSTEM("跟随系统"),
    LIGHT("浅色"),
    DARK("深色"),
}

object SingeeColors {
    val VocalAccent = Color(0xFFE05A47)
    val BgmAccent = Color(0xFF5B8CFF)
    val OkGreen = Color(0xFF2FA866)
    val WarnAmber = Color(0xFFE09A24)
    val DangerRed = Color(0xFFE5484D)
}

private val SingeeLightColors = lightColorScheme(
    primary = SingeeColors.VocalAccent,
    onPrimary = Color.White,
    secondary = SingeeColors.BgmAccent,
    onSecondary = Color.White,
    background = Color(0xFFF5F6F8),
    onBackground = Color(0xFF14161A),
    surface = Color(0xFFFFFFFF),
    onSurface = Color(0xFF14161A),
    surfaceVariant = Color(0xFFECEEF2),
    onSurfaceVariant = Color(0xFF555B66),
    outline = Color(0xFFD7DCE4),
)

private val SingeeDarkColors = darkColorScheme(
    primary = SingeeColors.VocalAccent,
    onPrimary = Color.White,
    secondary = SingeeColors.BgmAccent,
    onSecondary = Color.White,
    background = Color(0xFF0E1014),
    onBackground = Color(0xFFF0F2F6),
    surface = Color(0xFF171A21),
    onSurface = Color(0xFFF0F2F6),
    surfaceVariant = Color(0xFF222731),
    onSurfaceVariant = Color(0xFF9CA3B2),
    outline = Color(0xFF2E3440),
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
    MaterialTheme(
        colorScheme = if (darkTheme) SingeeDarkColors else SingeeLightColors,
        content = content,
    )
}
