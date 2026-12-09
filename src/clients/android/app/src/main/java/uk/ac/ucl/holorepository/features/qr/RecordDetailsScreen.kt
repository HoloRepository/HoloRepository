package uk.ac.ucl.holorepository.features.qr

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.QrCode
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.tooling.preview.PreviewLightDark
import androidx.compose.ui.unit.dp
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.features.qr.LinksViewModel.Shown
import uk.ac.ucl.holorepository.features.settings.LabeledRow
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.components.HoloScreen
import uk.ac.ucl.holorepository.ui.components.PreviewSurface
import uk.ac.ucl.holorepository.ui.components.SectionHeader
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * An opened scan, until the viewer arrives (android/3-viewer): what the server says about the record. Back returns
 * to the list.
 */
@Composable
fun RecordDetailsScreen(
    shown: Shown,
    role: AppRole,
    onBack: () -> Unit,
    /** Doctor only: shows the QR code for this scan. */
    onShowQr: (() -> Unit)? = null,
) {
    BackHandler(onBack = onBack)
    HoloScreen(title = shown.title, onBack = onBack) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(Spacing.m),
            verticalArrangement = Arrangement.spacedBy(Spacing.s),
        ) {
            HoloCard {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.Info, contentDescription = null, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.size(Spacing.s))
                    Text(
                        if (role == AppRole.Patient) "Viewing your scan in 3D comes in a later update."
                        else "The viewer comes in a later update.",
                        style = MaterialTheme.typography.bodyLarge,
                    )
                }
                if (role == AppRole.Patient) {
                    Spacer(Modifier.size(Spacing.xs))
                    Text("Your scan is saved in My scans on this phone.", style = MaterialTheme.typography.bodyMedium,
                         color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }

            SectionHeader("Scan")
            HoloCard {
                LabeledRow("Name", shown.title)
                LabeledRow("Scan ID", shown.recordId, monospace = true)
                LabeledRow("Server", shown.serverAddress, monospace = true)
            }

            shown.record?.let { record ->
                if (role == AppRole.Doctor) {
                    SectionHeader("Files on the server")
                    HoloCard { files(record).forEach { (label, value) -> LabeledRow(label, value) } }
                }
            }

            if (onShowQr != null) {
                Button(onClick = onShowQr, modifier = Modifier.fillMaxWidth().heightIn(min = MinTouchTarget)) {
                    Icon(Icons.Outlined.QrCode, contentDescription = null)
                    Spacer(Modifier.size(Spacing.s))
                    Text("Show QR to patient", fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

/** What the record has, from its files. */
private fun files(record: ApiRecord): List<Pair<String, String>> = listOf(
    "3D model" to when {
        record.texturedMesh != null -> "Coloured and textured"
        record.colouredMesh != null -> "Coloured"
        else -> "None"
    },
    "CT" to if (record.ct != null) "Yes" else "No",
    "Label map" to if (record.labelMap != null) "Yes" else "No",
    "Label names" to if (record.labelTable != null) "Yes" else "No",
)

@PreviewLightDark
@Composable
private fun RecordDetailsPreview() {
    PreviewSurface(AppRole.Patient) {
        RecordDetailsScreen(
            Shown("c8a2e42b515041e8a6668fb258a319cc", "Scan c8a2e42b", "http://10.0.2.2:8000", null, 1),
            AppRole.Patient, onBack = {},
        )
    }
}
