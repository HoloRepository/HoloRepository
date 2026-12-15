package uk.ac.ucl.holorepository.ui.components

import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.tooling.preview.PreviewLightDark
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme

/**
 * A tab for a feature that isn't built yet: its name, an icon and one or two plain sentences. No sample content
 * (as iOS `ComingSoonView`).
 */
@Composable
fun ComingSoonScreen(title: String, icon: ImageVector, description: String) {
    HoloScreen(title = title) { padding ->
        MessageState(icon = icon, title = "Coming soon", message = description, modifier = Modifier.padding(padding))
    }
}

@PreviewLightDark
@Composable
private fun ComingSoonScreenPreview() {
    HoloRepositoryTheme {
        ComingSoonScreen("Reports", Icons.Outlined.Description,
                         "Clinical reports for your scans will be available here. This isn't ready yet.")
    }
}
