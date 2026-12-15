package uk.ac.ucl.holorepository.core.data

import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import uk.ac.ucl.holorepository.core.api.ApiMeshStyle
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.mesh.MZ3
import uk.ac.ucl.holorepository.core.mesh.ServerMeshSplitter
import uk.ac.ucl.holorepository.core.mesh.SurfaceMesh
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.model.StructureGroup
import uk.ac.ucl.holorepository.core.model.StudyModel

/** A server scan split into organs: the structures for the viewer and each one's mesh in [ServerFileCache] (iOS `ServerOrgans`). */
@Serializable
data class ServerOrgans(
    val version: Int,
    val studyModel: StudyModel,
    /** Structure id → mesh file name in the server file cache. */
    val meshNames: Map<String, String>,
    /** Structure id → its value in the label map, to colour it on the 2D views. */
    val labelValues: Map<String, Int>,
    /**
     * Structures whose mesh keeps the textured style's tissue data, for the viewer's tissue shader. Empty when the
     * coloured mesh was split. Lesions are never in it: they stay flat [ServerOrgansCache.LESION_HEX].
     */
    val texturedIDs: List<String> = emptyList(),
) {
    companion object {
        /** Bumped when the split or the structure details change, so older cached results are rebuilt (as iOS). */
        const val VERSION = 3
    }
}

/**
 * The server's tissues (`Tissue` in `src/server/src/holo/processing/texturing.py`), in its order: the textured mesh
 * stores a vertex's tissue as this index in its green channel (iOS `ServerTissue`; keep them in step).
 */
object ServerTissue {
    val names = listOf(
        "liver", "spleen", "kidney", "pancreas", "adrenal", "thyroid", "prostate", "gallbladder", "heart", "muscle",
        "bone", "lung", "gut", "bladder", "artery", "vein", "nerve", "brain", "other",
    )

    /**
     * The average colour of each tissue's texture (`Resources/Viewer/textures/<tissue>.jpg`), as the macOS app uses
     * for the slices, so an organ looks the same on the slices and in 3D.
     */
    val averageHex = listOf(
        "#823226", "#672334", "#833427", "#B28F6A", "#CC9039", "#8A392D", "#B88473", "#405E3B", "#792125", "#752223",
        "#DFD4B6", "#D48B8D", "#C68E80", "#D5ABA2", "#B4413C", "#4E437A", "#DFD1AC", "#D5B2A8", "#BD9486",
    )

    /** The tissue a textured mesh's vertex belongs to (its first vertex), or null if it holds no tissue data. */
    fun index(mesh: SurfaceMesh): Int? {
        val c = mesh.colours ?: return null
        if (c.size < 4) return null
        val index = c[1].toInt() and 0xFF
        return index.takeIf { it < names.size }
    }
}

/**
 * Names and groups for the server's label values (iOS `ServerLabelCatalogue`). Names come from the record's own
 * label table (`label_table`, the server's labels.json for that scan) when it has one, else from the bundled copy of
 * the server's labels.json (`server_labels.json`, copied from the iOS app's Resources/Server at build time).
 */
object ServerLabelCatalogue {
    @Serializable
    data class Entry(
        val name: String,
        /** Volume in mL; in a record's label table only. */
        val ml: Double? = null,
    )

    private val json = Json { ignoreUnknownKeys = true }

    /** Reads a label table, `{"<value>": {"name": …, "ml": …}}`. Null if it isn't one. */
    fun table(text: String): Map<Int, Entry>? = try {
        json.decodeFromString<Map<String, Entry>>(text)
            .mapNotNull { (key, entry) -> key.toIntOrNull()?.let { it to entry } }
            .toMap()
    } catch (_: Exception) {
        null
    }

