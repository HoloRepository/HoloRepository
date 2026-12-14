package uk.ac.ucl.holorepository.core.data

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.model.AppRole

private val Context.settingsDataStore: DataStore<Preferences> by preferencesDataStore(name = "settings")

/** What is saved on this phone: the role and the server address (as iOS `AppState` and `HoloServerSettings`). */
class SettingsRepository(private val dataStore: DataStore<Preferences>) {
    constructor(context: Context) : this(context.settingsDataStore)

    /** The saved role, or null to show the role picker. */
    val role: Flow<AppRole?> = dataStore.data.map { prefs ->
        prefs[ROLE]?.let { saved -> AppRole.entries.firstOrNull { it.name == saved } }
    }

    suspend fun setRole(role: AppRole?) {
        dataStore.edit { prefs -> if (role == null) prefs.remove(ROLE) else prefs[ROLE] = role.name }
    }

    /** The HoloRepository server address as saved (checked when it was saved), or the emulator default. */
    val serverAddress: Flow<String> = dataStore.data.map { prefs -> prefs[SERVER_ADDRESS] ?: ServerAddress.DEFAULT }

    suspend fun setServerAddress(address: ServerAddress) {
        dataStore.edit { prefs -> prefs[SERVER_ADDRESS] = address.text }
    }

    private companion object {
        val ROLE = stringPreferencesKey("appRole")
        val SERVER_ADDRESS = stringPreferencesKey("holoServerAddress")
    }
}
