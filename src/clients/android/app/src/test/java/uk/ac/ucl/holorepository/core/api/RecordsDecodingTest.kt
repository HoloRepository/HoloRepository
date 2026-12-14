package uk.ac.ucl.holorepository.core.api

import kotlinx.serialization.builtins.ListSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Decodes `records.json`, a `GET /records` response saved from a real HoloRepository server. */
class RecordsDecodingTest {
    private fun fixture(): String =
        checkNotNull(javaClass.classLoader?.getResource("records.json")) { "records.json is missing" }.readText()

    private fun decode(json: String): List<ApiRecord> = HoloJson.decodeFromString(ListSerializer(ApiRecord.serializer()), json)

    @Test fun decodesTheServerResponse() {
        val records = decode(fixture())
        assertEquals(1, records.size)
        val record = records.single()
        assertEquals("c8a2e42b515041e8a6668fb258a319cc", record.id)
        assertNull(record.name)
        assertEquals(5, record.files.size)
        assertEquals("c8a2e42b515041e8a6668fb258a319cc-ct", record.ct?.id)
        assertEquals("c8a2e42b515041e8a6668fb258a319cc-labels", record.labelMap?.id)
        assertEquals("c8a2e42b515041e8a6668fb258a319cc-label-table", record.labelTable?.id)
        assertEquals("c8a2e42b515041e8a6668fb258a319cc-mesh-coloured", record.colouredMesh?.id)
        assertEquals("c8a2e42b515041e8a6668fb258a319cc-mesh-textured", record.texturedMesh?.id)
    }

    @Test fun titleUsesTheShortIdWithoutAName() {
        val record = decode(fixture()).single()
        assertEquals("c8a2e42b", record.shortId)
        assertEquals("Scan c8a2e42b", record.title)
        assertEquals("Kidney follow-up", record.copy(name = "Kidney follow-up").title)
        assertEquals("Scan c8a2e42b", record.copy(name = "  ").title)
    }

    /** A newer server may add fields and file types: the list must still decode. */
    @Test fun ignoresUnknownKeysAndValues() {
        val changed = fixture()
            .replaceFirst(Regex("\"file_type\"\\s*:\\s*\"nifti\""), "\"file_type\": \"something_new\", \"size\": 10")
            .replaceFirst(Regex("\"mesh_style\"\\s*:\\s*\"textured\""), "\"mesh_style\": \"wireframe\"")
        val record = decode(changed).single()
        assertEquals(ApiFileType.Unknown, record.files.first().fileType)
        assertNull(record.ct)
        assertNull(record.texturedMesh)
        assertEquals(ApiMeshStyle.Unknown, record.files.last().meshStyle)
    }
}
