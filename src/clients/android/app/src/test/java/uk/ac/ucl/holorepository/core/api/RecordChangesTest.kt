package uk.ac.ucl.holorepository.core.api

import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.builtins.ListSerializer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Rename and delete (`PATCH` / `DELETE /records/{id}`), answered with replies saved from a real server:
 * error-record-not-found.json (DELETE of an unknown id), error-invalid-name.json (PATCH with a blank name),
 * error-no-route.json (a route the server doesn't have, as an older server answers PATCH and DELETE) and
 * records-renamed.json (GET /records after a rename).
 */
class RecordChangesTest {
    private var server: HttpServer? = null
    private val requests = mutableListOf<Triple<String, String, String>>() // method, path, body

    @After fun stop() { server?.stop(0) }

    private fun resource(name: String) = checkNotNull(javaClass.classLoader?.getResource(name)) { "$name is missing" }.readText()

    private fun serve(status: Int, body: String = ""): HoloServerClient {
        val http = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        http.createContext("/") { exchange ->
            requests += Triple(exchange.requestMethod, exchange.requestURI.path, exchange.requestBody.readBytes().decodeToString())
            val bytes = body.toByteArray()
            exchange.responseHeaders.add("Content-Type", "application/json")
            exchange.sendResponseHeaders(status, if (bytes.isEmpty()) -1 else bytes.size.toLong())
            if (bytes.isNotEmpty()) exchange.responseBody.use { it.write(bytes) }
            exchange.close()
        }
        http.start()
        server = http
        return HoloServerClient(ServerAddress.parse("http://127.0.0.1:${http.address.port}")!!)
    }

    private inline fun <reified E : HoloServerError> assertFails(block: () -> Unit) {
        try {
            block()
            fail("Expected ${E::class.simpleName}")
        } catch (e: HoloServerError) {
            assertTrue("Got ${e::class.simpleName}", e is E)
        }
    }

    @Test fun renameSendsTheName() = runBlocking {
        val client = serve(204)
        client.rename("c8a2e42b515041e8a6668fb258a319cc", "Liver CT")
        assertEquals(Triple("PATCH", "/records/c8a2e42b515041e8a6668fb258a319cc", """{"name":"Liver CT"}"""), requests.single())
    }

    @Test fun deleteSendsDelete() = runBlocking {
        val client = serve(204)
        client.delete("c8a2e42b515041e8a6668fb258a319cc")
        assertEquals("DELETE" to "/records/c8a2e42b515041e8a6668fb258a319cc", requests.single().let { it.first to it.second })
    }

    @Test fun goneRecordIsScanDeleted() = runBlocking {
        val client = serve(404, resource("error-record-not-found.json"))
        assertFails<HoloServerError.ScanDeleted> { client.delete("00000000000000000000000000000000") }
        assertFails<HoloServerError.ScanDeleted> { client.rename("00000000000000000000000000000000", "x") }
    }

    @Test fun refusedNameIsInvalidName() = runBlocking {
        val client = serve(422, resource("error-invalid-name.json"))
        assertFails<HoloServerError.InvalidName> { client.rename("c8a2e42b515041e8a6668fb258a319cc", " ") }
    }

    @Test fun olderServerNeedsUpdate() = runBlocking {
        val client = serve(404, resource("error-no-route.json"))
        assertFails<HoloServerError.ServerNeedsUpdate> { client.delete("c8a2e42b515041e8a6668fb258a319cc") }
        assertFails<HoloServerError.ServerNeedsUpdate> { client.rename("c8a2e42b515041e8a6668fb258a319cc", "Liver CT") }
        // The same reply to GET /records means it isn't a HoloRepository server at all.
        assertFails<HoloServerError.NotAHoloRepositoryServer> { client.records() }
    }

    @Test fun busyCodesAreScanInUse() {
        // The 409 codes from the API contract (ErrorCode); the server on macOS lets a file be deleted while open, so
        // this reply couldn't be saved from it.
        for (code in listOf("job_not_finished", "file_in_use")) {
            val error = HoloServerError.of(409, """{"detail":"x","code":"$code"}""", isFile = false, isRecordChange = true)
            assertTrue(error is HoloServerError.ScanInUse)
        }
        assertEquals("This scan is in use on the server. Try again in a moment.", HoloServerError.ScanInUse().message)
        assertEquals("This server needs updating to rename or delete scans.", HoloServerError.ServerNeedsUpdate().message)
    }

    @Test fun renamedRecordHasItsName() {
        val record = HoloJson.decodeFromString(ListSerializer(ApiRecord.serializer()), resource("records-renamed.json")).single()
        assertEquals("Liver CT", record.name)
        assertEquals("Liver CT", record.title)
    }

    @Test fun namesAreCheckedAsTheServerChecksThem() {
        assertEquals("Liver CT", ApiRecord.validName("  Liver CT \n"))
        assertNull(ApiRecord.validName("   "))
        assertEquals("a".repeat(100), ApiRecord.validName("a".repeat(100)))
        assertNull(ApiRecord.validName("a".repeat(101)))
        // Python counts code points: 50 emoji outside the BMP are 50 characters (100 UTF-16 units), 51 are too many.
        val face = "😀"
        assertEquals(face.repeat(100), ApiRecord.validName(face.repeat(100)))
        assertNull(ApiRecord.validName(face.repeat(101)))
    }
}
