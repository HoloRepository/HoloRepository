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
    return if (dark) {
        darkColorScheme(
            primary = accent, onPrimary = onAccent,
            secondary = accent, onSecondary = onAccent,
            background = colors.background, surface = colors.background,
            surfaceContainer = colors.card, surfaceContainerLow = colors.card, surfaceContainerHigh = colors.card,
            outline = colors.cardBorder, outlineVariant = colors.cardBorder,
            error = colors.danger,
        )
    } else {
        lightColorScheme(
            primary = accent, onPrimary = onAccent,
            secondary = accent, onSecondary = onAccent,
            background = colors.background, surface = colors.background,
            surfaceContainer = colors.card, surfaceContainerLow = colors.card, surfaceContainerHigh = colors.card,
            outline = colors.cardBorder, outlineVariant = colors.cardBorder,
            error = colors.danger,
        )
    }
}
