package uk.ac.ucl.holorepository.core.data

import java.io.File
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import uk.ac.ucl.holorepository.core.api.ApiMeshPart
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.mesh.MZ3
import uk.ac.ucl.holorepository.core.mesh.SurfaceMesh
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.model.StructureGroup
import uk.ac.ucl.holorepository.core.model.StudyModel

/** A server scan cut into organs: the structures for the viewer and each one's mesh in [ServerFileCache] (iOS `ServerOrgans`). */
@Serializable
data class ServerOrgans(
    val version: Int,
    val studyModel: StudyModel,
    /** Structure id → mesh file name in the server file cache. */
    val meshNames: Map<String, String>,
    /** Structure id → its value in the label map, to colour it on the 2D views. */
    val labelValues: Map<String, Int>,
    /**
     * Structures whose mesh keeps the textured style's tissue data, for the viewer's tissue shader. Lesions are never
     * in it: they stay flat [ServerOrgansCache.LESION_HEX].
     */
    val texturedIDs: List<String> = emptyList(),
) {
    companion object {
        /** Bumped when the cut or the structure details change, so older cached results are rebuilt (as iOS). */
        const val VERSION = 5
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

/** Names and groups for the server's labels, from the record's label table (iOS `ServerLabelCatalogue`). */
object ServerLabelCatalogue {
    @Serializable
    data class Entry(
        val name: String,
        /** Volume in mL, measured by the server. */
        val ml: Double? = null,
        /** What the structure is made of (`artery`, `vein`, `bone`, `muscle`, `nerve`, `brain`, an organ's kind or
         *  `other`): the server groups by it. */
        val tissue: String? = null,
    )

    private val json = Json { ignoreUnknownKeys = true }

    /** Reads a label table, `{"<value>": {"name", "parent", "ml", "tissue"}}`. Null if it isn't one. */
    fun table(text: String): Map<Int, Entry>? = try {
        json.decodeFromString<Map<String, Entry>>(text)
            .mapNotNull { (key, entry) -> key.toIntOrNull()?.let { it to entry } }
            .toMap()
    } catch (_: Exception) {
        null
    }

    private val lesionWords = listOf("tumor", "tumour", "cancer", "mass", "cyst", "lesion")

    /**
     * The app's group for a structure, from its tissue, as the server's viewer groups: `artery` and `vein` vessels,
     * `bone` bones, `muscle` muscles, `nerve` and `brain` the nervous system, an organ's kind (a tissue in
     * [ServerTissue.names]) organs, and `other` or anything the app doesn't know other structures.
     * Lesions come first, by name: the server gives tumours, cysts and masses the tissue `other`, as it does the airway
     * and the eyes, and the app shows lesions apart, in the lesion colour. As iOS `ServerLabelCatalogue.group`.
     */
    fun group(name: String, tissue: String?): StructureGroup {
        val n = name.lowercase()
        if (lesionWords.any { n.contains(it) }) return StructureGroup.Lesions
        return when (tissue) {
            "artery", "vein" -> StructureGroup.Vessels
            "bone" -> StructureGroup.Bones
            "muscle" -> StructureGroup.Muscles
            "nerve", "brain" -> StructureGroup.NervousSystem
            null, "other" -> StructureGroup.Other
            in ServerTissue.names -> StructureGroup.Organs
            else -> StructureGroup.Other
        }
    }

    /** Display name: the label name with a capital first letter, e.g. "Right kidney". */
    fun displayName(name: String): String = name.take(1).uppercase() + name.drop(1)
}

/**
 * Cuts a record's textured mesh into organs with its `mesh_parts`, names them from its label table, once, and keeps
 * the result in the server file cache: one MZ3 per organ (`<server>-<record>-organ-<label>.mz3`) and a manifest
 * (`<server>-<record>-organs.json`), as iOS `ServerFileCache.organs`.
 */
class ServerOrgansCache(
    private val files: ServerFileCache,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val compute: CoroutineDispatcher = Dispatchers.Default,
    private val log: (String) -> Unit = { android.util.Log.w("ServerOrgans", it) },
) {
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    /**
     * The record's organs, cut from its textured mesh [meshName] (already in the cache). Null when the record has no
     * mesh parts or label table (jobs meshed before they existed), or nothing could be cut: show the whole model
     * instead. Throws when a file can't be downloaded or read; the caller falls back to the whole model then too.
     */
    suspend fun organs(record: ApiRecord, address: ServerAddress, meshName: String): ServerOrgans? {
        val server = ServerFileCache.cacheKey(address)
        val partsFile = record.meshParts ?: return null
        val tableFile = record.labelTable ?: return null
        val manifestName = ServerFileCache.fileName("${record.id}-organs", "json", server) ?: return null

        cached(manifestName)?.let { return it }

        val partsText = downloadText(address, partsFile.id)
        val tableText = downloadText(address, tableFile.id)
        val parts = try {
            json.decodeFromString<List<ApiMeshPart>>(partsText)
        } catch (_: Exception) {
            null
        }
        val names = ServerLabelCatalogue.table(tableText)
        if (parts == null || names == null) {
            log("The mesh parts or label table aren't valid")
            return null
        }
        val meshFile = files.file(meshName) ?: return null
        val mesh = withContext(io) { MZ3.read(meshFile.readBytes()) }
        val organs = withContext(compute) { cut(record.id, server, mesh, parts, names) } ?: return null
        withContext(io) { write(File(files.directory, manifestName), json.encodeToString(ServerOrgans.serializer(), organs).toByteArray()) }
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

    /** Downloads a small JSON file once and returns its text. */
    private suspend fun downloadText(address: ServerAddress, fileId: String): String {
        var name: String? = null
        files.download(address, fileId, "json").collect { if (it is ServerFileCache.Download.Done) name = it.name }
        return withContext(io) { name?.let { files.file(it) }?.readText() }.orEmpty()
    }

    /** Writes each named organ's mesh and returns the manifest; null when no organ could be cut. */
    private fun cut(
        recordId: String,
        server: String,
        mesh: SurfaceMesh,
        parts: List<ApiMeshPart>,
        names: Map<Int, ServerLabelCatalogue.Entry>,
    ): ServerOrgans? {
        val structures = mutableListOf<Structure>()
        val meshNames = mutableMapOf<String, String>()
        val labelValues = mutableMapOf<String, Int>()
        val texturedIDs = mutableListOf<String>()
        for (range in parts.sortedBy { it.label }) {
            val label = range.label
            val entry = names[label] ?: continue
            if (entry.name in meshNames) continue
            val file = ServerFileCache.fileName("$recordId-organ-$label", "mz3", server) ?: continue
            val piece = mesh.part(range)
            if (piece == null) {
                log("Mesh part $label is outside the mesh; left out")
                continue
            }
            val baked = ServerTissue.index(piece)
            // The table's tissue; older tables have none, so the tissue in the mesh, as the server's viewer does.
            val group = ServerLabelCatalogue.group(entry.name, entry.tissue ?: baked?.let { ServerTissue.names[it] })
            val tissue = if (group != StructureGroup.Lesions) baked else null
            write(File(files.directory, file), MZ3.write(piece, colours = tissue != null))
            if (tissue != null) texturedIDs += entry.name
            structures += Structure(
                id = entry.name,
                name = ServerLabelCatalogue.displayName(entry.name),
                group = group,
                colorHex = when {
                    group == StructureGroup.Lesions -> LESION_HEX
                    tissue != null -> ServerTissue.averageHex[tissue]
                    else -> FALLBACK_HEX
                },
                volumeML = entry.ml,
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
    }
}
