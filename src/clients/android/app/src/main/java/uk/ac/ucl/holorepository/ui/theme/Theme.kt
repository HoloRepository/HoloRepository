package uk.ac.ucl.holorepository.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import uk.ac.ucl.holorepository.core.model.AppRole

/**
 * The app theme. Follows the phone's light/dark setting. The accent follows the role: doctor blue, patient teal
 * (the role picker, with no role yet, uses the doctor blue as iOS does). No dynamic (wallpaper) colours.
 */
@Composable
fun HoloRepositoryTheme(
    role: AppRole? = null,
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit,
) {
    val colors = if (darkTheme) DarkHoloColors else LightHoloColors
    val accent = if (role == AppRole.Patient) colors.patientAccent else colors.doctorAccent
    CompositionLocalProvider(LocalHoloColors provides colors) {
        MaterialTheme(
            colorScheme = colorScheme(colors, accent, darkTheme),
            typography = Typography,
            content = content,
        )
    }
}

/** The HoloRepository tokens that Material's colour scheme has no slot for (card border, status, viewer, lesion). */
object HoloTheme {
    val colors: HoloColors
        @Composable @ReadOnlyComposable get() = LocalHoloColors.current
}

private fun colorScheme(colors: HoloColors, accent: Color, dark: Boolean): ColorScheme {
    // Text on the accent: white on the light theme's darker accents, the dark background on the dark theme's lighter
    // ones, for contrast.
    val onAccent = if (dark) colors.background else Color.White
    // Material's tinted surfaces (selected tab, chips) as a light wash of the accent, so nothing falls back to
    // Material's default purple.
    val accentWash = accent.copy(alpha = 0.16f).compositeOver(colors.background)
    val base = if (dark) darkColorScheme() else lightColorScheme()
    return base.copy(
        primary = accent, onPrimary = onAccent,
        primaryContainer = accentWash, onPrimaryContainer = base.onSurface,
        secondary = accent, onSecondary = onAccent,
        secondaryContainer = accentWash, onSecondaryContainer = base.onSurface,
        tertiary = accent, onTertiary = onAccent,
        tertiaryContainer = accentWash, onTertiaryContainer = base.onSurface,
        background = colors.background, surface = colors.background,
        surfaceContainerLowest = colors.card, surfaceContainerLow = colors.card, surfaceContainer = colors.card,
        surfaceContainerHigh = colors.card, surfaceContainerHighest = colors.card,
        outline = colors.cardBorder, outlineVariant = colors.cardBorder,
        error = colors.danger,
    )
}
