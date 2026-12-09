package uk.ac.ucl.holorepository.features.viewer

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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Place
import androidx.compose.material.icons.outlined.Straighten
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import uk.ac.ucl.holorepository.core.data.ScanAnnotations
import uk.ac.ucl.holorepository.core.data.ScanMeasurement
import uk.ac.ucl.holorepository.core.data.ScanPin
import uk.ac.ucl.holorepository.core.viewer.ViewerView
import uk.ac.ucl.holorepository.features.settings.SectionFooter
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.components.MessageState
import uk.ac.ucl.holorepository.ui.components.SectionHeader
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * The scan's pins and measurements, saved on this phone (iOS `AnnotationsSheet`). Tapping one shows it in the
 * viewer. Each row has Edit/Delete buttons (iOS swipes; there is no swipe here).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AnnotationsSheet(
    annotations: ScanAnnotations,
    structureName: (String) -> String,
    onShowPin: (ScanPin) -> Unit,
    onEditPin: (ScanPin) -> Unit,
    onDeletePin: (ScanPin) -> Unit,
    onShowMeasurement: (ScanMeasurement) -> Unit,
    onDeleteMeasurement: (ScanMeasurement) -> Unit,
    onClearMeasurements: () -> Unit,
    onDismiss: () -> Unit,
) {
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Row(Modifier.fillMaxWidth().padding(horizontal = Spacing.m), verticalAlignment = Alignment.CenterVertically) {
            Text("Pins and measurements", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                 modifier = Modifier.weight(1f))
            TextButton(onClick = onDismiss, modifier = Modifier.heightIn(min = MinTouchTarget)) { Text("Done") }
        }
        if (annotations.pins.isEmpty() && annotations.measurements.isEmpty()) {
            MessageState(
                Icons.Outlined.Place, "No pins or measurements",
                "On a slice, tap Add pin to add a note at the crosshair, or Measure and drag to measure a distance.",
                modifier = Modifier.padding(bottom = Spacing.xl),
            )
            return@ModalBottomSheet
        }
        LazyColumn(
            Modifier.fillMaxWidth().padding(horizontal = Spacing.m),
            verticalArrangement = Arrangement.spacedBy(Spacing.s),
        ) {
            if (annotations.pins.isNotEmpty()) {
                item { SectionHeader("Pins") }
                items(annotations.pins, key = { it.id }) { pin ->
                    PinRow(pin, details(pin, structureName), onShow = { onShowPin(pin) },
                           onEdit = { onEditPin(pin) }, onDelete = { onDeletePin(pin) })
                }
            }
            if (annotations.measurements.isNotEmpty()) {
                item {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.weight(1f)) { SectionHeader("Measurements") }
                        TextButton(onClick = onClearMeasurements, modifier = Modifier.heightIn(min = MinTouchTarget)) {
                            Text("Clear all", color = HoloTheme.colors.danger)
                        }
                    }
                }
                items(annotations.measurements, key = { it.id }) { measurement ->
                    MeasurementRow(measurement, onShow = { onShowMeasurement(measurement) },
                                   onDelete = { onDeleteMeasurement(measurement) })
                }
            }
            item {
                SectionFooter("Saved on this phone only. Not sent to the server or shown to the patient.")
                Box(Modifier.padding(bottom = Spacing.l))
            }
        }
    }
}

private fun viewName(value: String) = ViewerView.entries.firstOrNull { it.value == value }?.displayName ?: value

private fun details(pin: ScanPin, structureName: (String) -> String): String =
    listOfNotNull(pin.structureId?.let(structureName), viewName(pin.view), formatDateTime(pin.createdAt)).joinToString(" · ")

@Composable
private fun PinRow(pin: ScanPin, details: String, onShow: () -> Unit, onEdit: () -> Unit, onDelete: () -> Unit) {
    val note = pin.note.ifEmpty { "No note" }
    HoloCard {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.weight(1f).heightIn(min = MinTouchTarget)
                    .clickable(onClickLabel = "Show this pin in the viewer", onClick = onShow)
                    .semantics(mergeDescendants = true) { contentDescription = "Pin ${pin.number}. $note. $details" },
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Spacing.s),
            ) {
                Box(
                    Modifier.size(NumberSize).background(HoloTheme.colors.cardBorder, CircleShape),
                    contentAlignment = Alignment.Center,
                ) { Text("${pin.number}", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold) }
                Column(Modifier.weight(1f)) {
                    Text(note, style = MaterialTheme.typography.bodyLarge,
                         color = if (pin.note.isEmpty()) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface)
                    Text(details, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            IconButton(onClick = onEdit) { Icon(Icons.Outlined.Edit, contentDescription = "Edit pin ${pin.number}") }
            IconButton(onClick = onDelete) { Icon(Icons.Outlined.Delete, contentDescription = "Delete pin ${pin.number}") }
        }
    }
}

@Composable
private fun MeasurementRow(measurement: ScanMeasurement, onShow: () -> Unit, onDelete: () -> Unit) {
    val distance = "%.1f mm".format(measurement.line.distance)
    val details = "${viewName(measurement.view)} · ${formatTime(measurement.createdAt)}"
    HoloCard {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.weight(1f).heightIn(min = MinTouchTarget)
                    .clickable(onClickLabel = "Show the slice this was measured on", onClick = onShow)
                    .semantics(mergeDescendants = true) { contentDescription = "$distance. $details" },
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Spacing.s),
            ) {
                Icon(Icons.Outlined.Straighten, contentDescription = null)
                Text(distance, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
                Text(details, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            IconButton(onClick = onDelete) { Icon(Icons.Outlined.Delete, contentDescription = "Delete $distance measurement") }
        }
    }
}

private val NumberSize = 28.dp
