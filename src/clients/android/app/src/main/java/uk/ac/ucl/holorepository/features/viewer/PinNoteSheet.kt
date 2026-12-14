package uk.ac.ucl.holorepository.features.viewer

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.text.font.FontWeight
import uk.ac.ucl.holorepository.core.data.ScanPin
import uk.ac.ucl.holorepository.core.viewer.ViewerView
import uk.ac.ucl.holorepository.features.settings.LabeledRow
import uk.ac.ucl.holorepository.features.settings.SectionFooter
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * Writes the short note for a new pin, or edits (or deletes) an existing pin's note (iOS `PinNoteSheet`).
 * @param pin the pin being edited, or null for a new pin.
 * @param structureName what the label map has at the pin, if anything.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PinNoteSheet(
    pin: ScanPin?,
    structureName: String?,
    onSave: (String) -> Unit,
    onDelete: () -> Unit,
    onDismiss: () -> Unit,
) {
    var note by rememberSaveable(pin?.id) { mutableStateOf(pin?.note ?: "") }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }

    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).imePadding().padding(horizontal = Spacing.m)
                .padding(bottom = Spacing.l),
            verticalArrangement = Arrangement.spacedBy(Spacing.s),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = onDismiss, modifier = Modifier.heightIn(min = MinTouchTarget)) { Text("Cancel") }
                Text(
                    if (pin == null) "New pin" else "Pin ${pin.number}",
                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                )
                TextButton(onClick = { onSave(note) }, modifier = Modifier.heightIn(min = MinTouchTarget)) {
                    Text("Save", fontWeight = FontWeight.SemiBold)
                }
            }
            if (structureName != null) {
                Text("At $structureName", style = MaterialTheme.typography.titleSmall,
                     color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            OutlinedTextField(
                value = note,
                onValueChange = { note = it.take(ScanPin.MAX_NOTE_LENGTH) },
                label = { Text("Note") },
                minLines = 3,
                maxLines = 6,
                modifier = Modifier.fillMaxWidth().focusRequester(focus),
            )
            SectionFooter("${note.length}/${ScanPin.MAX_NOTE_LENGTH} · Saved on this phone only, not sent to the server.")

            if (pin != null) {
                HoloCard {
                    LabeledRow("Placed on", ViewerView.entries.firstOrNull { it.value == pin.view }?.displayName ?: pin.view)
                    LabeledRow("Added", formatDateTime(pin.createdAt))
                }
                TextButton(onClick = onDelete, modifier = Modifier.fillMaxWidth().heightIn(min = MinTouchTarget)) {
                    Text("Delete pin", color = HoloTheme.colors.danger)
                }
            }
        }
    }
}

/** e.g. "9 Dec 2026, 16:45", in the phone's language. */
internal fun formatDateTime(millis: Long): String =
    java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.MEDIUM, java.text.DateFormat.SHORT).format(java.util.Date(millis))

/** e.g. "16:45". */
internal fun formatTime(millis: Long): String =
    java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT).format(java.util.Date(millis))
