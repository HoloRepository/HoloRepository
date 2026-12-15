package uk.ac.ucl.holorepository.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.tooling.preview.PreviewLightDark
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.Radius
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** A quiet card: rounded, thin border, no shadow (as iOS `.cardStyle()`). */
@Composable
fun HoloCard(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(Radius.card)
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(HoloTheme.colors.card, shape)
            .border(1.dp, HoloTheme.colors.cardBorder, shape)
            .padding(Spacing.m),
        content = content,
    )
}


@PreviewLightDark
@Composable
private fun HoloCardPreview() {
    PreviewSurface {
        HoloCard {
            Text("Scan c8a2e42b", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(Spacing.xs))
            Text("Ready to view", style = MaterialTheme.typography.bodyMedium,
                 color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
