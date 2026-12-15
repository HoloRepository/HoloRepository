package uk.ac.ucl.holorepository.core.viewer

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerialName
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.model.StructureGroup

/**
 * The only way the app talks to the shared web viewer (holo_viewer.html), as iOS `ViewerBridge`.
 *
 * App → page: `HoloViewer.loadCase(case)`, `setVisible(ids)`, `resetView()`, `setOpacity(group, value)`,
 * `setStructureOpacity(id, value)`, `loadSlices(slices)`, `setView(view)`, `setSlicePosition(value)`, `highlight(id)`,
 * `setTool(tool)`, `setMeasurements(list)`, `setPins(pins)`, `goTo(mm)`, `setWindow(min, max)`,
 * `setLabelOpacity(value)`, `setCamera(side)`.
 * Page → app: [ViewerMessage]. Calls made before the page reports "ready" are queued and sent in order once it does.
 * Use it on the main thread; `ViewerWebView` delivers page messages there.
 */
class ViewerBridge(
    private val log: (String) -> Unit = { android.util.Log.w("ViewerBridge", it) },
) {
    /** What the page has reported. */
    data class State(
        val isReady: Boolean = false,
        /** Counts the pages attached; a new page (e.g. after rotation) has to be sent the scan again. */
        val page: Int = 0,
        /** The structure last tapped, or null after tapping empty space. */
        val tappedStructureId: String? = null,
        /** Goes up with every tap the page reports, so tapping the same structure again is seen too. */
        val tapCount: Int = 0,
        /** The id of the case the page last finished loading. */
        val loadedCaseId: String? = null,
        /** Why the page couldn't show the last case's meshes, if it couldn't. */
        val loadError: String? = null,
        /** The CT and label map are loaded for the 2D views. */
        val slicesLoaded: Boolean = false,
        /** Why the page couldn't show the CT, if it couldn't. */
        val slicesError: String? = null,
        /** The 2D view's slice, 0...1 through the scan. */
        val slicePosition: Double = 0.5,
        /** The 2D views' crosshair in the scan's millimetres (RAS), once the CT is loaded. */
        val crosshairMm: List<Double>? = null,
        /** The structure under the crosshair in the label map, if any. */
        val crosshairStructureId: String? = null,
    )

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    /** Called when a distance is measured on a slice. */
    var onMeasured: ((ViewerMeasurement) -> Unit)? = null
    /** Called with a pin's id when its marker is tapped. */
    var onPinTapped: ((String) -> Unit)? = null

    private var runner: ((String) -> Unit)? = null
    private val pending = mutableListOf<String>()

    // App → page

    /**
     * Loads structures, each with its own mesh where [meshNames] has one (structure id → name in the server file
     * cache), or one whole mesh ([wholeMeshName]) when the split failed. `region` is passed to the page, unused there.
     * [texturedIds] are the structures whose mesh holds the textured style's tissue data: the page draws them with
     * the server's tissue textures (as iOS).
     */
    fun loadCase(
        caseId: String,
        structures: List<Structure>,
        visibleIds: List<String>,
        meshNames: Map<String, String> = emptyMap(),
        wholeMeshName: String? = null,
        region: String = "",
        texturedIds: Set<String> = emptySet(),
    ) {
        val payload = CasePayload(
            id = caseId,
            region = region,
            structures = structures.map { StructurePayload.of(it, meshNames[it.id]?.let(::serverPath), it.id in texturedIds) },
            visible = visibleIds,
            mesh = wholeMeshName?.let(::serverPath),
            meshTextured = wholeMeshName?.let { true },
        )
        startLoading()
        send("HoloViewer.loadCase(${json.encodeToString(CasePayload.serializer(), payload)})")
    }

    /**
     * Shows the record's whole textured mesh with the tissue shader (nothing to show, hide or tap), as iOS
     * `loadServerMesh`.
     */
    fun loadServerMesh(caseId: String, meshName: String) =
        loadCase(caseId, structures = emptyList(), visibleIds = emptyList(), wholeMeshName = meshName)

    private fun startLoading() = _state.update {
        it.copy(
            tappedStructureId = null, loadedCaseId = null, loadError = null, slicesLoaded = false,
            slicesError = null, slicePosition = 0.5, crosshairMm = null, crosshairStructureId = null,
        )
    }

    /** Loads the CT (and label map) for the 2D views; `labelValues` maps structure ids to label-map values. */
    fun loadSlices(ctName: String, labelsName: String?, labelValues: Map<String, Int>) {
        _state.update { it.copy(slicesLoaded = false, slicesError = null) }
        val payload = SlicesPayload(serverPath(ctName), labelsName?.let(::serverPath), labelValues)
        send("HoloViewer.loadSlices(${json.encodeToString(SlicesPayload.serializer(), payload)})")
    }

    /** Shows the meshes in 3D, or one CT slice. */
    fun setView(view: ViewerView) = send("HoloViewer.setView(${quote(view.value)})")

    /** Moves the 2D view to a slice, 0...1 through the scan. */
    fun setSlicePosition(value: Double) {
        val position = value.coerceIn(0.0, 1.0)
        _state.update { it.copy(slicePosition = position) }
        send("HoloViewer.setSlicePosition($position)")
    }

    /** Keeps one structure bright and dims the rest, and moves the 2D views to it. `null` ends the highlight. */
    fun highlight(id: String?) = send("HoloViewer.highlight(${id?.let(::quote) ?: "null"})")

    /** Measure: one finger draws a line on the slice. None: one finger moves the crosshair. */
    fun setTool(tool: ViewerTool) = send("HoloViewer.setTool(${quote(tool.value)})")

    /** The measurements to draw, each on the slice it was made on (replaces any shown). */
    fun setMeasurements(measurements: List<ViewerMeasurement>) =
        send("HoloViewer.setMeasurements(${json.encodeToString(measurementsSerializer, measurements)})")

    /** Numbered markers, shown in 3D and on the slices that pass through them (replaces any shown). */
    fun setPins(pins: List<ViewerPin>) = send("HoloViewer.setPins(${json.encodeToString(pinsSerializer, pins)})")

    /** Moves the 2D views' crosshair to a point (scan millimetres). */
    fun goTo(mm: List<Double>) = send("HoloViewer.goTo(${json.encodeToString(doublesSerializer, mm)})")

    fun setVisible(ids: List<String>) = send("HoloViewer.setVisible(${json.encodeToString(stringsSerializer, ids)})")

    fun resetView() = send("HoloViewer.resetView()")

    /** Opacity 0...1 for every structure in a group (it replaces their own). The viewer ignores this for lesions. */
    fun setOpacity(group: StructureGroup, value: Double) =
        send("HoloViewer.setOpacity(${json.encodeToString(StructureGroup.serializer(), group)}, ${value.coerceIn(0.0, 1.0)})")

    /** Opacity 0...1 for one structure; null goes back to its group's. The viewer ignores this for lesions. */
    fun setStructureOpacity(id: String, value: Double?) =
        send("HoloViewer.setStructureOpacity(${quote(id)}, ${value?.coerceIn(0.0, 1.0) ?: "null"})")

    /** The CT's brightness and contrast on the slices. */
    fun setWindow(preset: WindowPreset) = send("HoloViewer.setWindow(${preset.min}, ${preset.max})")

    /** How strongly the organs are coloured in on the slices: 0 shows the plain CT, null the page's default. */
    fun setLabelOpacity(value: Double?) =
        send("HoloViewer.setLabelOpacity(${value?.coerceIn(0.0, 1.0) ?: "null"})")

    /** Turns the 3D view to look from one side of the patient. */
    fun setCamera(side: CameraSide) = send("HoloViewer.setCamera(${quote(side.value)})")

    // Wiring (used by ViewerWebView)

    /** A new page is loading: calls wait for its "ready". [runner] evaluates a script in the page. */
    fun attach(runner: (String) -> Unit) {
        this.runner = runner
        pending.clear()
        _state.update { it.copy(isReady = false, page = it.page + 1) }
    }

    /** The WebView is gone: calls are queued until another attaches. */
    fun detach() {
        runner = null
        _state.update { it.copy(isReady = false) }
    }

    /** The page can't be used (e.g. the WebView is too old for the bridge). */
    fun fail(message: String) = _state.update { it.copy(loadError = message) }

    /** Handles a message posted by the page (JSON text). Unknown types are logged and ignored. */
    fun receive(text: String) {
        val message = ViewerMessage.parse(text) ?: return log("Ignored page message: ${text.take(80)}")
        when (message) {
            ViewerMessage.Ready -> {
                _state.update { it.copy(isReady = true) }
                val scripts = pending.toList()
                pending.clear()
                scripts.forEach(::evaluate)
            }
            is ViewerMessage.Tap -> _state.update { it.copy(tappedStructureId = message.id, tapCount = it.tapCount + 1) }
            is ViewerMessage.Loaded -> _state.update { it.copy(loadedCaseId = message.id) }
            is ViewerMessage.SlicesLoaded -> _state.update { it.copy(slicesLoaded = true) }
            is ViewerMessage.SlicesError ->
                _state.update { it.copy(slicesError = message.message ?: "The CT couldn't be shown.") }
            is ViewerMessage.Slice -> _state.update {
                it.copy(
                    slicePosition = message.value ?: it.slicePosition,
                    crosshairMm = message.mm?.takeIf { mm -> mm.size == 3 } ?: it.crosshairMm,
                    crosshairStructureId = message.structure,
                )
            }
            is ViewerMessage.PinTapped -> onPinTapped?.invoke(message.id)
            is ViewerMessage.Measured -> onMeasured?.invoke(message.measurement)
            is ViewerMessage.Error -> {
                val text = message.message ?: "viewer error"
                _state.update { it.copy(loadError = text) }
                log(text)
            }
            is ViewerMessage.Log -> log("Page: ${message.message}")
        }
    }

    private fun send(script: String) {
        if (!_state.value.isReady || runner == null) pending += script else evaluate(script)
    }

    private fun evaluate(script: String) {
        runner?.invoke(script) ?: pending.add(script)
    }

    private fun serverPath(name: String) = ViewerFiles.SERVER_PREFIX + name

    private fun quote(text: String) = json.encodeToString(String.serializer(), text)

    companion object {
        @OptIn(ExperimentalSerializationApi::class)
        internal val json = Json { explicitNulls = false; encodeDefaults = true }
        private val stringsSerializer = ListSerializer(String.serializer())
        private val doublesSerializer = ListSerializer(Double.serializer())
        private val measurementsSerializer = ListSerializer(ViewerMeasurement.serializer())
        private val pinsSerializer = ListSerializer(ViewerPin.serializer())
    }
}

