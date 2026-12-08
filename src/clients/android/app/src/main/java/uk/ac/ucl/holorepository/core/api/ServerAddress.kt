package uk.ac.ucl.holorepository.core.api

import java.net.URI

/** A checked HoloRepository server address: an http(s) URL with a host (as iOS `HoloServerSettings.url(from:)`). */
@JvmInline
value class ServerAddress private constructor(val text: String) {
    /** The address with a trailing slash, as Retrofit wants its base URL. */
    val baseUrl: String get() = if (text.endsWith("/")) text else "$text/"

    override fun toString() = text

    companion object {
        /** The computer running the Android emulator, where the server runs during development. A phone needs the
         *  computer's Wi-Fi address instead. */
        const val DEFAULT = "http://10.0.2.2:8000"

        /** An http(s) URL with a host, or null. A missing scheme is taken as http; surrounding spaces are ignored. */
        fun parse(input: String): ServerAddress? {
            var text = input.trim()
            if (text.isEmpty()) return null
            if (!text.contains("://")) text = "http://$text"
            val uri = try { URI(text) } catch (e: Exception) { return null }
            val scheme = uri.scheme?.lowercase() ?: return null
            if (scheme != "http" && scheme != "https") return null
            if (uri.host.isNullOrEmpty()) return null
            return ServerAddress(text.trimEnd('/'))
        }
    }
}
