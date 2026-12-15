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
import uk.ac.ucl.holorepository.core.data.ScanAnnotationsStore
import uk.ac.ucl.holorepository.core.data.ScanMeasurement
import uk.ac.ucl.holorepository.core.data.ScanPin
import uk.ac.ucl.holorepository.core.data.ServerFileCache
import uk.ac.ucl.holorepository.core.data.ServerLabelCatalogue
import uk.ac.ucl.holorepository.core.data.ServerScanContent
import uk.ac.ucl.holorepository.core.data.ServerScanLoader
import uk.ac.ucl.holorepository.core.model.AppRole
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.model.StudyModel
import uk.ac.ucl.holorepository.core.viewer.CameraSide
import uk.ac.ucl.holorepository.core.viewer.ViewerBridge
import uk.ac.ucl.holorepository.core.viewer.WindowPreset
import uk.ac.ucl.holorepository.core.viewer.ViewerMeasurement
import uk.ac.ucl.holorepository.core.viewer.ViewerPin
import uk.ac.ucl.holorepository.core.viewer.ViewerTool
import uk.ac.ucl.holorepository.core.viewer.ViewerView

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
    private val files: ServerFileCache,
    /** Where pins and measurements are saved (`files/ScanAnnotations`). */
    annotationsDir: File,
    /** `PATCH /records/{id}`: (server address, record id, name). */
    private val renameOnServer: suspend (String, String, String) -> Unit = { _, _, _ -> },
    /** Patient: keeps the saved scan's name in step with the server's (record id, name). */
    private val onServerName: suspend (String, String?) -> Unit = { _, _ -> },
) : ViewModel() {
    /** The pin sheet: a new pin at the crosshair, or an existing one (as iOS `PinEditor`). */
    sealed interface PinEditor {
        data class New(val mm: List<Double>, val view: ViewerView, val structureId: String?) : PinEditor
        data class Edit(val pin: ScanPin) : PinEditor
    }

    /** The server file cache, served to the page as `server/<name>`. */
    val serverFilesDir: File get() = files.directory

    sealed interface Phase {
        /** Getting the record (patient's saved scan), downloading the model or separating organs. */
        data class Loading(val stage: ServerScanLoader.Stage?) : Phase
        data object Organs : Phase
        data object WholeModel : Phase
        data class Failed(val message: String) : Phase
    }

    /** The CT for the 2D views (doctor), downloaded the first time a slice view is chosen (as iOS). */
    sealed interface SliceState {
        data object NotStarted : SliceState
        /** The server has no CT for this record. */
        data object Unavailable : SliceState
        data class Downloading(val fraction: Double?) : SliceState
        /** Handed to the page, which is reading it. */
        data object Opening : SliceState
        data class Failed(val message: String) : SliceState
    }

    data class UiState(
        val phase: Phase = Phase.Loading(null),
        val view: ViewerView = ViewerView.ThreeD,
        val slices: SliceState = SliceState.NotStarted,
        /** Measure is on: one finger draws a line on the slice (doctor, 2D views). */
        val measuring: Boolean = false,
        /** The last distance measured on this visit, shown while measuring. */
        val lastMeasured: ViewerMeasurement? = null,
        /**
         * The organs, once split (null for the whole model): which are shown (all for the doctor, the main organs for
         * the patient, as iOS), their opacity and the highlighted one.
         */
        val organs: StudyViewerModel? = null,
        val pinEditor: PinEditor? = null,
        val showingAnnotations: Boolean = false,
        /** The doctor's Structures sheet is open. */
        val showingStructures: Boolean = false,
        /** Patient: "Show more" is on, so bones and muscles show too (as iOS's guided view). */
        val showingMore: Boolean = false,
        /** Bumped to make a new WebView after the page's renderer stopped. */
        val webViewKey: Int = 0,
        /** The slices' brightness and contrast (Display menu). */
        val windowPreset: WindowPreset = WindowPreset.SoftTissue,
        /** Organs coloured in on the slices; off shows the plain CT. */
        val showsColours: Boolean = true,
        /** The server's current name: given with Rename on this visit, or read when the scan loaded. */
        val name: String? = null,
        val savingName: Boolean = false,
        /** Why the server refused a rename. */
        val renameError: String? = null,
    ) {
        val hasModel: Boolean get() = phase == Phase.Organs || phase == Phase.WholeModel
        val studyModel: StudyModel? get() = organs?.studyModel
    }

    val bridge = ViewerBridge()
    /** Pins and measurements for this scan, saved on this phone only. */
    val annotations = ScanAnnotationsStore(ScanAnnotationsStore.file(annotationsDir, target.serverAddress, target.recordId))
    /** A point to show once the CT is loaded (from the list), with its exact slice when known. */
    private var pendingGoTo: Pair<List<Double>, Double?>? = null

    private val _state = MutableStateFlow(UiState())
    val state: StateFlow<UiState> = _state.asStateFlow()

    private val content = MutableStateFlow<ServerScanContent?>(null)
    private var record: ApiRecord? = null
    /** What was last passed to `loadSlices`, to pass again to a new page. */
    private var slicesSent: Triple<String, String?, Map<String, Int>>? = null
    private var slicesJob: Job? = null
    /** The page that was last sent the scan. */
    private var shownOnPage = -1
    private var loadJob: Job? = null
    private var replayJob: Job? = null

    /** Called with each new measurement (the screen announces it). */
    var onMeasured: ((ViewerMeasurement) -> Unit)? = null

    /** True after [close], until the screen shows again. */
    private var closed = true

    init {
        bridge.onMeasured = { measurement ->
            _state.update { it.copy(lastMeasured = measurement) }
            viewModelScope.launch { annotations.addMeasurement(measurement, state.value.view) }
            onMeasured?.invoke(measurement)
        }
        bridge.onPinTapped = { id -> annotations.pin(id)?.let { pin -> _state.update { it.copy(pinEditor = PinEditor.Edit(pin)) } } }
        viewModelScope.launch {
            annotations.load()
            // The page shows the pins in 3D and on the slices through them.
            annotations.annotations.map { it.pins }.distinctUntilChanged().collect { bridge.setPins(viewerPins()) }
        }
        viewModelScope.launch {
            // NiiVue places measurements once the CT is loaded; they're sent again whenever they change.
            combine(annotations.annotations.map { it.measurements }.distinctUntilChanged(),
                    bridge.state.map { it.slicesLoaded }.distinctUntilChanged()) { list, loaded -> list to loaded }
                .collect { (list, loaded) ->
                    if (!loaded) return@collect
                    bridge.setMeasurements(list.map { it.line })
                    applyPendingGoTo()
                }
        }
        start()
    }

    /** Loads the scan when the screen shows: the first time, and again after [close]. Turning the phone keeps it. */
    fun start() {
        if (!closed) return
        closed = false
        replayJob = viewModelScope.launch { replayOnNewPages() }
        load()
    }

    fun retry() = load()

    /** The screen closed: stop downloading and splitting. */
    fun close() {
        closed = true
        loadJob?.cancel()
        replayJob?.cancel()
        slicesJob?.cancel()
        // A stopped CT download starts again when the view is chosen next time.
        if (state.value.slices is SliceState.Downloading) _state.update { it.copy(slices = SliceState.NotStarted) }
    }

    /** Shows the meshes in 3D, or one CT slice (downloading the CT the first time). */
    fun setView(view: ViewerView) {
        if (view == state.value.view) return
        _state.update { it.copy(view = view) }
        bridge.setView(view)
        if (!view.isSlice) setMeasuring(false)
        if (view.needsCt && state.value.slices == SliceState.NotStarted) loadSlices()
    }

    /** Brightness and contrast for the slices. */
    fun setWindow(preset: WindowPreset) {
        _state.update { it.copy(windowPreset = preset) }
        bridge.setWindow(preset)
    }

    /** Organ colours on the slices, or the plain CT. */
    fun setShowsColours(on: Boolean) {
        _state.update { it.copy(showsColours = on) }
        bridge.setLabelOpacity(if (on) null else 0.0)
    }

    /** Turns the 3D model to look from one side. */
    fun lookFrom(side: CameraSide) {
        bridge.setCamera(side)
        onAnnounce?.invoke("Looking from ${side.spokenName}")
    }

    /** `PATCH /records/{id}` on the scan's server (doctor's top bar). */
    fun rename(text: String) {
        val name = ApiRecord.validName(text) ?: return _state.update { it.copy(renameError = HoloServerError.InvalidName().message) }
        _state.update { it.copy(savingName = true) }
        viewModelScope.launch {
            try {
                renameOnServer(target.serverAddress, target.recordId, name)
                _state.update { it.copy(name = name) }
                onAnnounce?.invoke("Renamed to $name")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _state.update { it.copy(renameError = e.message ?: "The server couldn't answer. Try again in a moment.") }
            } finally {
                _state.update { it.copy(savingName = false) }
            }
        }
    }

    fun dismissRenameError() = _state.update { it.copy(renameError = null) }

    /** The title: the server's current name, else what the screen was opened with. */
    val title: String get() = state.value.name?.takeIf { it.isNotBlank() } ?: target.title

    /** The page's last tap already handled (a new composition, e.g. after turning the phone, doesn't redo it). */
    private var handledTap = 0

    /** A structure tapped in 3D ([tapCount] from the page): opens the Structures sheet at it (doctor, as iOS). */
    fun findTapped(tapCount: Int, id: String?) {
        if (tapCount <= handledTap) return
        handledTap = tapCount
        val organs = state.value.organs ?: return
        if (state.value.view != ViewerView.ThreeD || isPatient || organs.structure(id) == null) return
        organs.focus(id)
        showStructures(true)
    }

    fun setSlicePosition(value: Double) = bridge.setSlicePosition(value)

    /** Opens the pin sheet for a new pin at the crosshair (on a slice). */
    fun addPin() {
        val mm = bridge.state.value.crosshairMm ?: return
        if (!state.value.view.isSlice) return
        setMeasuring(false)
        _state.update { it.copy(pinEditor = PinEditor.New(mm, it.view, bridge.state.value.crosshairStructureId)) }
    }

    fun editPin(pin: ScanPin) = _state.update { it.copy(pinEditor = PinEditor.Edit(pin), showingAnnotations = false) }

    fun dismissPinEditor() = _state.update { it.copy(pinEditor = null) }

    /** Saves the open pin sheet's note: a new pin, or the edited one. Returns the new pin's number to announce. */
    fun savePin(note: String) {
        val editor = state.value.pinEditor ?: return
        dismissPinEditor()
        viewModelScope.launch {
            when (editor) {
                is PinEditor.New -> {
                    val pin = annotations.addPin(editor.mm, editor.view, note, editor.structureId)
                    onAnnounce?.invoke("Pin ${pin.number} added")
                }
                is PinEditor.Edit -> annotations.updateNote(editor.pin, note)
            }
        }
    }

    fun deletePin(pin: ScanPin) {
        if ((state.value.pinEditor as? PinEditor.Edit)?.pin?.id == pin.id) dismissPinEditor()
        viewModelScope.launch { annotations.remove(pin) }
    }

    fun deleteMeasurement(measurement: ScanMeasurement) = viewModelScope.launch { annotations.remove(measurement) }

    fun clearMeasurements() = viewModelScope.launch { annotations.removeAllMeasurements() }

    fun showAnnotations(show: Boolean) = _state.update { it.copy(showingAnnotations = show) }

    /** Patient: everything in the scan, or back to the main organs. */
    fun setShowingMore(on: Boolean) {
        val organs = state.value.organs ?: return
        _state.update { it.copy(showingMore = on) }
        if (on) organs.showAll() else organs.showRelevant()
    }

    fun showStructures(show: Boolean) = _state.update { it.copy(showingStructures = show && it.organs != null) }

    /** Shows a pin: on the slice view it was placed on if 3D is showing, else on the current view's slice. */
    fun show(pin: ScanPin) {
        val pinView = ViewerView.entries.firstOrNull { it.value == pin.view }
        if (!state.value.view.isSlice && pinView != null && pinView.isSlice) setView(pinView)
        goTo(pin.mm, null)
    }

    /** Shows a measurement on the view and slice it was made on (NiiVue draws it only there). */
    fun show(measurement: ScanMeasurement) {
        ViewerView.entries.firstOrNull { it.value == measurement.view }?.takeIf { it.isSlice }?.let(::setView)
        val start = measurement.line.startMM
        val end = measurement.line.endMM
        goTo(List(3) { (start[it] + end[it]) / 2 }, measurement.line.slicePosition)
    }

    /** Display name for a structure id, e.g. "right kidney" → "Right kidney". */
    fun structureName(id: String): String =
        state.value.studyModel?.structures?.firstOrNull { it.id == id }?.name ?: ServerLabelCatalogue.displayName(id)

    /** Called with text for TalkBack to read (e.g. "Pin 2 added"). */
    var onAnnounce: ((String) -> Unit)? = null

    private fun goTo(mm: List<Double>, slicePosition: Double?) {
        pendingGoTo = mm to slicePosition
        if (bridge.state.value.slicesLoaded) applyPendingGoTo()
    }

    private fun applyPendingGoTo() {
        val (mm, position) = pendingGoTo ?: return
        pendingGoTo = null
        bridge.goTo(mm)
        position?.let(bridge::setSlicePosition)
    }

    /** The doctor's pins; the patient's view has none (as iOS's guided view). */
    private fun viewerPins() =
        if (isPatient) emptyList() else annotations.annotations.value.pins.map { ViewerPin(it.id, it.number, it.mm) }

    /** Turns Measure on or off. The page captures the drag and NiiVue draws the line with its length. */
    fun setMeasuring(on: Boolean) {
        if (on == state.value.measuring) return
        _state.update { it.copy(measuring = on) }
        bridge.setTool(if (on) ViewerTool.Measure else ViewerTool.None)
    }

    /** Try again after the CT couldn't be downloaded or shown. */
    fun retrySlices() {
        _state.update { it.copy(slices = SliceState.NotStarted) }
        loadSlices()
    }

    fun resetView() = bridge.resetView()

    /** The page's renderer stopped (e.g. out of memory): show an error, and make a new WebView on Try again. */
    fun rendererGone() {
        _state.update { it.copy(phase = Phase.Failed(stoppedMessage)) }
    }

    /** The structure last tapped in 3D, if it's showing. */
    fun tapped(id: String?): Structure? {
        val organs = state.value.organs ?: return null
        return organs.structure(id)?.takeIf(organs::isVisible)
    }

    private fun load() {
        loadJob?.cancel()
        slicesJob?.cancel()
        content.value = null
        slicesSent = null
        shownOnPage = -1
        _state.update {
            // After the renderer stopped, a new WebView (and page) is needed.
            val newPage = it.phase == Phase.Failed(stoppedMessage)
            UiState(phase = Phase.Loading(null), view = it.view, lastMeasured = it.lastMeasured,
                    webViewKey = it.webViewKey + if (newPage) 1 else 0, windowPreset = it.windowPreset,
                    showsColours = it.showsColours, name = it.name)
        }
        loadJob = viewModelScope.launch {
            try {
                val address = ServerAddress.parse(target.serverAddress) ?: return@launch fail(invalidAddress)
                val record = target.record ?: records(target.serverAddress).firstOrNull { it.id == target.recordId }
                    ?: return@launch fail(notFound)
                this@ServerScanViewerViewModel.record = record
                _state.update { it.copy(name = record.name) }
                if (isPatient) onServerName(record.id, record.name)
                val loaded = loader.load(record, address) { stage -> _state.update { it.copy(phase = Phase.Loading(stage)) } }
                when (loaded) {
                    is ServerScanContent.Organs -> {
                        val organs = StudyViewerModel(loaded.organs.studyModel, bridge, showingRelevantOnly = isPatient)
                        _state.update { it.copy(phase = Phase.Organs, organs = organs) }
                    }
                    is ServerScanContent.WholeModel -> _state.update { it.copy(phase = Phase.WholeModel) }
                }
                content.value = loaded
                // A new scan starts in the page's current view; load the CT if a slice view is showing.
                if (state.value.view.needsCt) loadSlices()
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
            is ServerScanContent.Organs -> {
                val organs = state.value.organs
                bridge.loadCase(
                    caseId = target.recordId,
                    structures = content.organs.studyModel.structures,
                    visibleIds = organs?.orderedVisibleIds.orEmpty(),
                    meshNames = content.organs.meshNames,
                    texturedIds = content.organs.texturedIDs.toSet(),
                )
                organs?.sendAfterLoad()
            }
            is ServerScanContent.WholeModel -> bridge.loadServerMesh(target.recordId, content.meshName)
        }
        // Pins saved on this phone for this scan (the page clears them when a case loads).
        bridge.setPins(viewerPins())
        bridge.setView(state.value.view)
        bridge.setWindow(state.value.windowPreset)
        bridge.setLabelOpacity(if (state.value.showsColours) null else 0.0)
        if (state.value.measuring) bridge.setTool(ViewerTool.Measure)
        slicesSent?.let { (ct, labels, values) -> bridge.loadSlices(ct, labels, values) }
    }

    /**
     * Downloads the CT (and, if the organs were separated, uses the label map already downloaded) and hands both to
     * the page, as iOS `loadSlices`.
     */
    private fun loadSlices() {
        val record = record ?: return // after the scan loads
        val ct = record.ct ?: return _state.update { it.copy(slices = SliceState.Unavailable) }
        val address = ServerAddress.parse(target.serverAddress)
            ?: return _state.update { it.copy(slices = SliceState.Failed(HoloServerError.InvalidAddress().message!!)) }
        slicesJob?.cancel()
        _state.update { it.copy(slices = SliceState.Downloading(0.0)) }
        slicesJob = viewModelScope.launch {
            try {
                val ctName = download(address, ct.id) { fraction -> _state.update { it.copy(slices = SliceState.Downloading(fraction)) } }
                val organs = (content.value as? ServerScanContent.Organs)?.organs
                val labels = record.labelMap
                val sent = if (organs != null && labels != null) {
                    // Kept gzipped (about 50 times smaller); NiiVue reads it as it is.
                    Triple(ctName, download(address, labels.id, "nii.gz", keepGzip = true), organs.labelValues)
                } else {
                    Triple(ctName, null, emptyMap())
                }
                _state.update { it.copy(slices = SliceState.Opening) }
                slicesSent = sent
                bridge.loadSlices(sent.first, sent.second, sent.third)
            } catch (e: CancellationException) {
                throw e
            } catch (e: HoloServerError) {
                _state.update { it.copy(slices = SliceState.Failed(e.message!!)) }
            }
        }
    }

    /** Downloads a server file once and returns its name in the cache. */
    private suspend fun download(
        address: ServerAddress,
        id: String,
        extension: String = "nii",
        keepGzip: Boolean = false,
        onProgress: (Double?) -> Unit = {},
    ): String {
        var name: String? = null
        files.download(address, id, extension, keepGzip).collect {
            when (it) {
                is ServerFileCache.Download.Progress -> onProgress(it.fraction)
                is ServerFileCache.Download.Done -> name = it.name
            }
        }
        return name ?: throw HoloServerError.FileNotFound()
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
        is HoloServerError.ScanDeleted -> "This scan has been deleted from the hospital's computer. Ask your doctor about it."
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
                ServerScanViewerViewModel(
                    target, container.scanLoader, container.server::records, container.files, container.annotationsDir,
                    renameOnServer = container.server::rename,
                    onServerName = container.openedScans::updateName,
                )
            }
        }
    }
}
