package uk.ac.ucl.holorepository.features.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.tooling.preview.PreviewLightDark
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.components.HoloScreen
import uk.ac.ucl.holorepository.ui.components.SectionHeader
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * Settings: the view (role) and the app version (as iOS `SettingsView`). `serverSection` is the server address
 * section, shown first when given.
 */
@Composable
fun SettingsScreen(
    role: AppRole,
    appVersion: String,
    onSwitchView: () -> Unit,
    serverSection: (@Composable () -> Unit)? = null,
    /** Downloaded files and "Clear cache", shown after the view section when given. */
    storageSection: (@Composable () -> Unit)? = null,
) {
    HoloScreen(title = "Settings") { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(Spacing.m),
            verticalArrangement = Arrangement.spacedBy(Spacing.s),
        ) {
            serverSection?.invoke()

            SectionHeader("View")
            HoloCard {
                LabeledRow("Current view", role.displayName)
                TextButton(
                    onClick = onSwitchView,
                    modifier = Modifier
                        .heightIn(min = MinTouchTarget)
                        .semantics { onClick(label = "Go back to choosing Doctor or Patient") { onSwitchView(); true } },
                ) { Text("Switch view") }
            }
            SectionFooter("Doctor and Patient are demo views, not accounts.")

            storageSection?.invoke()

            SectionHeader("About")
            HoloCard { LabeledRow("App version", appVersion) }
        }
    }
}

/** A label on the left and its value on the right (as iOS `LabeledContent`). */
@Composable
fun LabeledRow(label: String, value: String, modifier: Modifier = Modifier, monospace: Boolean = false) {
    Row(
        modifier = modifier.fillMaxWidth().heightIn(min = MinTouchTarget),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(label, style = MaterialTheme.typography.bodyLarge)
        Text(
            value, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant,
            fontFamily = if (monospace) androidx.compose.ui.text.font.FontFamily.Monospace else null,
            textAlign = androidx.compose.ui.text.style.TextAlign.End,
            modifier = Modifier.weight(1f, fill = false).padding(start = Spacing.m),
        )
    }
}

/** Small explanatory text under a section (as iOS section footers). */
@Composable
fun SectionFooter(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(horizontal = Spacing.m),
    )
}

@PreviewLightDark
@Composable
private fun SettingsScreenPreview() {
    HoloRepositoryTheme(role = AppRole.Doctor) {
        SettingsScreen(role = AppRole.Doctor, appVersion = "0.1.0", onSwitchView = {})
    }
}