/** The views the page can show; entry order is the switcher's order. */
enum class ViewerView(val value: String, val displayName: String) {
    Axial("axial", "Axial"),
    Coronal("coronal", "Coronal"),
    Sagittal("sagittal", "Sagittal"),
    ThreeD("3d", "3D"),
    /** The three slices and 3D in a 2 x 2 grid. */
    All("all", "All");

    /** For TalkBack. */
    val spokenName: String get() = if (this == All) "All views" else displayName

    /** One slice (axial, coronal or sagittal): the slider, measuring and pins work on it. */
    val isSlice: Boolean get() = this == Axial || this == Coronal || this == Sagittal

    /** Shows CT slices, so the CT has to be downloaded. */
    val needsCt: Boolean get() = this != ThreeD

    /** Shows the 3D model (in 3D, and in the grid's 3D tile). */
    val showsModel: Boolean get() = this == ThreeD || this == All
}

/** CT brightness and contrast presets (Hounsfield units, centre and width), the same as iOS and the macOS app. */
enum class WindowPreset(val displayName: String, val center: Double, val width: Double) {
    SoftTissue("Soft tissue", 40.0, 400.0),
    Lung("Lung", -600.0, 1500.0),
    Bone("Bone", 400.0, 1800.0),
    Brain("Brain", 40.0, 80.0),
    Liver("Liver", 60.0, 160.0);

