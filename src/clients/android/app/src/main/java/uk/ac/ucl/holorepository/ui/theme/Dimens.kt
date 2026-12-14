package uk.ac.ucl.holorepository.ui.theme

import androidx.compose.ui.unit.dp

/** Spacing in steps of 8 (and 4 for tight gaps), as iOS `Theme.Spacing`. */
object Spacing {
    val xs = 4.dp
    val s = 8.dp
    val m = 16.dp
    val l = 24.dp
    val xl = 32.dp
}

/** Corner radii, as iOS `Theme.Radius`. */
object Radius {
    val button = 12.dp
    val card = 16.dp
}

/** Smallest touch target (Android's 48dp; iOS uses 44pt). */
val MinTouchTarget = 48.dp
