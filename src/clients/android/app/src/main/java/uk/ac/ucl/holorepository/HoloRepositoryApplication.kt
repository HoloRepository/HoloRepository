package uk.ac.ucl.holorepository

import android.app.Application
import uk.ac.ucl.holorepository.core.data.AppContainer

class HoloRepositoryApplication : Application() {
    lateinit var container: AppContainer
        private set

    override fun onCreate() {
        super.onCreate()
        container = AppContainer(this)
    }
}
