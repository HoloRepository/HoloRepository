package uk.ac.ucl.holorepository.features.settings

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.components.SectionHeader
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** Settings' server section: the address (tap to change) and "Test connection". */
@Composable
fun ServerSettingsSection(viewModel: ServerSettingsViewModel = viewModel(factory = ServerSettingsViewModel.Factory)) {
    val address by viewModel.address.collectAsStateWithLifecycle()
    val test by viewModel.test.collectAsStateWithLifecycle()
    var editing by rememberSaveable { mutableStateOf(false) }

    SectionHeader("HoloRepository server")
    HoloCard {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = MinTouchTarget)
                .clickable(onClickLabel = "Change the address of the HoloRepository server") { editing = true },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Spacing.m),
        ) {
            Text("Server address", style = MaterialTheme.typography.bodyLarge)
            Text(
                address, style = MaterialTheme.typography.bodyLarge, fontFamily = FontFamily.Monospace,
                color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.MiddleEllipsis,
                modifier = Modifier.weight(1f), textAlign = TextAlign.End,
            )
        }
        OutlinedButton(onClick = viewModel::testConnection, enabled = test != ServerSettingsViewModel.TestResult.Running,
                       modifier = Modifier.heightIn(min = MinTouchTarget)) {
            Text("Test connection")
        }
        TestResultText(test)
    }
    SectionFooter("Scans are downloaded from this server. Nothing is uploaded from this phone.")

    if (editing) {
        ServerAddressDialog(current = address, onSave = viewModel::save, onDismiss = { editing = false })
    }
}

@Composable
private fun TestResultText(test: ServerSettingsViewModel.TestResult?) {
    val modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
    when (test) {
        null -> Unit
        ServerSettingsViewModel.TestResult.Running -> Row(
            modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Spacing.s),
        ) {
            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
            Text("Checking the server…", style = MaterialTheme.typography.bodyMedium)
        }
        is ServerSettingsViewModel.TestResult.Success -> Text(
            "Connected. The server has ${test.scanCount} ${if (test.scanCount == 1) "scan" else "scans"}.",
            style = MaterialTheme.typography.bodyMedium, color = HoloTheme.colors.approved, modifier = modifier,
        )
        is ServerSettingsViewModel.TestResult.Failure -> Text(
            test.message, style = MaterialTheme.typography.bodyMedium, color = HoloTheme.colors.danger, modifier = modifier,
        )
    }
}

/**
 * Changes the server address (as iOS `ServerAddressSheet`). Save is enabled only for an http(s) address with a host.
 * `onSave` returns false if the address can't be used.
 */
@Composable
fun ServerAddressDialog(current: String, onSave: (String) -> Boolean, onDismiss: () -> Unit) {
    var text by rememberSaveable { mutableStateOf(current) }
    val valid = remember(text) { ServerAddress.parse(text) != null }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Server address") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it },
                    singleLine = true,
                    placeholder = { Text(ServerAddress.DEFAULT, fontFamily = FontFamily.Monospace) },
                    textStyle = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.Monospace),
                    isError = text.isNotBlank() && !valid,
                    supportingText = if (text.isNotBlank() && !valid) {
                        { Text("Enter an address like http://192.168.1.20:8000.") }
                    } else null,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Done,
                                                      autoCorrectEnabled = false),
                    modifier = Modifier.fillMaxWidth(),
                )
                Text(
                    "In the emulator, with the server on the same computer, use ${ServerAddress.DEFAULT}. On a phone, use the computer's address on the same Wi-Fi, e.g. http://192.168.1.20:8000, and start the server so it listens on the network.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                TextButton(onClick = { text = ServerAddress.DEFAULT }, modifier = Modifier.heightIn(min = MinTouchTarget)) {
                    Text("Use the emulator default")
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { if (onSave(text)) onDismiss() }, enabled = valid,
                       modifier = Modifier.heightIn(min = MinTouchTarget)) { Text("Save") }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, modifier = Modifier.heightIn(min = MinTouchTarget)) { Text("Cancel") }
        },
    )
}
