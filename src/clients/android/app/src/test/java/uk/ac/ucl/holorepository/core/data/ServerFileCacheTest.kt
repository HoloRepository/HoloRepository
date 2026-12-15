package uk.ac.ucl.holorepository.core.data

import com.sun.net.httpserver.HttpServer
import java.io.File
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.util.zip.GZIPInputStream
import java.util.zip.GZIPOutputStream
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import uk.ac.ucl.holorepository.core.api.HoloServerError
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.data.ServerFileCache.Download

class ServerFileCacheTest {
    @get:Rule val folder = TemporaryFolder()
    private var server: HttpServer? = null

    @After fun stop() { server?.stop(0) }

    private fun address(text: String) = ServerAddress.parse(text)!!

    // Names (as iOS)

    @Test fun cacheKeyIsHostAndPort() {
        assertEquals("10_0_2_2-8000", ServerFileCache.cacheKey(address("http://10.0.2.2:8000")))
        assertEquals("127_0_0_1-8000", ServerFileCache.cacheKey(address("http://127.0.0.1:8000/")))
        assertEquals("holo_example_org-443", ServerFileCache.cacheKey(address("https://holo.example.org")))
        assertEquals("holo_example_org-80", ServerFileCache.cacheKey(address("holo.example.org")))
        assertEquals("__1-8000", ServerFileCache.cacheKey(address("http://[::1]:8000")))
    }

    @Test fun fileNameIsServerThenId() {
        assertEquals(
            "10_0_2_2-8000-1a2b-mesh-textured.mz3",
            ServerFileCache.fileName("1a2b-mesh-textured", "mz3", "10_0_2_2-8000"),
        )
        assertEquals("s-rec-organs.json", ServerFileCache.fileName("rec-organs", "json", "s"))
    }

    @Test fun idsThatCouldLeaveTheFolderHaveNoName() {
        assertNull(ServerFileCache.fileName("", "nii", "s"))
        assertNull(ServerFileCache.fileName("../x", "nii", "s"))
        assertNull(ServerFileCache.fileName("a/b", "nii", "s"))
        assertNull(ServerFileCache.fileName("a.b", "nii", "s"))
        assertNull(ServerFileCache.fileName("é", "nii", "s"))
    }

    @Test fun fileLooksOnlyInsideTheFolder() {
        val cache = ServerFileCache(folder.root)
        folder.newFile("a.nii")
        assertEquals("a.nii", cache.file("a.nii")?.name)
        assertNull(cache.file("missing.nii"))
        assertNull(cache.file("../a.nii"))
        assertNull(cache.file(""))
        folder.newFile(".a.nii.part")
        assertNull(cache.file(".a.nii.part"))
    }

    // Temporary file

    @Test fun removeFilesDeletesOneRecordOnOneServer() = runBlocking {
        val cache = ServerFileCache(folder.newFolder("ServerFiles"))
        val names = listOf(
            "127_0_0_1-8000-c8a2e42b515041e8a6668fb258a319cc-ct.nii",
            "127_0_0_1-8000-c8a2e42b515041e8a6668fb258a319cc-organs.json",
            "127_0_0_1-8000-c8a2e42b515041e8a6668fb258a319cc-organ-5.mz3",
            ".127_0_0_1-8000-c8a2e42b515041e8a6668fb258a319cc-labels.nii.gz.part",
        )
        val kept = listOf(
            "127_0_0_1-8000-c8a2e42b515041e8a6668fb258a319cd-ct.nii", // another record
            "10_0_2_2-8000-c8a2e42b515041e8a6668fb258a319cc-ct.nii", // the same record on another server
        )
        (names + kept).forEach { File(cache.directory, it).writeText("x") }
        cache.removeFiles(address("http://127.0.0.1:8000"), "c8a2e42b515041e8a6668fb258a319cc")
        assertEquals(kept.sorted(), cache.directory.list()!!.sorted())
        cache.removeFiles(address("http://127.0.0.1:8000"), "../x") // not an id: nothing
        assertEquals(kept.sorted(), cache.directory.list()!!.sorted())
    }

    @Test fun copyReportsProgressAndChecksLength() = runBlocking {
        val data = ByteArray(1_200_000) { it.toByte() }
        val out = ByteArrayOutputStream()
        val reports = mutableListOf<Long>()
        ServerFileCache.copy(ByteArrayInputStream(data), out, data.size.toLong()) { reports += it }
        assertArrayEquals(data, out.toByteArray())
        assertEquals(data.size.toLong(), reports.last())
        assertTrue(reports.size in 2..4)
        try {
            ServerFileCache.copy(ByteArrayInputStream(data), ByteArrayOutputStream(), data.size + 1L) {}
            fail("A short download must fail")
        } catch (_: IOException) {
        }
    }

    @Test fun commitReplacesTheDestination() {
        val cache = ServerFileCache(folder.root)
        val part = cache.partFile("x.nii").apply { writeText("new") }
        val destination = folder.newFile("x.nii").apply { writeText("old") }
        ServerFileCache.commit(part, destination)
        assertEquals("new", destination.readText())
        assertFalse(part.exists())
    }

    // Downloads

