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
import retrofit2.http.GET

/** The server's routes the app uses (the same as iOS `HoloServerClient`). Viewing only: it never uploads. */
interface HoloServerApi {
    /** `GET /records`: every finished record, newest first. */
    @GET("records")
    suspend fun records(): List<ApiRecord>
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
    class UnexpectedStatus(code: Int) : HoloServerError("The server couldn't answer (error $code). Try again in a moment.")
}

/** Reads from one HoloRepository server. Made again when the address changes (see `ServerRepository`). */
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

    private suspend fun <T> call(block: suspend () -> T): T = try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (e: HttpException) {
        throw if (e.code() == 404) HoloServerError.NotAHoloRepositoryServer() else HoloServerError.UnexpectedStatus(e.code())
    } catch (e: SerializationException) {
        throw HoloServerError.NotAHoloRepositoryServer()
    } catch (e: IllegalArgumentException) {
        // kotlinx.serialization reports some malformed JSON this way.
        throw HoloServerError.NotAHoloRepositoryServer()
    } catch (e: IOException) {
        throw HoloServerError.Unreachable()
    }
}
