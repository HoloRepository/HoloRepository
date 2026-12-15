package uk.ac.ucl.holorepository.core.data

import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.builtins.ListSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloJson

/** Uses the real record saved from the server (records.json). */
class OpenedScansStoreTest {
    @get:Rule val folder = TemporaryFolder()

    private val record: ApiRecord = HoloJson.decodeFromString(
        ListSerializer(ApiRecord.serializer()),
        checkNotNull(javaClass.classLoader?.getResource("records.json")).readText(),
    ).single()
    private val other = record.copy(id = "${record.id.dropLast(1)}0")

    private var time = 1_000L
    private fun store(file: File = File(folder.root, OpenedScansStore.FILE_NAME)) =
        OpenedScansStore(file, Dispatchers.Unconfined) { time }

    @Test fun takesTheServersNewName() = runBlocking {
        val store = store()
        store.add(record, "http://127.0.0.1:8000")
        store.add(other, "http://127.0.0.1:8000")
        store.updateName(record.id, "Liver CT")
        assertEquals(listOf(null, "Liver CT"), store.scans.first().map { it.name })
        assertEquals("Liver CT", store().scan(record.id)?.title) // saved
    }

    @Test fun startsEmpty() = runBlocking {
        assertEquals(emptyList<Any>(), store().scans.first())
    }

    @Test fun newestFirstAndReopeningMovesToTop() = runBlocking {
        val store = store()
        store.add(record, "http://10.0.2.2:8000")
        time = 2_000
        store.add(other, "http://10.0.2.2:8000")
        assertEquals(listOf(other.id, record.id), store.scans.first().map { it.recordId })
        time = 3_000
        store.add(record, "http://192.168.1.20:8000")
        val scans = store.scans.first()
        assertEquals(listOf(record.id, other.id), scans.map { it.recordId })
        assertEquals("http://192.168.1.20:8000", scans.first().serverAddress)
        assertEquals(3_000L, scans.first().openedAt)
        assertEquals("Scan c8a2e42b", scans.first().title)
    }

    @Test fun savedToTheFile() = runBlocking {
        store().add(record.copy(name = "Kidney follow-up"), "http://10.0.2.2:8000")
        val reopened = store().scans.first().single()
        assertEquals(record.id, reopened.recordId)
        assertEquals("Kidney follow-up", reopened.title)
        // The iOS field names.
        val json = File(folder.root, OpenedScansStore.FILE_NAME).readText()
        listOf("recordID", "serverAddress", "name", "openedAt").forEach { assert(json.contains("\"$it\"")) { it } }
    }

    @Test fun remove() = runBlocking {
        val store = store()
        store.add(record, "http://10.0.2.2:8000")
        store.add(other, "http://10.0.2.2:8000")
        store.remove(record.id)
        assertEquals(listOf(other.id), store().scans.first().map { it.recordId })
        assertNull(store.scan(record.id))
    }

    @Test fun unreadableFileMeansNoScans() = runBlocking {
        val file = File(folder.root, OpenedScansStore.FILE_NAME).apply { writeText("not json") }
        assertEquals(emptyList<Any>(), store(file).scans.first())
    }
}
