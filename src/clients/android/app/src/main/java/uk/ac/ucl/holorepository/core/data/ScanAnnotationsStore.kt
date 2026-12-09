package uk.ac.ucl.holorepository.core.data

import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.SerializationException
import kotlinx.serialization.Serializable
import uk.ac.ucl.holorepository.core.api.HoloJson
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.model.ScanLink
import uk.ac.ucl.holorepository.core.viewer.ViewerMeasurement
import uk.ac.ucl.holorepository.core.viewer.ViewerView

/** A numbered pin with a short note, at a point in a scan (iOS `ScanPin`). */
@Serializable
data class ScanPin(
    val id: String,
    val number: Int,
    /** The point, in the scan's millimetres (RAS), as the viewer reports it. */
    val mm: List<Double>,
    /** The view it was placed on ("axial", "coronal" or "sagittal"), to show it there again. */
    val view: String,
    val note: String,
    /** The label map's structure at the point when it was placed, if any. */
    @SerialName("structureID") val structureId: String? = null,
    /** Milliseconds since 1970. */
    val createdAt: Long,
) {
    companion object {
        const val MAX_NOTE_LENGTH = 280
    }
}

/** A distance measured on a slice (iOS `ScanMeasurement`). */
@Serializable
data class ScanMeasurement(
    val id: String,
    val line: ViewerMeasurement,
    /** The view it was measured on. */
    val view: String,
    /** Milliseconds since 1970. */
    val createdAt: Long,
)

/** One scan's pins and measurements. */
@Serializable
data class ScanAnnotations(
    val pins: List<ScanPin> = emptyList(),
    val measurements: List<ScanMeasurement> = emptyList(),
)

/**
 * Pins and measurements for one server record, saved on this phone only (as iOS `ScanAnnotationsStore`). Nothing is
 * sent to the server, which has no place for them; opening the same record again loads them back.
 *
 * Each scan is a JSON file, `files/ScanAnnotations/<server key>-<record id>.json`. Unlike iOS (record id only), the
 * file is keyed by server too, so two servers' records with the same id never share notes.
 *
 * @param file null keeps everything in memory (an id that isn't safe as a file name).
 */
class ScanAnnotationsStore(
    private val file: File?,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val now: () -> Long = System::currentTimeMillis,
    private val newId: () -> String = { UUID.randomUUID().toString().uppercase() },
) {
    private val mutex = Mutex()
    private val _annotations = MutableStateFlow(ScanAnnotations())
    val annotations: StateFlow<ScanAnnotations> = _annotations.asStateFlow()
    private var loaded = false

    /** Reads the saved file, once. A missing or unreadable file means nothing saved yet. */
    suspend fun load() = mutex.withLock {
        if (loaded) return@withLock
        loaded = true
        val file = file ?: return@withLock
        _annotations.value = withContext(io) {
            try {
                if (file.exists()) HoloJson.decodeFromString(ScanAnnotations.serializer(), file.readText()) else ScanAnnotations()
            } catch (_: IOException) {
                ScanAnnotations()
            } catch (_: SerializationException) {
                ScanAnnotations()
            } catch (_: IllegalArgumentException) {
                ScanAnnotations()
            }
        }
    }

    fun pin(id: String): ScanPin? = annotations.value.pins.firstOrNull { it.id == id }

    /** Adds a pin numbered after the highest so far. */
    suspend fun addPin(mm: List<Double>, view: ViewerView, note: String, structureId: String?): ScanPin = change { a ->
        val pin = ScanPin(
            id = newId(),
            number = (a.pins.maxOfOrNull { it.number } ?: 0) + 1,
            mm = mm, view = view.value, note = clean(note), structureId = structureId, createdAt = now(),
        )
        a.copy(pins = a.pins + pin) to pin
    }

    suspend fun updateNote(pin: ScanPin, note: String) = change { a ->
        a.copy(pins = a.pins.map { if (it.id == pin.id) it.copy(note = clean(note)) else it }) to Unit
    }

    suspend fun remove(pin: ScanPin) = change { a -> a.copy(pins = a.pins.filter { it.id != pin.id }) to Unit }

    suspend fun addMeasurement(line: ViewerMeasurement, view: ViewerView) = change { a ->
        a.copy(measurements = a.measurements + ScanMeasurement(newId(), line, view.value, now())) to Unit
    }

    suspend fun remove(measurement: ScanMeasurement) =
        change { a -> a.copy(measurements = a.measurements.filter { it.id != measurement.id }) to Unit }

    suspend fun removeAllMeasurements() = change { a -> a.copy(measurements = emptyList()) to Unit }

    private suspend fun <T> change(edit: (ScanAnnotations) -> Pair<ScanAnnotations, T>): T {
        load()
        return mutex.withLock {
            val (updated, result) = edit(_annotations.value)
            _annotations.value = updated
            save(updated)
            result
        }
    }

    private suspend fun save(annotations: ScanAnnotations) {
        val file = file ?: return
        withContext(io) {
            try {
                // Written to a temporary file first, so a crash mid-write can't leave half a file.
                file.parentFile?.mkdirs()
                val temp = File(file.parentFile, ".${file.name}.tmp")
                temp.writeText(HoloJson.encodeToString(ScanAnnotations.serializer(), annotations))
                if (!temp.renameTo(file)) {
                    file.delete()
                    temp.renameTo(file)
                }
            } catch (e: IOException) {
                // Kept in memory for this visit.
            }
        }
    }

    companion object {
        const val FOLDER = "ScanAnnotations"

        /** Trimmed, and at most 280 characters (as iOS). */
        fun clean(note: String): String = note.trim().take(ScanPin.MAX_NOTE_LENGTH)

        /** The file for a record on a server, or null when the id or address isn't safe to use in a file name. */
        fun file(directory: File, serverAddress: String, recordId: String): File? {
            val address = ServerAddress.parse(serverAddress) ?: return null
            if (!ScanLink.isValidRecordId(recordId)) return null
            return File(directory, "${ServerFileCache.cacheKey(address)}-$recordId.json")
        }
    }
}
