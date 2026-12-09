package uk.ac.ucl.holorepository.features.qr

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
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ContentPaste
import androidx.compose.material.icons.outlined.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.tooling.preview.PreviewLightDark
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.core.model.ScanLink
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.components.HoloScreen
import uk.ac.ucl.holorepository.ui.components.PreviewSurface
import uk.ac.ucl.holorepository.ui.components.SectionHeader
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * The Scan QR tab for both roles (as iOS `ScanQRView` and `QRScannerView`): reads a scan link and hands it to
 * [LinksViewModel], which finds the record and opens it.
 */
@Composable
fun ScanQrScreen(role: AppRole, opening: Boolean, onLink: (ScanLink) -> Unit) {
    HoloScreen(title = "Scan QR") { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(Spacing.m),
            verticalArrangement = Arrangement.spacedBy(Spacing.m),
        ) {
            Text(instructions(role), style = MaterialTheme.typography.bodyLarge)
            // One message for both: a code or a pasted text that isn't a scan link (as iOS).
            var invalid by rememberSaveable { mutableStateOf(false) }
            fun read(text: String) {
                val link = ScanLink.parse(text)
                invalid = link == null
                if (link != null && !opening) onLink(link)
            }
            QrCameraSection(onCode = ::read)
            PasteSection(enabled = !opening, invalid = invalid, onEdit = { invalid = false }, onRead = ::read)
        }
    }
}

private fun instructions(role: AppRole) = when (role) {
    AppRole.Doctor -> "Scan the QR code for a scan, e.g. from the HoloRepository computer, to open it in the viewer."
    AppRole.Patient -> "Scan the QR code your doctor shows you. Your scan is then saved in My scans on this phone."
}

@Composable
private fun PasteSection(enabled: Boolean, invalid: Boolean, onEdit: () -> Unit, onRead: (String) -> Unit) {
    var text by rememberSaveable { mutableStateOf("") }
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    fun read(value: String) = onRead(value)

    SectionHeader("Or paste a link")
    HoloCard {
        Column(verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
            OutlinedTextField(
                value = text,
                onValueChange = { text = it; onEdit() },
                label = { Text("Link or scan ID") },
                singleLine = true,
                enabled = enabled,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go,
                                                  autoCorrectEnabled = false),
                keyboardActions = KeyboardActions(onGo = { if (text.isNotBlank()) read(text) }),
                modifier = Modifier.fillMaxWidth(),
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                OutlinedButton(
                    onClick = {
                        scope.launch {
                            val pasted = clipboard.getClipEntry()?.clipData?.takeIf { it.itemCount > 0 }
                                ?.getItemAt(0)?.text?.toString()
                            if (!pasted.isNullOrBlank()) { text = pasted; read(pasted) }
                        }
                    },
                    enabled = enabled,
                    modifier = Modifier.heightIn(min = MinTouchTarget),
                ) {
                    Icon(Icons.Outlined.ContentPaste, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.size(Spacing.s))
                    Text("Paste")
                }
                Spacer(Modifier.weight(1f))
                Button(onClick = { read(text) }, enabled = enabled && text.isNotBlank(),
                       modifier = Modifier.heightIn(min = MinTouchTarget)) { Text("Open") }
            }
            if (invalid) {
                Row(Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.Warning, contentDescription = null, tint = HoloTheme.colors.danger,
                         modifier = Modifier.size(18.dp))
                    Spacer(Modifier.size(Spacing.s))
                    Text("That isn't a HoloRepository scan link.", style = MaterialTheme.typography.bodyMedium,
                         color = HoloTheme.colors.danger)
                }
            }
            Text(
                "A link looks like holorepository://record/… or the server's address followed by /records/… .",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@PreviewLightDark
@Composable
private fun ScanQrPreview() {
    PreviewSurface(AppRole.Patient) { ScanQrScreen(AppRole.Patient, opening = false, onLink = {}) }
}
