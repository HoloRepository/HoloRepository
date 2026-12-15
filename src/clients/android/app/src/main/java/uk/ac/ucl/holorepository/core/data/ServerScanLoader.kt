package uk.ac.ucl.holorepository.core.data

import kotlinx.coroutines.CancellationException
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloServerError
import uk.ac.ucl.holorepository.core.api.ServerAddress

/** What the viewer can show for a server record (iOS `ServerScanContent`). */
sealed interface ServerScanContent {
    /** Cut into organs: one mesh per structure. */
    data class Organs(val organs: ServerOrgans) : ServerScanContent
    /** The whole textured mesh, drawn with the tissue shader, when the organs can't be cut out (no `mesh_parts`). */
    data class WholeModel(val meshName: String) : ServerScanContent
}

/** Gets a server record ready for the viewer, for the doctor and the patient alike (iOS `ServerScanLoader`). */
class ServerScanLoader(
    private val files: ServerFileCache,
    private val organs: ServerOrgansCache,
    private val log: (String) -> Unit = { android.util.Log.w("ServerScanLoader", it) },
) {
    /** How far [load] has got, 0...1 overall. */
    sealed interface Stage {
        val fraction: Double?
        /** Downloading the mesh. */
        data class DownloadingModel(override val fraction: Double?) : Stage
        /** Cutting the mesh into organs. */
        data class Separating(override val fraction: Double?) : Stage
    }

    /**
     * Downloads the textured mesh, then cuts it into organs with the record's `mesh_parts` and label table (all
     * cached, so a scan is downloaded and cut once). Throws [HoloServerError] only if the mesh can't be downloaded: if
     * the organs can't be cut out, the whole model is returned instead. As iOS `ServerScanLoader.load`.
     */
    suspend fun load(record: ApiRecord, address: ServerAddress, onStage: (Stage) -> Unit = {}): ServerScanContent {
        val mesh = record.texturedMesh ?: throw HoloServerError.FileNotFound()
        onStage(Stage.DownloadingModel(null))
        var name: String? = null
        files.download(address, mesh.id, "mz3").collect {
            when (it) {
                is ServerFileCache.Download.Progress -> onStage(Stage.DownloadingModel(it.fraction))
                is ServerFileCache.Download.Done -> name = it.name
            }
        }
        val meshName = name ?: throw HoloServerError.FileNotFound()
        onStage(Stage.Separating(null))
        try {
            organs.organs(record, address, meshName)?.let { return ServerScanContent.Organs(it) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // The whole mesh is already here, so show it rather than failing.
            log("Couldn't cut out the organs: $e")
        } catch (e: OutOfMemoryError) {
            // A very large scan on a small phone: the whole mesh still shows.
            log("Couldn't cut out the organs: out of memory")
        }
        return ServerScanContent.WholeModel(meshName)
    }
}
