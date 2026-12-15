package uk.ac.ucl.holorepository.core.data

import kotlinx.coroutines.flow.Flow
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloServerClient
import uk.ac.ucl.holorepository.core.api.HoloServerError
import uk.ac.ucl.holorepository.core.api.ServerAddress

/** The HoloRepository server in Settings: its address, and a client for it that is made again when it changes. */
class ServerRepository(private val settings: SettingsRepository) {
    val address: Flow<String> = settings.serverAddress

    suspend fun setAddress(address: ServerAddress) = settings.setServerAddress(address)

    @Volatile private var client: HoloServerClient? = null

    /** The client for `address`, reused while the address stays the same. */
    fun client(address: ServerAddress): HoloServerClient =
        client?.takeIf { it.address == address } ?: HoloServerClient(address).also { client = it }

    /** `GET /records` on the server at `addressText`. Throws [HoloServerError]. */
    suspend fun records(addressText: String): List<ApiRecord> = client(addressText).records()

    /** `PATCH /records/{id}` on the server at `addressText`. Throws [HoloServerError]. */
    suspend fun rename(addressText: String, id: String, name: String) = client(addressText).rename(id, name)

    /** `DELETE /records/{id}` on the server at `addressText`. Throws [HoloServerError]. */
    suspend fun delete(addressText: String, id: String) = client(addressText).delete(id)

    private fun client(addressText: String): HoloServerClient =
        client(ServerAddress.parse(addressText) ?: throw HoloServerError.InvalidAddress())
}
