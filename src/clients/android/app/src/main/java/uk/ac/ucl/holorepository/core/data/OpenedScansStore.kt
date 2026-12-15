package uk.ac.ucl.holorepository.core.data

import java.io.File
import java.io.IOException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.onStart
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException
import kotlinx.serialization.builtins.ListSerializer
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloJson
import uk.ac.ucl.holorepository.core.model.OpenedScan

/**
 * The patient's scans, saved on this phone only (the server has no patients), newest first (as iOS
 * `OpenedScansStore`). Kept as a JSON file in the app's files folder; nothing is sent to the server.
 */
class OpenedScansStore(
    private val file: File,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private val mutex = Mutex()
    /** Null until the file has been read. */
    private val state = MutableStateFlow<List<OpenedScan>?>(null)
    private val serializer = ListSerializer(OpenedScan.serializer())

    /** The saved scans, newest first. */
    val scans: Flow<List<OpenedScan>> = state.onStart { loaded() }.filterNotNull()

    /** Adds a scan, or moves it to the top if it's already there. */
    suspend fun add(record: ApiRecord, serverAddress: String): OpenedScan = mutex.withLock {
        val scan = OpenedScan(record.id, serverAddress, record.name, now())
        save(listOf(scan) + loadedLocked().filter { it.recordId != record.id })
        scan
    }

    suspend fun remove(recordId: String) = mutex.withLock {
        save(loadedLocked().filter { it.recordId != recordId })
    }

    /** Keeps a saved scan's name in step with the server's (it may have been renamed since it was opened). */
    suspend fun updateName(recordId: String, name: String?) = mutex.withLock {
        val scans = loadedLocked()
        if (scans.none { it.recordId == recordId && it.name != name }) return@withLock
        save(scans.map { if (it.recordId == recordId) it.copy(name = name) else it })
    }

    suspend fun scan(recordId: String): OpenedScan? = loaded().firstOrNull { it.recordId == recordId }

    private suspend fun loaded(): List<OpenedScan> = state.value ?: mutex.withLock { loadedLocked() }

    private suspend fun loadedLocked(): List<OpenedScan> = state.value ?: withContext(io) {
        // A missing or unreadable file means no saved scans (as iOS when its saved data can't be decoded).
        try {
            if (file.exists()) HoloJson.decodeFromString(serializer, file.readText()) else emptyList()
        } catch (e: IOException) {
            emptyList()
        } catch (e: SerializationException) {
            emptyList()
        } catch (e: IllegalArgumentException) {
            emptyList()
        }
    }.also { state.value = it }

    private suspend fun save(scans: List<OpenedScan>) {
        state.value = scans
        withContext(io) {
            // Written to a temporary file first, so a crash mid-write can't leave half a list.
            file.parentFile?.mkdirs()
            val temp = File(file.parentFile, "${file.name}.tmp")
            temp.writeText(HoloJson.encodeToString(serializer, scans))
            if (!temp.renameTo(file)) {
                file.delete()
                temp.renameTo(file)
            }
        }
    }

    companion object {
        const val FILE_NAME = "opened_scans.json"
    }
}
