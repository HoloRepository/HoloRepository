package uk.ac.ucl.holorepository.core.data

import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import uk.ac.ucl.holorepository.core.viewer.ViewerMeasurement
import uk.ac.ucl.holorepository.core.viewer.ViewerView

class ScanAnnotationsStoreTest {
    @get:Rule val folder = TemporaryFolder()

    private var ids = 0
    private fun store(file: File?) = ScanAnnotationsStore(file, Dispatchers.Unconfined, now = { 1_000L }, newId = { "id${++ids}" })
    private fun fileFor(server: String, record: String) = ScanAnnotationsStore.file(folder.root, server, record)!!
    private val line = ViewerMeasurement(listOf(0.0, 0.0, 0.0), listOf(3.0, 4.0, 0.0), 5.0, 0, 0.5, 12)

    @Test fun savesAndLoadsAgain() = runBlocking {
        val file = fileFor("http://10.0.2.2:8000", "rec1")
        val first = store(file)
        val pin = first.addPin(listOf(1.0, 2.0, 3.0), ViewerView.Axial, "  Check this  ", "liver")
        first.addMeasurement(line, ViewerView.Coronal)

        val again = store(file).apply { load() }
        assertEquals(listOf(pin.copy(note = "Check this")), again.annotations.value.pins)
        assertEquals("axial", again.annotations.value.pins[0].view)
        assertEquals("liver", again.annotations.value.pins[0].structureId)
        val measurement = again.annotations.value.measurements.single()
        assertEquals(line, measurement.line)
        assertEquals("coronal", measurement.view)
        assertTrue(file.readText().contains("\"structureID\""))
    }

    @Test fun numbersFollowTheHighest() = runBlocking {
        val s = store(fileFor("http://h", "rec1"))
        val one = s.addPin(listOf(0.0, 0.0, 0.0), ViewerView.Axial, "", null)
        val two = s.addPin(listOf(0.0, 0.0, 0.0), ViewerView.Axial, "", null)
        s.remove(one)
        assertEquals(3, s.addPin(listOf(0.0, 0.0, 0.0), ViewerView.Sagittal, "", null).number)
        s.remove(two)
        assertEquals(listOf(3), s.annotations.value.pins.map { it.number })
    }

    @Test fun editsAndDeletes() = runBlocking {
        val file = fileFor("http://h", "rec1")
        val s = store(file)
        val pin = s.addPin(listOf(0.0, 0.0, 0.0), ViewerView.Axial, "old", null)
        s.updateNote(pin, "x".repeat(300))
        assertEquals(280, store(file).apply { load() }.pin(pin.id)!!.note.length)

        s.addMeasurement(line, ViewerView.Axial)
        s.addMeasurement(line, ViewerView.Axial)
        s.remove(s.annotations.value.measurements.first())
        assertEquals(1, store(file).apply { load() }.annotations.value.measurements.size)
        s.removeAllMeasurements()
        s.remove(pin)
        val reloaded = store(file).apply { load() }.annotations.value
        assertTrue(reloaded.pins.isEmpty() && reloaded.measurements.isEmpty())
    }

    @Test fun scansAreSeparatePerServerAndRecord() = runBlocking {
        val a = fileFor("http://10.0.2.2:8000", "rec1")
        val b = fileFor("http://192.168.1.20:8000", "rec1")
        val c = fileFor("http://10.0.2.2:8000", "rec2")
        assertNotEquals(a, b)
        assertEquals("10_0_2_2-8000-rec1.json", a.name)
        store(a).addPin(listOf(0.0, 0.0, 0.0), ViewerView.Axial, "on a", null)
        assertTrue(store(b).apply { load() }.annotations.value.pins.isEmpty())
        assertTrue(store(c).apply { load() }.annotations.value.pins.isEmpty())
    }

    @Test fun unsafeIdsStayInMemory() = runBlocking {
        assertNull(ScanAnnotationsStore.file(folder.root, "http://h", "../x"))
        assertNull(ScanAnnotationsStore.file(folder.root, "not an address", "rec1"))
        val s = store(null)
        s.addPin(listOf(0.0, 0.0, 0.0), ViewerView.Axial, "kept", null)
        assertEquals(1, s.annotations.value.pins.size)
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    @Test fun unreadableFileMeansNothingSaved() = runBlocking {
        val file = fileFor("http://h", "rec1").apply { parentFile.mkdirs(); writeText("{broken") }
        assertTrue(store(file).apply { load() }.annotations.value.pins.isEmpty())
    }
}
