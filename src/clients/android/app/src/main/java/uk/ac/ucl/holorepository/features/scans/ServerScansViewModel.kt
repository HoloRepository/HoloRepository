package uk.ac.ucl.holorepository.features.scans

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import uk.ac.ucl.holorepository.application
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.data.ServerRepository

/** The doctor's Scans tab: the server's records (as iOS `ServerScansModel`). */
class ServerScansViewModel(private val server: ServerRepository) : ViewModel() {
    sealed interface Content {
        data object Loading : Content
        data class Loaded(val records: List<ApiRecord>) : Content
        data class Failed(val message: String) : Content
    }

    data class UiState(
        val address: String = "",
        val content: Content = Content.Loading,
        /** A pull to refresh is running; the list stays on screen meanwhile. */
        val refreshing: Boolean = false,
        val query: String = "",
    ) {
        /** The records shown for the search, or null while there is no list. */
        val shown: List<ApiRecord>? get() = (content as? Content.Loaded)?.records?.let { filter(it, query) }
    }

    private val _state = MutableStateFlow(UiState())
    val state: StateFlow<UiState> = _state.asStateFlow()
    private var loading: Job? = null

    init {
        // Loads again whenever the address in Settings changes.
        viewModelScope.launch {
            server.address.distinctUntilChanged().collect { address ->
                _state.update { it.copy(address = address, content = Content.Loading) }
                load()
            }
        }
    }

    fun setQuery(query: String) = _state.update { it.copy(query = query) }

    /** Pull to refresh, Try again and Refresh. Keeps the list on screen while it reloads. */
    fun refresh() = load()

    private fun load() {
        loading?.cancel()
        loading = viewModelScope.launch {
            val address = _state.value.address
            val keepList = _state.value.content is Content.Loaded
            _state.update { it.copy(refreshing = keepList, content = if (keepList) it.content else Content.Loading) }
            val content = try {
                Content.Loaded(server.records(address))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Content.Failed(e.message ?: "The server couldn't answer. Try again in a moment.")
            }
            _state.update { it.copy(content = content, refreshing = false) }
        }
    }

    companion object {
        /** Records whose name or id contains every word of `query`; all of them for an empty query. */
        fun filter(records: List<ApiRecord>, query: String): List<ApiRecord> {
            val words = query.lowercase().split(" ").filter { it.isNotEmpty() }
            if (words.isEmpty()) return records
            return records.filter { record ->
                val text = "${record.name ?: ""} ${record.id}".lowercase()
                words.all { text.contains(it) }
            }
        }

        /** A row's second line, e.g. "Newest · Ready to view" (as iOS `rowDetail`). */
        fun detail(record: ApiRecord, isNewest: Boolean): String = buildList {
            if (isNewest) add("Newest")
            if (record.name != null) add(record.shortId)
            add(if (record.colouredMesh != null) "Ready to view" else "No 3D model")
        }.joinToString(" · ")

        val Factory: ViewModelProvider.Factory = viewModelFactory {
            initializer { ServerScansViewModel(application().container.server) }
        }
    }
}
