package uk.ac.ucl.holorepository.ui.theme

import androidx.compose.material3.Typography

// Material 3's type scale with the system font, so text follows the phone's font size setting (as iOS Dynamic
// Type). Use MaterialTheme.typography styles, regular or semibold, never fixed sizes. iOS uses SF Pro Rounded on
// patient screens; Android has no system rounded font, so both roles use the same one.
val Typography = Typography()
