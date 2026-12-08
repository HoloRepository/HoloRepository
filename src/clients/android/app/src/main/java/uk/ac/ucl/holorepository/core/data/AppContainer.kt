package uk.ac.ucl.holorepository.core.data

import android.content.Context

/** The app's shared objects, made once (no DI framework). Reached from screens through `HoloRepositoryApplication`. */
class AppContainer(context: Context) {
    val settings = SettingsRepository(context.applicationContext)
    val server = ServerRepository(settings)
}
