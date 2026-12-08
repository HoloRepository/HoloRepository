package uk.ac.ucl.holorepository

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import uk.ac.ucl.holorepository.core.data.SettingsRepository
import uk.ac.ucl.holorepository.core.model.AppRole

/** The saved role, read once at start (`Loading` until then, so the role picker doesn't flash up). */
sealed interface RoleState {
    data object Loading : RoleState
    data class Ready(val role: AppRole?) : RoleState
}

class AppViewModel(private val settings: SettingsRepository) : ViewModel() {
    val role: StateFlow<RoleState> = settings.role
        .map<AppRole?, RoleState> { RoleState.Ready(it) }
        .stateIn(viewModelScope, SharingStarted.Eagerly, RoleState.Loading)

    /** `null` goes back to the role picker. */
    fun setRole(role: AppRole?) {
        viewModelScope.launch { settings.setRole(role) }
    }

    companion object {
        val Factory: ViewModelProvider.Factory = viewModelFactory {
            initializer { AppViewModel(application().container.settings) }
        }
    }
}
