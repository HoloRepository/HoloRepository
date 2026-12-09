package uk.ac.ucl.holorepository.features.viewer

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import uk.ac.ucl.holorepository.application
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloServerError
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.data.ServerScanContent
import uk.ac.ucl.holorepository.core.data.ServerScanLoader
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.model.StudyModel
import uk.ac.ucl.holorepository.core.viewer.ViewerBridge

/** The scan a viewer shows. `record` is null for a patient's saved scan: it is looked up on its server. */
data class ViewerTarget(
    val recordId: String,
    val title: String,
    val serverAddress: String,
    val record: ApiRecord?,
    val role: AppRole,
)

/**
 * One opened server scan in the viewer (iOS `ServerScanViewerView` for the doctor, `GuidedViewerView` for the
 * patient): downloads and splits it, sends it to the page, and keeps what the page reports.
 */
class ServerScanViewerViewModel(
    val target: ViewerTarget,
    private val loader: ServerScanLoader,
    private val records: suspend (String) -> List<ApiRecord>,
    /** The server file cache, served to the page as `server/<name>`. */
    val serverFilesDir: File,
) : ViewModel() {
    sealed interface Phase {
        /** Getting the record (patient's saved scan), downloading the model or separating organs. */
        data class Loading(val stage: ServerScanLoader.Stage?) : Phase
        data object Organs : Phase
        data object WholeModel : Phase
        data class Failed(val message: String) : Phase
    }

    data class UiState(
        val phase: Phase = Phase.Loading(null),
        /** The organs, once split (null for the whole model). */
        val studyModel: StudyModel? = null,
        /** Structures shown in 3D: all for the doctor, the main organs for the patient (as iOS). */
        val visibleIds: List<String> = emptyList(),
        /** Bumped to make a new WebView after the page's renderer stopped. */
        val webViewKey: Int = 0,
    ) {
        val hasModel: Boolean get() = phase == Phase.Organs || phase == Phase.WholeModel
    }

    val bridge = ViewerBridge()

    private val _state = MutableStateFlow(UiState())
    val state: StateFlow<UiState> = _state.asStateFlow()

    private val content = MutableStateFlow<ServerScanContent?>(null)
    /** The page that was last sent the scan. */
    private var shownOnPage = -1
    private var loadJob: Job? = null
    private var replayJob: Job? = null

    init {
        start()
    }

    /** Loads the scan; again after [close] when the screen comes back. */
    fun start() {
        if (loadJob?.isActive == true) return
        if (replayJob?.isActive != true) replayJob = viewModelScope.launch { replayOnNewPages() }
        load()
    }

    fun retry() = load()

    /** The screen closed: stop downloading and splitting. */
    fun close() {
        loadJob?.cancel()
        replayJob?.cancel()
    }

    fun resetView() = bridge.resetView()

    /** The page's renderer stopped (e.g. out of memory): show an error, and make a new WebView on Try again. */
    fun rendererGone() {
        _state.update { it.copy(phase = Phase.Failed(stoppedMessage)) }
    }

    /** The structure last tapped in 3D, if it's showing. */
    fun tapped(id: String?): Structure? =
        id?.takeIf { it in state.value.visibleIds }?.let { tapped -> state.value.studyModel?.structures?.firstOrNull { it.id == tapped } }

    private fun load() {
        loadJob?.cancel()
        content.value = null
        shownOnPage = -1
        _state.update {
            // After the renderer stopped, a new WebView (and page) is needed.
            val newPage = it.phase == Phase.Failed(stoppedMessage)
            UiState(phase = Phase.Loading(null), webViewKey = it.webViewKey + if (newPage) 1 else 0)
        }
        loadJob = viewModelScope.launch {
            try {
                val address = ServerAddress.parse(target.serverAddress) ?: return@launch fail(invalidAddress)
                val record = target.record ?: records(target.serverAddress).firstOrNull { it.id == target.recordId }
                    ?: return@launch fail(notFound)
                val loaded = loader.load(record, address) { stage -> _state.update { it.copy(phase = Phase.Loading(stage)) } }
                when (loaded) {
                    is ServerScanContent.Organs -> {
                        val model = loaded.organs.studyModel
                        val visible = if (target.role == AppRole.Patient) model.relevantStructureIds
                                      else model.structures.map { it.id }
                        _state.update { it.copy(phase = Phase.Organs, studyModel = model, visibleIds = visible) }
                    }
                    is ServerScanContent.WholeModel -> _state.update { it.copy(phase = Phase.WholeModel) }
                }
                content.value = loaded
            } catch (e: CancellationException) {
                throw e
            } catch (e: HoloServerError) {
                fail(message(e))
            } catch (e: Exception) {
                fail(if (target.role == AppRole.Patient) "Something went wrong getting your scan. Try again in a moment."
                     else "The scan couldn't be opened (${e.message ?: e::class.simpleName}). Try again in a moment.")
            }
        }
    }

    /** Sends the scan to each new page once it's ready (the first, and a new one after rotation). */
    private suspend fun replayOnNewPages() {
        combine(bridge.state.map { it.isReady to it.page }.distinctUntilChanged(), content) { page, content -> page to content }
            .collect { (page, content) ->
                val (ready, number) = page
                if (!ready || content == null || number == shownOnPage) return@collect
                shownOnPage = number
                send(content)
            }
    }

    private fun send(content: ServerScanContent) {
        when (content) {
            is ServerScanContent.Organs -> bridge.loadCase(
                caseId = target.recordId,
                structures = content.organs.studyModel.structures,
                visibleIds = state.value.visibleIds,
                meshNames = content.organs.meshNames,
            )
            is ServerScanContent.WholeModel -> bridge.loadServerMesh(target.recordId, content.meshName)
        }
    }

    private fun fail(message: String) = _state.update { it.copy(phase = Phase.Failed(message)) }

    private val isPatient get() = target.role == AppRole.Patient

    private val invalidAddress get() =
        if (isPatient) "This scan's link isn't valid. Ask your doctor for a new QR code." else HoloServerError.InvalidAddress().message!!

    private val notFound get() =
        if (isPatient) "This scan isn't available any more. Ask your doctor for a new QR code."
        else "The server at ${target.serverAddress} doesn't have this scan. It may have been deleted."

    private val stoppedMessage get() =
        if (isPatient) "Your phone couldn't draw the 3D picture." else "The 3D view stopped (the phone may be low on memory)."

    /** The iOS wording: the error's own text for the doctor, plain words for the patient. */
    private fun message(e: HoloServerError): String = if (isPatient) when (e) {
        is HoloServerError.Unreachable ->
            "We can't reach the hospital's computer right now. Check you're on the same Wi-Fi as your doctor's computer, then try again."
        is HoloServerError.FileNotFound -> "The 3D picture for this scan isn't available. Ask your doctor about it."
        else -> "Something went wrong getting your scan. Try again in a moment."
    } else when (e) {
        is HoloServerError.Unreachable -> "${e.message}\n\nServer: ${target.serverAddress}"
        else -> e.message!!
    }

    companion object {
        fun factory(target: ViewerTarget): ViewModelProvider.Factory = viewModelFactory {
            initializer {
                val container = application().container
                ServerScanViewerViewModel(target, container.scanLoader, container.server::records, container.files.directory)
            }
        }
    }
}
