package uk.ac.ucl.holorepository.features.qr

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import uk.ac.ucl.holorepository.features.qr.LinksViewModel.Source
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import uk.ac.ucl.holorepository.ui.theme.Radius
import uk.ac.ucl.holorepository.ui.theme.Spacing

/**
 * Shown over the whole app while a link opens, and when it can't be opened (as the iOS progress overlays and the
 * "Can't open this link" / "Can't open this scan" alerts).
 */
@Composable
fun LinkDialogs(state: LinksViewModel.UiState, onDismissError: () -> Unit) {
    state.opening?.let { source ->
        Dialog(onDismissRequest = {}, properties = DialogProperties(dismissOnBackPress = false,
                                                                     dismissOnClickOutside = false)) {
            Surface(shape = RoundedCornerShape(Radius.card), color = HoloTheme.colors.card) {
                Row(
                    Modifier.padding(Spacing.l).semantics { liveRegion = LiveRegionMode.Polite },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(Spacing.m),
                ) {
                    CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 3.dp)
                    Text(if (source == Source.ScanQr) "Finding the scan…" else "Opening the scan…",
                         style = MaterialTheme.typography.bodyLarge)
                }
            }
        }
    }
    state.error?.let { error ->
        AlertDialog(
            onDismissRequest = onDismissError,
            title = { Text(error.title) },
            text = { Text(error.message) },
            confirmButton = { TextButton(onClick = onDismissError) { Text("OK") } },
        )
    }
}
