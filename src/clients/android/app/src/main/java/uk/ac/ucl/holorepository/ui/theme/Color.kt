package uk.ac.ucl.holorepository.ui.theme

import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color

// HoloRepository design tokens, copied from the iOS app's Theme.swift with the same light and dark values.
// Screens use these through HoloTheme.colors (or MaterialTheme.colorScheme), never hard-coded colours.

@Immutable
data class HoloColors(
    /** Main buttons, links, selected tab in the doctor app (blue). */
    val doctorAccent: Color,
    /** The same in the patient app (teal). */
    val patientAccent: Color,
    /** App background: soft, not pure white or black. */
    val background: Color,
    val card: Color,
    val cardBorder: Color,
    /** The 3D viewer stays dark in both themes so organs stand out. */
    val viewerBackground: Color,
    /** Status colours: only where they carry meaning. */
    val approved: Color,
    /** AI draft / waiting for review. */
    val pending: Color,
    /** Errors only. */
    val danger: Color,
    /** Reserved for lesions in the 3D view. No UI element may use this colour. */
    val lesion: Color,
)

val LightHoloColors = HoloColors(
    doctorAccent = Color(0xFF2F6FD6),
    patientAccent = Color(0xFF13877F),
    background = Color(0xFFF7F9FC),
    card = Color(0xFFFFFFFF),
    cardBorder = Color(0xFFE3E8EF),
    viewerBackground = Color(0xFF0E1420),
    approved = Color(0xFF2E9E5B),
    pending = Color(0xFFD99A1E),
    danger = Color(0xFFC8382F),
    lesion = Color(0xFFFF2D95),
)

val DarkHoloColors = HoloColors(
    doctorAccent = Color(0xFF5B93EE),
    patientAccent = Color(0xFF3CC4B8),
    background = Color(0xFF0F1520),
    card = Color(0xFF182131),
    cardBorder = Color(0xFF263246),
    viewerBackground = Color(0xFF070A10),
    approved = Color(0xFF5FCB8A),
    pending = Color(0xFFF0B94A),
    danger = Color(0xFFF07468),
    lesion = Color(0xFFFF2D95),
)

internal val LocalHoloColors = staticCompositionLocalOf { LightHoloColors }

/** A QR code is always dark on white so cameras can read it, in light and dark mode (as iOS `ShowQRSheet`). */
val QrDark = Color(0xFF000000)
val QrLight = Color(0xFFFFFFFF)
