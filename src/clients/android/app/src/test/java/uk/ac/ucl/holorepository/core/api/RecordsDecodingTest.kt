package uk.ac.ucl.holorepository.core.api

import kotlinx.serialization.builtins.ListSerializer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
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
        assertEquals(6, record.files.size)
        assertEquals("c8a2e42b515041e8a6668fb258a319cc-ct", record.ct?.id)
        assertEquals("c8a2e42b515041e8a6668fb258a319cc-labels", record.labelMap?.id)
        assertEquals("c8a2e42b515041e8a6668fb258a319cc-label-table", record.labelTable?.id)
        assertEquals("c8a2e42b515041e8a6668fb258a319cc-mesh-textured", record.texturedMesh?.id)
        assertEquals("c8a2e42b515041e8a6668fb258a319cc-mesh-parts", record.meshParts?.id)
        // The older coloured mesh isn't used: it decodes as an unknown style.
        assertEquals(ApiMeshStyle.Unknown, record.files.single { it.id.endsWith("-mesh-coloured") }.meshStyle)
    }

    @Test fun decodesMeshParts() {
        val text = checkNotNull(javaClass.classLoader?.getResource("mesh-parts.json")).readText()
        val parts = HoloJson.decodeFromString(ListSerializer(ApiMeshPart.serializer()), text)
        assertEquals(42, parts.size)
        assertEquals(ApiMeshPart(label = 1, firstVertex = 0, vertexCount = 108048, firstFace = 0, faceCount = 216096), parts[0])
        assertEquals(parts[0].vertexCount, parts[1].firstVertex)
    }

    @Test fun errorCodes() {
        // Saved from the server: GET /files/nope.
        val fileNotFound = checkNotNull(javaClass.classLoader?.getResource("error-file-not-found.json")).readText()
        assertTrue(HoloServerError.of(404, fileNotFound, isFile = true) is HoloServerError.ScanDeleted)
        assertTrue(HoloServerError.of(404, """{"detail": "No record x.", "code": "record_not_found"}""", isFile = false) is HoloServerError.ScanDeleted)
        // A 404 without a code: not a HoloRepository server, or an older server's missing file.
        assertTrue(HoloServerError.of(404, """{"detail": "Not Found"}""", isFile = false) is HoloServerError.NotAHoloRepositoryServer)
        assertTrue(HoloServerError.of(404, "<html>", isFile = false) is HoloServerError.NotAHoloRepositoryServer)
        assertTrue(HoloServerError.of(404, null, isFile = true) is HoloServerError.FileNotFound)
        assertTrue(HoloServerError.of(409, """{"detail": "Busy", "code": "file_in_use"}""", isFile = false) is HoloServerError.UnexpectedStatus)
        assertTrue(HoloServerError.of(500, null, isFile = true) is HoloServerError.UnexpectedStatus)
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
        assertEquals(ApiMeshStyle.Unknown, record.files.single { it.id.endsWith("-mesh-textured") }.meshStyle)
    }
}