    /** The app's group for a label name. Lesions are checked first, so "bone lesion" is a lesion, not a bone. */
    fun group(name: String): StructureGroup {
        val n = name.lowercase()
        fun has(vararg words: String) = words.any { n.contains(it) }
        return when {
            has("tumor", "tumour", "cancer", "mass", "cyst", "lesion") -> StructureGroup.Lesions
            has("aorta", "vena", "artery", "vein", "vessel", "brachiocephalic trunk") -> StructureGroup.Vessels
            has("gluteus", "autochthon", "iliopsoas") -> StructureGroup.Muscles
            has("vertebrae", "rib", "bone", "humerus", "scapula", "clavicula", "femur", "hip", "sacrum", "skull",
                "sternum", "costal cartilages") -> StructureGroup.Bones
            else -> StructureGroup.Organs
        }
    }

    /** Display name: the label name with a capital first letter, e.g. "Right kidney". */
    fun displayName(name: String): String = name.take(1).uppercase() + name.drop(1)
}

/**
 * Splits a record's mesh into organs with its label map, once, and keeps the result in the server file cache: one MZ3
 * per organ (`<server>-<record>-organ-<label>[-textured].mz3`) and a manifest
 * (`<server>-<record>-organs[-textured].json`), as iOS `ServerFileCache.organs`.
 *
 * @param bundledLabels the bundled server_labels.json, read when first needed.
 */
