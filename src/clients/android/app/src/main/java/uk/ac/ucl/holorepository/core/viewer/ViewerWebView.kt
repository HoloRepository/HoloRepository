package uk.ac.ucl.holorepository.core.viewer

import android.annotation.SuppressLint
import android.graphics.Color
import android.net.Uri
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.webkit.RenderProcessGoneDetail
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.background
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import androidx.webkit.WebViewAssetLoader
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import uk.ac.ucl.holorepository.BuildConfig
import uk.ac.ucl.holorepository.ui.theme.HoloTheme
import java.io.File
import java.io.FileInputStream

/**
 * The shared web viewer (holo_viewer.html, copied from the iOS app at build time) in a transparent WebView, drawn on
 * the dark viewer background. The page and its files come only from [ViewerFiles]; nothing loads from the network.
 * The WebView is destroyed when it leaves the screen.
 *
 * @param serverFilesDir the server file cache, served to the page as `server/<name>`.
 * @param accessibilityText read by TalkBack, e.g. "3D model of Scan 1a2b3c4d".
 * @param bridge talks to the page; attached to the new WebView before the page loads, detached when it's destroyed.
 * @param onRenderProcessGone the page's renderer stopped (e.g. out of memory); the WebView can't be used again.
 */
@Composable
fun ViewerWebView(
    serverFilesDir: File,
    accessibilityText: String,
    bridge: ViewerBridge,
    modifier: Modifier = Modifier,
    onRenderProcessGone: () -> Unit = {},
) {
    AndroidView(
        modifier = modifier.background(HoloTheme.colors.viewerBackground),
        factory = { context ->
            WebView.setWebContentsDebuggingEnabled(BuildConfig.DEBUG)
            val loader = assetLoader(context, serverFilesDir)
            WebView(context).apply {
                // With the default WRAP_CONTENT height, the WebView sizes the page to its content and the page's
                // `height: 100%` comes out as 0, so nothing would be drawn.
                layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                configure()
                contentDescription = "$accessibilityText. $HINT"
                webViewClient = ViewerClient(loader, onRenderProcessGone)
                installBridge(bridge)
                loadUrl(ViewerFiles.PAGE_URL)
            }
        },
        update = { it.contentDescription = "$accessibilityText. $HINT" },
        onRelease = { webView ->
            bridge.detach()
            webView.removeJavascriptInterface(NATIVE_NAME)
            webView.stopLoading()
            webView.destroy()
        },
    )
}

private const val HINT = "Drag to rotate, pinch to zoom, tap a structure to name it."
private const val TAG = "ViewerWebView"
/** The JavaScript interface the shim forwards to. */
private const val NATIVE_NAME = "holoViewerAndroid"

/**
 * The page posts to `window.webkit.messageHandlers.holoViewer` (WKWebView's API) and stays unchanged: this shim,
 * run before the page's own scripts and only on the asset loader's origin, defines that object and forwards each
 * message as JSON to the [NATIVE_NAME] interface.
 */
private val SHIM = """
    (function () {
      var native = window.$NATIVE_NAME;
      if (!native) return;
      window.webkit = window.webkit || {};
      window.webkit.messageHandlers = window.webkit.messageHandlers || {};
      window.webkit.messageHandlers.holoViewer = {
        postMessage: function (message) { native.postMessage(JSON.stringify(message)); }
      };
    })();
""".trimIndent()

/**
 * Connects [bridge] to this WebView: page messages arrive on a WebView thread and are handed to the bridge on the
 * main thread, only while the WebView shows the viewer page; scripts run with `evaluateJavascript`.
 */
private fun WebView.installBridge(bridge: ViewerBridge) {
    if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
        Log.w(TAG, "DOCUMENT_START_SCRIPT not supported")
        bridge.fail("This phone's Android System WebView is too old to show the viewer. Update it from Google Play.")
        return
    }
    val webView = this
    addJavascriptInterface(object {
        @JavascriptInterface
        fun postMessage(json: String) {
            webView.post {
                // The interface object is on every page; only the viewer page's messages are taken.
                if (webView.url?.startsWith(ViewerFiles.ORIGIN + "/") == true) bridge.receive(json)
            }
        }
    }, NATIVE_NAME)
    WebViewCompat.addDocumentStartJavaScript(this, SHIM, setOf(ViewerFiles.ORIGIN))
    bridge.attach { script ->
        evaluateJavascript(script) { }
    }
}

@SuppressLint("SetJavaScriptEnabled")
private fun WebView.configure() {
    settings.apply {
        javaScriptEnabled = true
        allowFileAccess = false
        allowContentAccess = false
        mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        // The page handles pinch zoom itself.
        setSupportZoom(false)
        builtInZoomControls = false
        displayZoomControls = false
    }
    setBackgroundColor(Color.TRANSPARENT)
    // The page handles drags itself; the WebView must not scroll or glow.
    isVerticalScrollBarEnabled = false
    isHorizontalScrollBarEnabled = false
    overScrollMode = View.OVER_SCROLL_NEVER
    // The page takes every gesture (rotate, zoom, and the one-finger drag that measures): no parent may take a
    // drag from it once it has started.
    @Suppress("ClickableViewAccessibility")
    setOnTouchListener { view, event ->
        if (event.actionMasked == android.view.MotionEvent.ACTION_DOWN) view.parent?.requestDisallowInterceptTouchEvent(true)
        false
    }
}

private fun assetLoader(context: android.content.Context, serverFilesDir: File): WebViewAssetLoader =
    WebViewAssetLoader.Builder()
        // Registered first: the server files are under the assets path, and the first handler with a match answers.
        .addPathHandler(ViewerFiles.SERVER_PATH, ServerFilesHandler(serverFilesDir))
        .addPathHandler(ViewerFiles.ASSETS_PATH, WebViewAssetLoader.AssetsPathHandler(context))
        .build()

/** Serves `server/<name>` from the file cache, streamed from disk so a large CT is never in memory whole. */
private class ServerFilesHandler(private val directory: File) : WebViewAssetLoader.PathHandler {
    override fun handle(path: String): WebResourceResponse {
        val file = ViewerFiles.serverFile(directory, path)
            ?: return WebResourceResponse("text/plain", null, 404, "Not Found", emptyMap(), null)
        // Status 200 with a length: NiiVue treats a response without a status as a failed download.
        return WebResourceResponse(
            ViewerFiles.mimeType(file.name), null, 200, "OK",
            mapOf("Content-Length" to file.length().toString()),
            FileInputStream(file),
        )
    }
}

private class ViewerClient(
    private val loader: WebViewAssetLoader,
    private val onRenderProcessGone: () -> Unit,
) : WebViewClient() {
    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? =
        loader.shouldInterceptRequest(request.url)

    /** The page never navigates; anything else (a stray link) is blocked. */
    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
        !request.url.isViewerPage()

    override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
        Log.w(TAG, "Viewer renderer gone (crashed: ${detail.didCrash()})")
        onRenderProcessGone()
        return true // the app stays open; the screen shows an error instead of the WebView
    }

    private fun Uri.isViewerPage() = toString() == ViewerFiles.PAGE_URL
}
