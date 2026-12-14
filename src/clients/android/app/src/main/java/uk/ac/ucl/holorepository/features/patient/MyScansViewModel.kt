package uk.ac.ucl.holorepository.features.patient

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import uk.ac.ucl.holorepository.application
import uk.ac.ucl.holorepository.core.data.OpenedScansStore
import uk.ac.ucl.holorepository.core.model.OpenedScan

/** The patient's scans saved on this phone. */
class MyScansViewModel(private val store: OpenedScansStore) : ViewModel() {
    /** Null until the saved list has been read. */
    val scans: StateFlow<List<OpenedScan>?> =
        store.scans.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    fun remove(scan: OpenedScan) {
        viewModelScope.launch { store.remove(scan.recordId) }
    }

    companion object {
        val Factory: ViewModelProvider.Factory = viewModelFactory {
            initializer { MyScansViewModel(application().container.openedScans) }
        }
    }
}
