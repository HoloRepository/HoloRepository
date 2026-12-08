package uk.ac.ucl.holorepository.features.scans

import kotlinx.serialization.builtins.ListSerializer
import org.junit.Assert.assertEquals
import org.junit.Test
import uk.ac.ucl.holorepository.core.api.ApiFileType
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloJson

/** The list's search and row text, on the record saved from the real server (records.json). */
class ServerScansHelpersTest {
    private val record: ApiRecord = HoloJson.decodeFromString(
        ListSerializer(ApiRecord.serializer()),
        checkNotNull(javaClass.classLoader?.getResource("records.json")).readText(),
    ).single()

    @Test fun filterMatchesIdAndName() {
        val named = record.copy(name = "Kidney follow-up")
        assertEquals(listOf(record), ServerScansViewModel.filter(listOf(record), ""))
        assertEquals(listOf(record), ServerScansViewModel.filter(listOf(record), "C8A2"))
        assertEquals(emptyList<ApiRecord>(), ServerScansViewModel.filter(listOf(record), "kidney"))
        assertEquals(listOf(named), ServerScansViewModel.filter(listOf(named), "follow kidney"))
    }

    @Test fun detailLine() {
        assertEquals("Newest · Ready to view", ServerScansViewModel.detail(record, isNewest = true))
        assertEquals("Ready to view", ServerScansViewModel.detail(record, isNewest = false))
        assertEquals("c8a2e42b · Ready to view",
                     ServerScansViewModel.detail(record.copy(name = "Kidney follow-up"), isNewest = false))
        val noMesh = record.copy(files = record.files.filter { it.fileType != ApiFileType.Mz3 })
        assertEquals("No 3D model", ServerScansViewModel.detail(noMesh, isNewest = false))
    }
}
