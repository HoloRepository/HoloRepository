package uk.ac.ucl.holorepository.features.scans

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.tooling.preview.PreviewLightDark
import androidx.compose.ui.unit.dp
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.features.scans.ServerScansViewModel.Status
import uk.ac.ucl.holorepository.ui.components.PreviewSurface
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Spacing

/** "Rename scan" (as iOS): the new name is checked as the server checks it before it can be sent. */
@Composable
fun RenameScanDialog(current: String?, onRename: (String) -> Unit, onDismiss: () -> Unit) {
    var text by rememberSaveable { mutableStateOf(current.orEmpty()) }
    val valid = ApiRecord.validName(text)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Rename scan") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
                Text("Everyone using this server sees the new name. Up to ${ApiRecord.MAX_NAME_LENGTH} characters.")
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it },
                    singleLine = true,
                    label = { Text("Name") },
                    isError = text.isNotEmpty() && valid == null,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        confirmButton = {
            TextButton(onClick = { valid?.let(onRename); onDismiss() }, enabled = valid != null && valid != current) {
                Text("Rename")
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

/** "Delete … from the server?" (as iOS): it can't be undone and affects everyone using the server. */
@Composable
fun DeleteScanDialog(record: ApiRecord, onDelete: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Delete “${record.title}” from the server?") },
        text = { Text("This deletes the scan and its results for everyone using the server. This can't be undone.") },
        confirmButton = {
            TextButton(onClick = { onDelete(); onDismiss() }) {
                Text("Delete from Server", color = HoloTheme.colors.danger)
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

/** A rename or delete the server refused. */
@Composable
fun ScanActionFailedDialog(title: String, message: String, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(message) },
        confirmButton = { TextButton(onClick = onDismiss) { Text("OK") } },
    )
}

/** A dot with the server's address: green when it answers, orange when it doesn't, grey while checking (as iOS).
 *  Tap it to change the address. */
@Composable
fun ServerStatusRow(status: Status, address: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val (colour, text) = when (status) {
        Status.Checking -> MaterialTheme.colorScheme.onSurfaceVariant to "Checking…"
        Status.Reachable -> HoloTheme.colors.approved to "Connected"
        is Status.Unreachable -> HoloTheme.colors.pending to "Can't reach the server"
    }
    Row(
        modifier = modifier
            .fillMaxWidth()
            .heightIn(min = MinTouchTarget)
            .clickable(role = Role.Button, onClickLabel = "Change the server address", onClick = onClick)
            .semantics(mergeDescendants = true) {
                contentDescription = "Server $address: $text. Checked every 30 seconds."
            }
            .padding(horizontal = Spacing.s),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.s),
    ) {
        Box(Modifier.size(10.dp).background(colour, CircleShape))
        Column {
            Text(text, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
            Text(address, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@PreviewLightDark
@Composable
private fun ServerStatusPreview() {
    PreviewSurface {
        Column {
            ServerStatusRow(Status.Reachable, "http://10.0.2.2:8000", onClick = {})
            ServerStatusRow(Status.Unreachable("Can't reach"), "http://10.0.2.2:8000", onClick = {})
        }
    }
}
