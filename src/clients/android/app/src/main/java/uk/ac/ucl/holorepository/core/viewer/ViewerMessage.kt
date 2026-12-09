package uk.ac.ucl.holorepository.core.viewer

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json

/** A message the viewer page posts (the "Page -> app" list at the top of holo_viewer.js). */
@Serializable
sealed interface ViewerMessage {
    /** Once, when the page can take calls. */
    @Serializable @SerialName("ready") data object Ready : ViewerMessage
    /** A structure was tapped; `id` is null for empty space (3D) or background (slices). */
    @Serializable @SerialName("tap") data class Tap(val id: String? = null) : ViewerMessage
    /** After each loadCase that could be shown. */
    @Serializable @SerialName("loaded") data class Loaded(val id: String? = null) : ViewerMessage
    /** A case's meshes could not be shown (e.g. no WebGL 2). */
    @Serializable @SerialName("error") data class Error(val message: String? = null) : ViewerMessage
    /** The CT (and label map) are ready for the 2D views. */
    @Serializable @SerialName("slicesLoaded") data class SlicesLoaded(val id: String? = null) : ViewerMessage
    /** The CT could not be shown (3D still works). */
    @Serializable @SerialName("slicesError") data class SlicesError(val message: String? = null) : ViewerMessage
    /** The 2D view's slice changed: `value` 0...1, `mm` the crosshair, `structure` under it (or null). */
    @Serializable @SerialName("slice")
    data class Slice(val value: Double? = null, val mm: List<Double>? = null, val structure: String? = null) : ViewerMessage
    /** A distance was measured on a slice. */
    @Serializable @SerialName("measured") data class Measured(val measurement: ViewerMeasurement) : ViewerMessage
    /** A pin's marker was tapped. */
    @Serializable @SerialName("pinTapped") data class PinTapped(val id: String) : ViewerMessage
    /** Debug text from the page. */
    @Serializable @SerialName("log") data class Log(val message: String? = null) : ViewerMessage

    companion object {
        @OptIn(ExperimentalSerializationApi::class)
        private val json = Json {
            classDiscriminator = "type"
            ignoreUnknownKeys = true
            explicitNulls = false
        }

        /** The message in [text] (the page's JSON), or null for unknown types and malformed messages. */
        fun parse(text: String): ViewerMessage? = try {
            json.decodeFromString(serializer(), text)
        } catch (_: SerializationException) {
            null
        } catch (_: IllegalArgumentException) {
            null
        }
    }
}
