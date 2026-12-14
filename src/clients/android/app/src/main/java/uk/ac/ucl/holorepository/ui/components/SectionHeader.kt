package uk.ac.ucl.holorepository.ui.components

import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.tooling.preview.PreviewLightDark
import androidx.compose.ui.text.font.FontWeight
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** A list or form section's title, marked as a heading for TalkBack (as iOS section headers). */
@Composable
fun SectionHeader(text: String, modifier: Modifier = Modifier) {
    Text(
        text = text,
        style = MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = modifier
            .padding(horizontal = Spacing.m, vertical = Spacing.s)
            .semantics { heading() },
    )
}

@PreviewLightDark
@Composable
private fun SectionHeaderPreview() {
    PreviewSurface { SectionHeader("HoloRepository server") }
}
