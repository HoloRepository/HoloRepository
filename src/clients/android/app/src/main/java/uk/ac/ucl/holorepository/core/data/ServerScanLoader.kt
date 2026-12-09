package uk.ac.ucl.holorepository.core.data

import kotlinx.coroutines.CancellationException
import uk.ac.ucl.holorepository.core.api.ApiMeshStyle
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.HoloServerError
import uk.ac.ucl.holorepository.core.api.ServerAddress

/** What the viewer can show for a server record (iOS `ServerScanContent`). */
sealed interface ServerScanContent {
    /** Split into organs: one mesh per structure. */
    data class Organs(val organs: ServerOrgans) : ServerScanContent
    /** The whole coloured mesh, when the organs couldn't be separated. */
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
        /** Downloading the label map, then splitting the mesh with it. */
        data class Separating(override val fraction: Double?) : Stage
    }

    /**
     * Downloads the mesh, then splits it into organs with the label map (both cached, so a scan is downloaded and
     * split once). The textured mesh is used when the record has one, so the organs are drawn with the server's tissue
     * textures; otherwise, or if it can't be downloaded, the coloured one. Throws [HoloServerError] only if no mesh can
     * be downloaded: if the organs can't be separated, the whole coloured model is returned instead (the textured one
     * can't be drawn whole). As iOS `ServerScanLoader.load`.
     */
    suspend fun load(record: ApiRecord, address: ServerAddress, onStage: (Stage) -> Unit = {}): ServerScanContent {
        var style = if (record.texturedMesh == null) ApiMeshStyle.Coloured else ApiMeshStyle.Textured
        val name = try {
            downloadMesh(record, address, style, onStage)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (style != ApiMeshStyle.Textured) throw e
            log("Couldn't download the textured mesh ($e); using the coloured one")
            style = ApiMeshStyle.Coloured
            downloadMesh(record, address, style, onStage)
        }
        onStage(Stage.Separating(null))
        try {
            organs.organs(record, address, name, style) { progress ->
                // The label map download is the first half, the split the second.
                onStage(Stage.Separating(when (progress) {
                    is ServerOrgansCache.Progress.Downloading -> progress.download.fraction?.let { it * 0.5 }
                    is ServerOrgansCache.Progress.Separating -> 0.5 + progress.fraction * 0.5
                }))
            }?.let { return ServerScanContent.Organs(it) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // The whole mesh is already here, so show it rather than failing.
            log("Couldn't separate organs: $e")
        } catch (e: OutOfMemoryError) {
            // A very large scan on a small phone: the whole mesh still shows.
            log("Couldn't separate organs: out of memory")
        }
        // Show the whole coloured mesh rather than failing.
        return ServerScanContent.WholeModel(
            if (style == ApiMeshStyle.Coloured) name else downloadMesh(record, address, ApiMeshStyle.Coloured, onStage)
        )
    }

    /** Downloads one of the record's meshes once and returns its name in the cache. */
    private suspend fun downloadMesh(
        record: ApiRecord,
        address: ServerAddress,
        style: ApiMeshStyle,
        onStage: (Stage) -> Unit,
    ): String {
        val mesh = (if (style == ApiMeshStyle.Textured) record.texturedMesh else record.colouredMesh)
            ?: throw HoloServerError.FileNotFound()
        onStage(Stage.DownloadingModel(null))
        var meshName: String? = null
        files.download(address, mesh.id, "mz3").collect {
            when (it) {
                is ServerFileCache.Download.Progress -> onStage(Stage.DownloadingModel(it.fraction))
                is ServerFileCache.Download.Done -> meshName = it.name
            }
        }
        return meshName ?: throw HoloServerError.FileNotFound()
    }
}
