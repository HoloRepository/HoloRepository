package uk.ac.ucl.holorepository.features.settings

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import uk.ac.ucl.holorepository.application
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.data.ServerRepository

/** The server address in Settings: change it, and check the server answers. */
class ServerSettingsViewModel(private val server: ServerRepository) : ViewModel() {
    sealed interface TestResult {
        data object Running : TestResult
        data class Success(val scanCount: Int) : TestResult
        data class Failure(val message: String) : TestResult
    }

    val address: StateFlow<String> =
        server.address.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), ServerAddress.DEFAULT)

    private val _test = MutableStateFlow<TestResult?>(null)
    /** The last "Test connection", or null since the address last changed. */
    val test: StateFlow<TestResult?> = _test.asStateFlow()
    private var testing: Job? = null

    /** Saves a valid address. Returns false (and saves nothing) for an invalid one. */
    fun save(text: String): Boolean {
        val address = ServerAddress.parse(text) ?: return false
        testing?.cancel()
        _test.value = null
        viewModelScope.launch { server.setAddress(address) }
        return true
    }

    /** `GET /records` on the saved address. */
    fun testConnection() {
        testing?.cancel()
        _test.value = TestResult.Running
        testing = viewModelScope.launch {
            _test.value = try {
                TestResult.Success(server.records(address.value).size)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                TestResult.Failure(e.message ?: "The server couldn't answer. Try again in a moment.")
            }
        }
    }

    companion object {
        val Factory: ViewModelProvider.Factory = viewModelFactory {
            initializer { ServerSettingsViewModel(application().container.server) }
        }
    }
}
