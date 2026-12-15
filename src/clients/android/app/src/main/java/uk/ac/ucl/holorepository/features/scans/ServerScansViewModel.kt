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
import java.io.File
import kotlinx.coroutines.withContext
import kotlinx.coroutines.Dispatchers
import uk.ac.ucl.holorepository.application
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloServerError
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.data.ScanAnnotationsStore
import uk.ac.ucl.holorepository.core.data.ServerFileCache
import uk.ac.ucl.holorepository.core.data.ServerRepository

/** The doctor's Scans tab: the server's records, renamed and deleted on the server, and whether the server answers
 *  (as iOS `ServerScansModel`). */
class ServerScansViewModel(
    private val server: ServerRepository,
    private val files: ServerFileCache? = null,
    private val annotationsDir: File? = null,
) : ViewModel() {
    /** Whether the server answered the last check: the dot at the top of the list. */
    sealed interface Status {
        data object Checking : Status
        data object Reachable : Status
        data class Unreachable(val message: String) : Status
    }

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
        val status: Status = Status.Checking,
        /** Records being renamed or deleted, shown with a spinner. */
        val busyIds: Set<String> = emptySet(),
        /** A rename or delete the server refused: a title and the reason. */
        val failure: Pair<String, String>? = null,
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
                _state.update { it.copy(address = address, content = Content.Loading, status = Status.Checking) }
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
            val status = if (content is Content.Failed) Status.Unreachable(content.message) else Status.Reachable
            _state.update { it.copy(content = content, refreshing = false, status = status) }
        }
    }

    /** Checks the server again (every [CHECK_INTERVAL_MS] while the tab shows). A list on screen is updated, and kept
     *  if the server doesn't answer: only the dot changes. */
    suspend fun check() {
        if (loading?.isActive == true) return
        val address = _state.value.address
        try {
            val records = server.records(address)
            _state.update {
                if (it.address != address) it
                else it.copy(status = Status.Reachable,
                             content = if (it.content is Content.Loaded) Content.Loaded(records) else it.content)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            _state.update { if (it.address != address) it else it.copy(status = Status.Unreachable(e.message ?: "")) }
        }
    }

    /** `PATCH /records/{id}`. The list shows the new name at once; a scan the server no longer has leaves it. */
    fun rename(record: ApiRecord, text: String) {
        val name = ApiRecord.validName(text)
        if (name == null) {
            fail("Can't rename this scan", HoloServerError.InvalidName())
            return
        }
        change(record, "Can't rename this scan") { address ->
            try {
                server.rename(address, record.id, name)
                updateRecords { list -> list.map { if (it.id == record.id) it.copy(name = name) else it } }
            } catch (e: HoloServerError.ScanDeleted) {
                updateRecords { list -> list.filter { it.id != record.id } }
                throw e
            }
        }
    }

    /** `DELETE /records/{id}`, then removes the scan from the list and its files, pins and measurements from this
     *  phone. A scan the server had already deleted is treated the same. */
    fun delete(record: ApiRecord) = change(record, "Can't delete this scan") { address ->
        try {
            server.delete(address, record.id)
        } catch (e: HoloServerError.ScanDeleted) {
            // Already gone: tidy up as if it had been deleted here.
        }
        updateRecords { list -> list.filter { it.id != record.id } }
        ServerAddress.parse(address)?.let { files?.removeFiles(it, record.id) }
        annotationsDir?.let { dir ->
            withContext(Dispatchers.IO) { ScanAnnotationsStore.file(dir, address, record.id)?.delete() }
        }
    }

    fun dismissFailure() = _state.update { it.copy(failure = null) }

    private fun change(record: ApiRecord, title: String, block: suspend (address: String) -> Unit) {
        val address = _state.value.address
        _state.update { it.copy(busyIds = it.busyIds + record.id) }
        viewModelScope.launch {
            try {
                block(address)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                fail(title, e)
            } finally {
                _state.update { it.copy(busyIds = it.busyIds - record.id) }
            }
        }
    }

    private fun fail(title: String, error: Exception) = _state.update {
        it.copy(failure = title to (error.message ?: "The server couldn't answer. Try again in a moment."))
    }

    private fun updateRecords(change: (List<ApiRecord>) -> List<ApiRecord>) = _state.update {
        val content = it.content as? Content.Loaded ?: return@update it
        it.copy(content = Content.Loaded(change(content.records)))
    }

    companion object {
        /** How often the server is checked while the Scans tab shows. */
        const val CHECK_INTERVAL_MS = 30_000L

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
            add(if (record.texturedMesh != null) "Ready to view" else "No 3D model")
        }.joinToString(" · ")

        val Factory: ViewModelProvider.Factory = viewModelFactory {
            initializer {
                val container = application().container
                ServerScansViewModel(container.server, container.files, container.annotationsDir)
            }
        }
    }
}