    private fun serve(status: Int, body: ByteArray, onRequest: () -> Unit = {}): ServerAddress {
        val http = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        http.createContext("/files/") { exchange ->
            onRequest()
            exchange.sendResponseHeaders(status, if (body.isEmpty()) -1 else body.size.toLong())
            if (body.isNotEmpty()) exchange.responseBody.use { it.write(body) }
            exchange.close()
        }
        http.start()
        server = http
        return address("http://127.0.0.1:${http.address.port}")
    }

    @Test fun downloadsOnceAndReportsProgress() = runBlocking {
        val body = ByteArray(700_000) { (it % 251).toByte() }
        var requests = 0
        val address = serve(200, body) { requests++ }
        val cache = ServerFileCache(folder.newFolder("ServerFiles"))

        val events = cache.download(address, "rec-ct", "nii").toList()
        val name = "127_0_0_1-${address.text.substringAfterLast(':')}-rec-ct.nii"
        assertEquals(Download.Done(name), events.last())
        val progress = events.filterIsInstance<Download.Progress>()
        assertEquals(body.size.toLong(), progress.last().bytes)
        assertEquals(1.0, progress.last().fraction!!, 0.0)
        assertArrayEquals(body, cache.file(name)!!.readBytes())
        assertFalse(cache.partFile(name).exists())

        assertEquals(listOf(Download.Done(name)), cache.download(address, "rec-ct", "nii").toList())
        assertEquals(1, requests)
        assertEquals(body.size.toLong(), cache.size())
        cache.clear()
        assertNull(cache.file(name))
        assertEquals(0L, cache.size())
    }

    @Test fun missingFileIsFileNotFound() = runBlocking {
        val address = serve(404, ByteArray(0))
        val cache = ServerFileCache(folder.root)
        try {
            cache.download(address, "gone", "nii").toList()
            fail("Expected FileNotFound")
        } catch (_: HoloServerError.FileNotFound) {
        }
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    @Test fun deletedFileIsScanDeleted() = runBlocking {
        // The server's reply to a file that's gone (saved from GET /files/nope).
        val reply = checkNotNull(javaClass.classLoader?.getResource("error-file-not-found.json")).readBytes()
        val address = serve(404, reply)
        val cache = ServerFileCache(folder.root)
        try {
            cache.download(address, "gone", "nii").toList()
            fail("Expected ScanDeleted")
        } catch (_: HoloServerError.ScanDeleted) {
        }
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    /** Serves [plain] gzipped (Content-Encoding: gzip) to requests that accept it, as the server does the label map. */
    private fun serveGzip(plain: ByteArray, accepted: MutableList<String?>): ServerAddress {
        val packed = ByteArrayOutputStream().also { out -> GZIPOutputStream(out).use { it.write(plain) } }.toByteArray()
        val http = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        http.createContext("/files/") { exchange ->
            val encoding = exchange.requestHeaders.getFirst("Accept-Encoding")
            accepted += encoding
            val gzip = encoding?.contains("gzip") == true
            if (gzip) exchange.responseHeaders.add("Content-Encoding", "gzip")
            val body = if (gzip) packed else plain
            exchange.sendResponseHeaders(200, body.size.toLong())
            exchange.responseBody.use { it.write(body) }
            exchange.close()
        }
        http.start()
        server = http
        return address("http://127.0.0.1:${http.address.port}")
    }

    @Test fun keepGzipSavesTheCompressedFile() = runBlocking {
        val plain = ByteArray(500_000) { if (it % 1000 == 0) 7 else 0 } // mostly zeros, like a label map
        val accepted = mutableListOf<String?>()
        val address = serveGzip(plain, accepted)
        val cache = ServerFileCache(folder.root)

        val events = cache.download(address, "labels", "nii.gz", keepGzip = true).toList()
        val saved = cache.file((events.last() as Download.Done).name)!!.readBytes()
        assertTrue(saved.size < plain.size / 10)
        assertArrayEquals(plain, GZIPInputStream(saved.inputStream()).readBytes())
        // The size is known, so the progress has a total.
        assertEquals(saved.size.toLong(), events.filterIsInstance<Download.Progress>().last().total)

        // Without it, OkHttp asks for gzip itself and unpacks it.
        val unpacked = cache.download(address, "labels", "nii").toList()
        assertArrayEquals(plain, cache.file((unpacked.last() as Download.Done).name)!!.readBytes())
        assertEquals(listOf("gzip", "gzip"), accepted)
    }

    @Test fun stoppedDownloadLeavesNothing() = runBlocking {
        val address = serve(200, ByteArray(3_000_000))
        val cache = ServerFileCache(folder.root)
        // Stops after the first progress report, mid-download.
        cache.download(address, "big", "nii").first { it is Download.Progress && it.bytes > 0 }
        val name = ServerFileCache.fileName("big", "nii", ServerFileCache.cacheKey(address))!!
        assertNull(cache.file(name))
        assertFalse(cache.partFile(name).exists())
    }

    @Test fun unreachableServer() = runBlocking {
        val cache = ServerFileCache(folder.root)
        try {
            cache.download(address("http://127.0.0.1:1"), "x", "nii").toList()
            fail("Expected Unreachable")
        } catch (_: HoloServerError.Unreachable) {
        }
    }
}
