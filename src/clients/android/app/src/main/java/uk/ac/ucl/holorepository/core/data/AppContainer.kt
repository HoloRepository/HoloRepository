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
}
