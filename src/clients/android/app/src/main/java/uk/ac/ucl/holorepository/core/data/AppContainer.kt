package uk.ac.ucl.holorepository.core.data

import android.content.Context
import java.io.File

/** The app's shared objects, made once (no DI framework). Reached from screens through `HoloRepositoryApplication`. */
class AppContainer(context: Context) {
    val settings = SettingsRepository(context.applicationContext)
    val server = ServerRepository(settings)
    val linkOpener = LinkOpener(server::records)
    val openedScans = OpenedScansStore(File(context.applicationContext.filesDir, OpenedScansStore.FILE_NAME))
    val files = ServerFileCache(File(context.applicationContext.cacheDir, ServerFileCache.FOLDER))
    /** assets/server_labels.json, copied from the iOS app at build time if it's there; read once, when first needed. */
    private val bundledLabels by lazy {
        runCatching { context.applicationContext.assets.open("server_labels.json").bufferedReader().use { it.readText() } }
            .getOrNull()?.let(ServerLabelCatalogue::table).orEmpty()
    }
    val organs = ServerOrgansCache(files, bundledLabels = { bundledLabels })
    val scanLoader = ServerScanLoader(files, organs)
    /** Pins and measurements, one JSON file per scan, on this phone only. */
    val annotationsDir = File(context.applicationContext.filesDir, ScanAnnotationsStore.FOLDER)
}
