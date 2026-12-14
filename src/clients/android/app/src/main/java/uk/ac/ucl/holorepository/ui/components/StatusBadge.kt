package uk.ac.ucl.holorepository.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.tooling.preview.PreviewLightDark
import androidx.compose.ui.text.font.FontWeight
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** Small status label, e.g. "Approved" or "AI draft" (as iOS `StatusBadge`). */
@Composable
fun StatusBadge(kind: StatusKind, modifier: Modifier = Modifier, text: String? = null) {
    val colour = if (kind == StatusKind.Approved) HoloTheme.colors.approved else HoloTheme.colors.pending
    Text(
        text = text ?: if (kind == StatusKind.Approved) "Approved" else "AI draft",
        style = MaterialTheme.typography.labelMedium,
        fontWeight = FontWeight.SemiBold,
        color = colour,
        modifier = modifier
            .background(colour.copy(alpha = 0.15f), CircleShape)
            .padding(horizontal = Spacing.s, vertical = Spacing.xs),
    )
}

enum class StatusKind { Approved, Pending }

@PreviewLightDark
@Composable
private fun StatusBadgePreview() {
    PreviewSurface {
        Row {
            StatusBadge(StatusKind.Approved)
            StatusBadge(StatusKind.Pending, Modifier.padding(start = Spacing.s))
        }
    }
}
