package uk.ac.ucl.holorepository.core.data

import java.io.File
import java.io.IOException
import java.net.URI
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import uk.ac.ucl.holorepository.core.api.HoloServerError
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.model.ScanLink

/**
 * Server files downloaded for the viewer, as iOS `ServerFileCache`: one flat folder (`cacheDir/ServerFiles`, which
 * Android may clear when space is low), each file named `<server key>-<file id>.<ext>` so two servers' files never
 * share a name. Each file is downloaded once. A download is written to a hidden temporary file and renamed when
 * complete, so a stopped download never looks finished.
 */
class ServerFileCache(
    val directory: File,
    private val http: OkHttpClient = defaultClient,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    /** What a download reports: bytes so far (and the total, when the server sends it), then the cached name. */
    sealed interface Download {
        data class Progress(val bytes: Long, val total: Long?) : Download {
            /** 0...1, or null when the total isn't known. */
            val fraction: Double? get() = total?.takeIf { it > 0 }?.let { (bytes.toDouble() / it).coerceIn(0.0, 1.0) }
        }
        data class Done(val name: String) : Download
    }

    private val locks = ConcurrentHashMap<String, Mutex>()

    /** A cached file by name, or null if it isn't there (or the name could reach outside the folder). */
    fun file(name: String): File? {
        if (name.isEmpty() || name.contains('/') || name.startsWith('.')) return null
        return File(directory, name).takeIf { it.isFile }
    }

    /**
     * Downloads `GET /files/{fileId}` from [address] once, straight to disk, and emits [Download.Done] with its name
     * in the cache (at once when it's already there). Cancelling the collector stops the download and removes the
     * partial file. Throws [HoloServerError].
     *
     * With [keepGzip] the app asks for gzip itself, so OkHttp doesn't unpack it: the file is saved as the server sent
     * it (the label map, about 50 times smaller, with a known size for the progress) and should be named `.nii.gz`.
     * NiiVue reads it either way, as it checks the bytes, not the name.
     */
    fun download(address: ServerAddress, fileId: String, extension: String, keepGzip: Boolean = false): Flow<Download> = flow {
        val name = fileName(fileId, extension, cacheKey(address)) ?: throw HoloServerError.FileNotFound()
        locks.getOrPut(name) { Mutex() }.withLock {
            if (file(name) == null) fetch(address.baseUrl + "files/" + fileId, name, keepGzip) { emit(it) }
        }
        emit(Download.Done(name))
    }.flowOn(io)

    /** Downloads [url] to [name], through a temporary file in the same folder. */
    private suspend fun fetch(url: String, name: String, keepGzip: Boolean, report: suspend (Download.Progress) -> Unit) {
        directory.mkdirs()
        val part = partFile(name)
        val request = Request.Builder().url(url).get()
        if (keepGzip) request.header("Accept-Encoding", "gzip")
        val call = http.newCall(request.build())
        try {
            coroutineScope {
                // A blocked socket read doesn't see coroutine cancellation; cancelling the call ends it.
                val watcher = launch { try { awaitCancellation() } finally { call.cancel() } }
                try {
                    call.execute().use { response ->
                        if (!response.isSuccessful) {
                            val body = runCatching { response.body.string() }.getOrNull()
                            throw HoloServerError.of(response.code, body, isFile = true)
                        }
                        val body = response.body
                        val total = body.contentLength().takeIf { it >= 0 }
                        report(Download.Progress(0, total))
                        body.byteStream().use { input ->
                            part.outputStream().use { output ->
                                copy(input, output, total) { bytes -> ensureActive(); report(Download.Progress(bytes, total)) }
                            }
                        }
                    }
                } finally {
                    watcher.cancel()
                }
            }
            commit(part, File(directory, name))
        } catch (e: CancellationException) {
            part.delete()
            throw e
        } catch (e: HoloServerError) {
            part.delete()
            throw e
        } catch (e: IOException) {
            part.delete()
            // Cancelling the call (above) ends a blocked read with an IOException: that's a stop, not a network error.
            currentCoroutineContext().ensureActive()
            throw HoloServerError.Unreachable()
        }
    }

    /** Total size of the cached files, in bytes. */
    suspend fun size(): Long = withContext(io) {
        directory.walkBottomUp().filter { it.isFile }.sumOf { it.length() }
    }

    /** Deletes every cached file (downloads, and organs split from them). */
    suspend fun clear() = withContext(io) {
        directory.listFiles()?.forEach { it.deleteRecursively() }
        Unit
    }

    /** Deletes everything cached for one record from one server: its downloads and the organs cut from them (as iOS
     *  `removeFiles`). Every such file is named "<server>-<record id>-…". */
    suspend fun removeFiles(address: ServerAddress, recordId: String) = withContext(io) {
        if (!ScanLink.isValidRecordId(recordId)) return@withContext
        val prefix = "${cacheKey(address)}-$recordId-"
        directory.listFiles()?.filter { it.name.startsWith(prefix) || it.name.startsWith(".$prefix") }
            ?.forEach { it.delete() }
        Unit
    }

    /** The hidden temporary file a download of [name] is written to; never served, never taken as finished. */
    internal fun partFile(name: String) = File(directory, ".$name.part")

    companion object {
        const val FOLDER = "ServerFiles"
        private const val CHUNK = 64 * 1024
        /** Progress is reported about this often (bytes), plus at the end. */
        private const val REPORT_EVERY = 512 * 1024L

        /** As iOS `HoloServerClient.download`: 15 s to connect, 300 s without data before giving up. */
        private val defaultClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .connectTimeout(15, TimeUnit.SECONDS)
                .readTimeout(300, TimeUnit.SECONDS)
                .build()
        }

        /**
         * The server's host and port as file-name text, e.g. "10_0_2_2-8000", as iOS `HoloServerClient.cacheKey`:
         * every host character that isn't an ASCII letter or digit becomes '_'; the port defaults to 443 for https
         * and 80 otherwise.
         */
        fun cacheKey(address: ServerAddress): String {
            val uri = URI(address.text)
            val host = (uri.host ?: "").removeSurrounding("[", "]")
                .map { if (it.code < 128 && it.isLetterOrDigit()) it else '_' }.joinToString("")
            val port = if (uri.port != -1) uri.port else if (uri.scheme.equals("https", ignoreCase = true)) 443 else 80
            return "$host-$port"
        }

        /**
         * File name for a server's file id, e.g. "10_0_2_2-8000-1a2b-mesh-textured.mz3", as iOS
         * `ServerFileCache.fileName`. Null for ids that aren't plain ASCII letters, digits, '-' and '_', so an id can
         * never point outside the folder.
         */
        fun fileName(fileId: String, extension: String, server: String): String? {
            val name = "$server-$fileId"
            if (fileId.isEmpty() || !name.all { it.code < 128 && (it.isLetterOrDigit() || it == '-' || it == '_') }) return null
            return "$name.$extension"
        }

        /** Copies [input] to [output], calling [onProgress] every [REPORT_EVERY] bytes and once at the end. */
        internal suspend fun copy(
            input: java.io.InputStream,
            output: java.io.OutputStream,
            total: Long?,
            onProgress: suspend (Long) -> Unit,
        ) {
            val buffer = ByteArray(CHUNK)
            var bytes = 0L
            var reported = 0L
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                output.write(buffer, 0, read)
                bytes += read
                if (bytes - reported >= REPORT_EVERY) { reported = bytes; onProgress(bytes) }
            }
            if (reported != bytes || bytes == 0L) onProgress(bytes)
            if (total != null && bytes != total) throw IOException("Download ended early ($bytes of $total bytes)")
        }

        /** Moves a finished download into place. */
        internal fun commit(part: File, destination: File) {
            destination.delete()
            if (!part.renameTo(destination)) throw IOException("Couldn't save ${destination.name}")
        }
    }
}
