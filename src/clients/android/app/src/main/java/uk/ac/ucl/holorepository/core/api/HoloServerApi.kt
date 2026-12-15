package uk.ac.ucl.holorepository.core.api

import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import retrofit2.HttpException
import retrofit2.Retrofit
import retrofit2.converter.kotlinx.serialization.asConverterFactory
import retrofit2.http.Body
import retrofit2.http.DELETE
import retrofit2.http.GET
import retrofit2.http.PATCH
import retrofit2.http.Path

/** The server's routes the app uses (the same as iOS `HoloServerClient`). It never uploads scans. */
interface HoloServerApi {
    /** `GET /records`: every finished record, newest first. */
    @GET("records")
    suspend fun records(): List<ApiRecord>

    /** `PATCH /records/{id}`: sets the record's name for everyone using the server (204). */
    @PATCH("records/{id}")
    suspend fun rename(@Path("id") id: String, @Body body: ApiRecordRename)

    /** `DELETE /records/{id}`: deletes the scan and everything found on it (204). */
    @DELETE("records/{id}")
    suspend fun delete(@Path("id") id: String)
}

/** How the server's JSON is read: unknown keys ignored, so a newer server doesn't break the app. */
val HoloJson = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
}

/** Why a server request failed, in plain words for the screen (the iOS `HoloServerError` wording). */
sealed class HoloServerError(message: String) : Exception(message) {
    class InvalidAddress : HoloServerError("The server address isn't valid. It should look like http://192.168.1.20:8000.")
    class Unreachable : HoloServerError("Can't reach the HoloRepository server. Check it's running and that this phone is on the same network.")
    class NotAHoloRepositoryServer : HoloServerError("That address answered, but it isn't a HoloRepository server.")
    class FileNotFound : HoloServerError("The server no longer has this file. Refresh the list and try again.")
    /** The server says the record or its file is gone (`record_not_found`, `file_not_found`). */
    class ScanDeleted : HoloServerError("This scan has been deleted from the server.")
    /** The scan's job is still running, or one of its files is being downloaded (`job_not_finished`, `file_in_use`). */
    class ScanInUse : HoloServerError("This scan is in use on the server. Try again in a moment.")
    /** The server is older than rename and delete (`PATCH`/`DELETE /records/{id}` answer 404 without a code). */
    class ServerNeedsUpdate : HoloServerError("This server needs updating to rename or delete scans.")
    /** The server refused the name (422). */
    class InvalidName : HoloServerError("A name needs 1 to ${ApiRecord.MAX_NAME_LENGTH} characters.")
    class UnexpectedStatus(code: Int) : HoloServerError("The server couldn't answer (error $code). Try again in a moment.")

    companion object {
        /** The error for a failed reply, as iOS `HoloServerClient.error`. The server's error replies carry a `code`:
         *  `record_not_found` and `file_not_found` mean the scan was deleted; `job_not_finished` and `file_in_use`
         *  that it's busy. A 404 without one isn't from a HoloRepository server, except for a file ([isFile]), which
         *  older servers (before the codes) answered that way, and for `records/{id}` ([isRecordChange]), which
         *  servers before rename and delete don't have. */
        fun of(status: Int, body: String?, isFile: Boolean, isRecordChange: Boolean = false): HoloServerError {
            val code = body?.let { runCatching { HoloJson.decodeFromString<ApiErrorReply>(it) }.getOrNull() }?.code
            return when {
                code == "record_not_found" || code == "file_not_found" -> ScanDeleted()
                code == "job_not_finished" || code == "file_in_use" -> ScanInUse()
                status == 404 && code == null && isFile -> FileNotFound()
                (status == 404 || status == 405) && code == null && isRecordChange -> ServerNeedsUpdate()
                status == 404 && code == null -> NotAHoloRepositoryServer()
                status == 422 -> InvalidName()
                else -> UnexpectedStatus(status)
            }
        }
    }
}

/** Reads from one HoloRepository server, and renames or deletes its records. Made again when the address changes (see `ServerRepository`). */
class HoloServerClient(val address: ServerAddress) {
    private val api: HoloServerApi = Retrofit.Builder()
        .baseUrl(address.baseUrl)
        .client(
            OkHttpClient.Builder()
                .connectTimeout(15, TimeUnit.SECONDS)
                .readTimeout(60, TimeUnit.SECONDS)
                .build()
        )
        .addConverterFactory(HoloJson.asConverterFactory("application/json".toMediaType()))
        .build()
        .create(HoloServerApi::class.java)

    /** `GET /records`. Throws [HoloServerError]. */
    suspend fun records(): List<ApiRecord> = call { api.records() }

    /** `PATCH /records/{id}`. [name] should come from [ApiRecord.validName]. Throws [HoloServerError]. */
    suspend fun rename(id: String, name: String) = call(isRecordChange = true) { api.rename(id, ApiRecordRename(name)) }

    /** `DELETE /records/{id}`. Throws [HoloServerError]. */
    suspend fun delete(id: String) = call(isRecordChange = true) { api.delete(id) }

    private suspend fun <T> call(isRecordChange: Boolean = false, block: suspend () -> T): T = try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (e: HttpException) {
        val body = runCatching { e.response()?.errorBody()?.string() }.getOrNull()
        throw HoloServerError.of(e.code(), body, isFile = false, isRecordChange = isRecordChange)
    } catch (e: SerializationException) {
        throw HoloServerError.NotAHoloRepositoryServer()
    } catch (e: IllegalArgumentException) {
        // kotlinx.serialization reports some malformed JSON this way.
        throw HoloServerError.NotAHoloRepositoryServer()
    } catch (e: IOException) {
        throw HoloServerError.Unreachable()
    }
}