    val min: Double get() = center - width / 2
    val max: Double get() = center + width / 2
}

/** The sides the 3D view can look from (the patient's left and right), as iOS `CameraSide`. */
enum class CameraSide(val value: String, val displayName: String, val spokenName: String) {
    Front("front", "Front", "the front"),
    Back("back", "Back", "the back"),
    Left("left", "Left", "the patient's left"),
    Right("right", "Right", "the patient's right"),
    Top("top", "Top", "above the head"),
    Bottom("bottom", "Bottom", "below the feet"),
}

/** What one finger does on a slice. */
enum class ViewerTool(val value: String) { None("none"), Measure("measure") }

/**
 * A distance measured on a slice, as the page (and NiiVue) keep it: the ends in the scan's millimetres, the length
 * (mm, to a tenth) and the slice it was drawn on.
 */
@Serializable
data class ViewerMeasurement(
    val startMM: List<Double>,
    val endMM: List<Double>,
    val distance: Double,
    val sliceType: Int,
    val slicePosition: Double,
    val sliceIndex: Int,
)

/** A pin as the page draws it: a numbered marker at a point in the scan's millimetres. */
@Serializable
data class ViewerPin(val id: String, val number: Int, val mm: List<Double>)

@Serializable
private data class SlicesPayload(val ct: String, val labels: String?, val labelValues: Map<String, Int>)

@Serializable
private data class CasePayload(
    val id: String,
    val region: String,
    val structures: List<StructurePayload>,
    val visible: List<String>,
    val mesh: String?,
    /** True when [mesh] is the textured style: the page draws it with the tissue shader. */
    val meshTextured: Boolean? = null,
)

/**
 * A structure as the page reads it: the [Structure] fields plus its mesh path when it has one, and `textured` when
 * that mesh is drawn with the tissue shader (left out otherwise, as iOS).
 */
@Serializable
private data class StructurePayload(
    val id: String,
    val name: String,
    val patientFriendlyName: String?,
    val patientDescription: String?,
    val group: StructureGroup,
    val colorHex: String,
    val volumeML: Double?,
    val mesh: String?,
    val textured: Boolean? = null,
) {
    companion object {
        fun of(s: Structure, mesh: String?, textured: Boolean = false) =
            StructurePayload(
                s.id, s.name, s.patientFriendlyName, s.patientDescription, s.group, s.colorHex, s.volumeML, mesh,
                textured.takeIf { it },
            )
    }
}
