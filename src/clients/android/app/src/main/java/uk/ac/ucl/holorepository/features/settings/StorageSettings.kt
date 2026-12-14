package uk.ac.ucl.holorepository.features.settings

import android.text.format.Formatter
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import uk.ac.ucl.holorepository.application
import uk.ac.ucl.holorepository.core.data.ServerFileCache
import uk.ac.ucl.holorepository.ui.components.HoloCard
import uk.ac.ucl.holorepository.ui.components.SectionHeader
import uk.ac.ucl.holorepository.ui.theme.MinTouchTarget

/** The size of the downloaded scan files, and clearing them (Android only; iOS has no such setting). */
class StorageSettingsViewModel(private val files: ServerFileCache) : ViewModel() {
    private val _size = MutableStateFlow<Long?>(null)
    /** Bytes, or null until measured. */
    val size: StateFlow<Long?> = _size.asStateFlow()

    fun refresh() {
        viewModelScope.launch { _size.value = files.size() }
    }

    fun clear() {
        viewModelScope.launch {
            files.clear()
            _size.value = files.size()
        }
    }

    companion object {
        val Factory: ViewModelProvider.Factory = viewModelFactory {
            initializer { StorageSettingsViewModel(application().container.files) }
        }
    }
}

/** Settings' storage section: "Downloaded scan files" with their size, and "Clear cache". */
@Composable
fun StorageSettingsSection(viewModel: StorageSettingsViewModel = viewModel(factory = StorageSettingsViewModel.Factory)) {
    val size by viewModel.size.collectAsStateWithLifecycle()
    var confirming by rememberSaveable { mutableStateOf(false) }
    val context = LocalContext.current
    LaunchedEffect(viewModel) { viewModel.refresh() }

    SectionHeader("Storage")
    HoloCard {
        LabeledRow("Downloaded scan files", size?.let { Formatter.formatShortFileSize(context, it) } ?: "…")
        TextButton(
            onClick = { confirming = true },
            enabled = (size ?: 0) > 0,
            modifier = Modifier.heightIn(min = MinTouchTarget),
        ) { Text("Clear cache") }
    }
    SectionFooter("Scans download the first time you open them. Clearing frees space; they download again when opened.")

    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text("Clear downloaded scan files?") },
            text = { Text("They'll download again from the server the next time you open each scan.") },
            confirmButton = {
                TextButton(onClick = { confirming = false; viewModel.clear() }) { Text("Clear cache") }
            },
            dismissButton = { TextButton(onClick = { confirming = false }) { Text("Cancel") } },
        )
    }
}