class ServerOrgansCache(
    private val files: ServerFileCache,
    private val bundledLabels: () -> Map<Int, ServerLabelCatalogue.Entry>,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val compute: CoroutineDispatcher = Dispatchers.Default,
    private val log: (String) -> Unit = { android.util.Log.w("ServerOrgans", it) },
) {
    /** What [organs] is doing. */
    sealed interface Progress {
        /** Downloading the label map (or the label table). */
        data class Downloading(val download: ServerFileCache.Download.Progress) : Progress
        /** Separating the organs, 0...1. */
        data class Separating(val fraction: Double) : Progress
    }

    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    /**
     * The record's organs, split from its mesh [meshName] (already in the cache) in [style]. Null when the record has
     * no label map, or nothing could be matched: show the whole mesh instead. Throws when a file can't be downloaded
     * or read; the caller falls back to the whole mesh then too.
     */
    suspend fun organs(
        record: ApiRecord,
        address: ServerAddress,
        meshName: String,
        style: ApiMeshStyle = ApiMeshStyle.Coloured,
        onProgress: (Progress) -> Unit = {},
    ): ServerOrgans? {
        val textured = style == ApiMeshStyle.Textured
        val server = ServerFileCache.cacheKey(address)
        val labelsFile = record.labelMap ?: return null
        val labelsName = ServerFileCache.fileName(labelsFile.id, "nii", server) ?: return null
        val manifestName = ServerFileCache.fileName("${record.id}-organs${if (textured) "-textured" else ""}", "json", server)
            ?: return null

        cached(manifestName)?.let { return it }

        files.download(address, labelsFile.id, "nii").collect { if (it is ServerFileCache.Download.Progress) onProgress(Progress.Downloading(it)) }
        val meshFile = files.file(meshName) ?: return null
        val labels = files.file(labelsName) ?: return null
        val (names, isFallback) = labelNames(record, address)

        onProgress(Progress.Separating(0.0))
        val result = ServerMeshSplitter.split(meshFile, labels, onProgress = { onProgress(Progress.Separating(it)) }, dispatcher = compute)
        val organs = withContext(io) { save(record.id, server, result, names, textured) } ?: return null
        // If the record's own table couldn't be read this time, don't keep the bundled names: try again next time.
        if (!(isFallback && record.labelTable != null)) {
            withContext(io) { write(File(files.directory, manifestName), json.encodeToString(ServerOrgans.serializer(), organs).toByteArray()) }
        }
        return organs
    }

    private suspend fun cached(manifestName: String): ServerOrgans? = withContext(io) {
        val file = files.file(manifestName) ?: return@withContext null
        val organs = try {
            json.decodeFromString(ServerOrgans.serializer(), file.readText())
        } catch (_: Exception) {
            return@withContext null
        }
        organs.takeIf { it.version == ServerOrgans.VERSION && it.meshNames.values.all { name -> files.file(name) != null } }
    }

    /** The record's label table if it has one and it can be read, else the bundled one (`isFallback`). */
    private suspend fun labelNames(record: ApiRecord, address: ServerAddress): Pair<Map<Int, ServerLabelCatalogue.Entry>, Boolean> {
        val tableFile = record.labelTable ?: return bundledLabels() to true
        try {
            var name: String? = null
            files.download(address, tableFile.id, "json").collect { if (it is ServerFileCache.Download.Done) name = it.name }
            val text = withContext(io) { name?.let { files.file(it) }?.readText() }
            val table = text?.let(ServerLabelCatalogue::table)
            if (!table.isNullOrEmpty()) return table to false
            log("The label table isn't valid; using the bundled names")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            log("Couldn't download the label table ($e); using the bundled names")
        }
        return bundledLabels() to true
    }

    /** Writes each named organ's mesh and returns the manifest; null when no organ has a name. */
    private fun save(
        recordId: String,
        server: String,
        result: ServerMeshSplitter.Result,
        names: Map<Int, ServerLabelCatalogue.Entry>,
        textured: Boolean,
    ): ServerOrgans? {
        if (result.pieces.isEmpty()) return null
        val structures = mutableListOf<Structure>()
        val meshNames = mutableMapOf<String, String>()
        val labelValues = mutableMapOf<String, Int>()
        val texturedIDs = mutableListOf<String>()
        for (label in result.pieces.keys.sorted()) {
            val piece = result.pieces.getValue(label)
            val entry = names[label] ?: continue
            if (entry.name in meshNames) continue
            val file = ServerFileCache.fileName("$recordId-organ-$label${if (textured) "-textured" else ""}", "mz3", server)
                ?: continue
            val group = ServerLabelCatalogue.group(entry.name)
            val tissue = if (textured && group != StructureGroup.Lesions) ServerTissue.index(piece) else null
            write(File(files.directory, file), MZ3.write(piece, colours = tissue != null))
            if (tissue != null) texturedIDs += entry.name
            structures += Structure(
                id = entry.name,
                name = ServerLabelCatalogue.displayName(entry.name),
                group = group,
                colorHex = when {
                    group == StructureGroup.Lesions -> LESION_HEX
                    tissue != null -> ServerTissue.averageHex[tissue]
                    textured -> FALLBACK_HEX
                    else -> hex(piece)
                },
                // The server's volume when its table gives one, else counted from the label map.
                volumeML = entry.ml ?: (result.labelCounts[label] * result.voxelVolume / 1000),
            )
            meshNames[entry.name] = file
            labelValues[entry.name] = label
        }
        if (structures.isEmpty()) return null

        // "Show relevant" hides bones and muscles, which cover the organs; everything if that leaves nothing.
        val relevant = structures.filter { it.group != StructureGroup.Bones && it.group != StructureGroup.Muscles }.map { it.id }
        val model = StudyModel(recordId, "Server scan", structures, relevant.ifEmpty { structures.map { it.id } })
        return ServerOrgans(ServerOrgans.VERSION, model, meshNames, labelValues, texturedIDs)
    }

    /** Writes through a temporary file, so a half-written file is never taken as finished. */
    private fun write(destination: File, bytes: ByteArray) {
        destination.parentFile?.mkdirs()
        val part = File(destination.parentFile, ".${destination.name}.part")
        part.writeBytes(bytes)
        ServerFileCache.commit(part, destination)
    }

    companion object {
        /** `HoloTheme.colors.lesion`; the viewer needs it as text. */
        const val LESION_HEX = "#FF2D95"
        private const val FALLBACK_HEX = "#C8A28C"

        /**
         * The server's colour for an organ (its first vertex: the coloured style is one flat colour per tissue).
         * Never the lesion colour, which is kept for lesions.
         */
        fun hex(mesh: SurfaceMesh): String {
            val c = mesh.colours ?: return FALLBACK_HEX
            if (c.size < 3) return FALLBACK_HEX
            val text = "#%02X%02X%02X".format(c[0].toInt() and 0xFF, c[1].toInt() and 0xFF, c[2].toInt() and 0xFF)
            return if (text == LESION_HEX) FALLBACK_HEX else text
        }
    }
}
