package uk.ac.ucl.holorepository.core.data

import kotlinx.coroutines.CancellationException
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloServerError
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.model.ScanLink

/**
 * Finds a scan link's record on its server (as iOS `ScanLinkResolver`). Every way of opening a link goes through
 * here: Scan QR (camera and paste) and holorepository:// links from outside the app.
 *
 * Uses the link's server if it names one, else the saved address. It never changes the saved address, so a QR code
 * can't move the app to another server.
 */
class LinkOpener(
    /** `GET /records` on a server; throws [HoloServerError]. The API has no `GET /records/{id}`. */
    private val records: suspend (address: String) -> List<ApiRecord>,
) {
    sealed interface Result {
        /** The record, and the address of the server it was found on. */
        data class Found(val record: ApiRecord, val serverAddress: String) : Result
        data class Failed(val message: String) : Result
    }

    suspend fun resolve(link: ScanLink, savedAddress: String): Result {
        val address = ServerAddress.parse(link.serverAddress ?: savedAddress)?.text
            ?: return Result.Failed(HoloServerError.InvalidAddress().message.orEmpty())
        return try {
            val record = records(address).firstOrNull { it.id == link.recordId }
                ?: return Result.Failed("The server at $address doesn't have this scan. It may have been deleted, or the code may be for a different server.")
            Result.Found(record, address)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Result.Failed("${e.message ?: "The server couldn't answer. Try again in a moment."}\n\nServer: $address")
        }
    }
}
