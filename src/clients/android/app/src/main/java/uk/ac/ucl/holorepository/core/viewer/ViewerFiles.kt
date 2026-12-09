package uk.ac.ucl.holorepository.core.viewer

import java.io.File

/**
 * Where the viewer page and the scan files it loads are served from (the Android version of iOS
 * `ViewerSchemeHandler`). The page is served by `WebViewAssetLoader` from the app's assets on a https origin, because
 * NiiVue `fetch`es each file and a file:// page can't. Files from the HoloRepository server are served from
 * `ServerFileCache` as `server/<name>`, relative to the page, on the same origin (the page's CSP allows only 'self').
 * Nothing else is served, and the page never uses the network.
 */
object ViewerFiles {
    const val ORIGIN = "https://appassets.androidplatform.net"
    const val ASSETS_PATH = "/assets/"
    const val PAGE_URL = "$ORIGIN/assets/viewer/holo_viewer.html"
    /** Path prefix, relative to the page, for files in the server file cache (as iOS `ViewerSchemeHandler.serverPrefix`). */
    const val SERVER_PREFIX = "server/"
    /** Path, under the origin, of files in the server file cache. */
    const val SERVER_PATH = "/assets/viewer/server/"

    /** The cached file for a `server/<name>` request, or null for names the cache never makes (no folders, no dots first). */
    fun serverFile(directory: File, name: String): File? {
        if (!isSafeName(name)) return null
        return File(directory, name).takeIf { it.isFile }
    }

    /** Cache names are ASCII letters, digits, '-', '_' and dots (see `ServerFileCache.fileName`). */
    fun isSafeName(name: String): Boolean =
        name.isNotEmpty() && !name.startsWith('.') && name.all { it.isLetterOrDigit() && it.code < 128 || it in "-_." }

    /**
     * The Content-Type for a served file. Gzip files are sent as they are (no Content-Encoding), so the page gets the
     * compressed bytes and NiiVue decompresses them, as on iOS.
     */
    fun mimeType(name: String): String = when (name.substringAfterLast('.', "").lowercase()) {
        "html" -> "text/html"
        "js" -> "text/javascript"
        "json" -> "application/json"
        "txt" -> "text/plain"
        "png" -> "image/png"
        "jpg", "jpeg" -> "image/jpeg"
        "gz" -> "application/gzip"
        else -> "application/octet-stream" // .mz3, .nii
    }
}
