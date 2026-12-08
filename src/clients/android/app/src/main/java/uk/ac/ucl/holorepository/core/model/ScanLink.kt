package uk.ac.ucl.holorepository.core.model

import java.net.URI
import java.net.URISyntaxException
import uk.ac.ucl.holorepository.core.api.ServerAddress

/**
 * A link to one server record, as carried by a QR code or pasted by hand (a port of iOS `ScanLink.swift`; keep the
 * two in step).
 *
 * [parse] is the one place that reads links, and accepts every form iOS does:
 * - `holorepository://record/<id>?server=<address>` (what the apps' QR codes contain)
 * - an http(s) URL with the id after `/record/` or `/records/`, or in a `record` or `id` query item; the server is
 *   then that URL's own address, unless a `server` query item says otherwise
 * - a bare record id
 */
data class ScanLink(
    val recordId: String,
    /** The server the record is on, e.g. "http://192.168.1.20:8000", when the link says. */
    val serverAddress: String?,
) {
    /** The link this app puts in its QR codes, e.g. `holorepository://record/<id>?server=http://192.168.1.20:8000`. */
    fun build(): String = buildString {
        append(SCHEME).append("://record/").append(recordId)
        if (serverAddress != null) append("?server=").append(encodeQueryValue(serverAddress))
    }

    override fun toString() = build()

    companion object {
        const val SCHEME = "holorepository"

        /** The link for a record on a server (as iOS `ScanLink(recordID:serverAddress:).url`). */
        fun build(recordId: String, serverAddress: String): String = ScanLink(recordId, serverAddress).build()

        /** Reads a scanned or pasted link, or null if it doesn't name a record. */
        fun parse(text: String): ScanLink? {
            val trimmed = text.trim()
            if (isValidRecordId(trimmed)) return ScanLink(trimmed, null)
            val uri = try { URI(trimmed) } catch (e: URISyntaxException) { return null }
            val scheme = uri.scheme?.lowercase() ?: return null
            val query = queryItems(uri.rawQuery)
            fun queryValue(name: String) = query.firstOrNull { it.first.lowercase() == name }?.second
            val server = queryValue("server")?.let { ServerAddress.parse(it)?.text }

            return when (scheme) {
                SCHEME -> {
                    // holorepository://record/<id>: "record" is the host, the id the first path segment.
                    val parts = listOf(uri.host ?: "") + pathSegments(uri)
                    if (parts.first().lowercase() != "record" || parts.size < 2 || !isValidRecordId(parts[1])) null
                    else ScanLink(parts[1], server)
                }
                "http", "https" -> {
                    val parts = pathSegments(uri)
                    var id = queryValue("record") ?: queryValue("id")
                    if (id == null) {
                        val index = parts.indexOfFirst { it.lowercase() == "record" || it.lowercase() == "records" }
                        if (index >= 0 && index + 1 < parts.size) id = parts[index + 1]
                    }
                    if (id == null || !isValidRecordId(id)) null else ScanLink(id, server ?: origin(uri))
                }
                else -> null
            }
        }

        /** Letters, digits, '-' and '_' only (the server's ids are like that), so an id can't reach into a path. */
        fun isValidRecordId(text: String): Boolean =
            text.length in 1..128 && text.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' || it == '_' }

        /** The path's non-empty segments, decoded. */
        private fun pathSegments(uri: URI): List<String> =
            (uri.path ?: "").split('/').filter { it.isNotEmpty() }

        /** `name=value` pairs, percent-decoded ('+' stays '+', as iOS `URLComponents.queryItems`). */
        private fun queryItems(rawQuery: String?): List<Pair<String, String?>> =
            rawQuery.orEmpty().split('&').filter { it.isNotEmpty() }.map { item ->
                val equals = item.indexOf('=')
                if (equals < 0) decode(item) to null
                else decode(item.substring(0, equals)) to decode(item.substring(equals + 1))
            }

        /** "http://host:port" of a URL, or null if it has no host. */
        private fun origin(uri: URI): String? {
            val host = uri.host?.takeIf { it.isNotEmpty() } ?: return null
            return buildString {
                append(uri.scheme).append("://").append(host)
                if (uri.port >= 0) append(':').append(uri.port)
            }
        }

        private fun decode(text: String): String {
            if ('%' !in text) return text
            val bytes = java.io.ByteArrayOutputStream()
            var i = 0
            while (i < text.length) {
                val c = text[i]
                if (c == '%' && i + 2 < text.length) {
                    val byte = text.substring(i + 1, i + 3).toIntOrNull(16)
                    if (byte != null) { bytes.write(byte); i += 3; continue }
                }
                bytes.write(c.toString().toByteArray(Charsets.UTF_8))
                i++
            }
            return bytes.toString(Charsets.UTF_8.name())
        }

        /**
         * Percent-encodes a query value the way iOS `URLComponents` does for these addresses: ':' and '/' stay as
         * they are, so both apps make the same link; characters that would end the value ('&', '=', '+', '#') or
         * aren't allowed in a URL are encoded.
         */
        private fun encodeQueryValue(text: String): String = buildString {
            for (byte in text.toByteArray(Charsets.UTF_8)) {
                val c = (byte.toInt() and 0xFF).toChar()
                if (c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c in "-._~:/@!$'()*,;?") append(c)
                else append('%').append("%02X".format(byte.toInt() and 0xFF))
            }
        }
    }
}
