package uk.ac.ucl.holorepository.core.api

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder

// Types copy the HoloRepository server's API contract (src/server/API contract.md), field for field as the iOS app's
// HoloServerAPI.swift: same names and values. They stay separate from the app's own models. The server has no
// accounts, so requests carry no token.

/** Kind of file stored on the server. Values the app doesn't know yet decode as [Unknown], so a newer server doesn't
 *  break the record list. */
@Serializable(with = ApiFileTypeSerializer::class)
enum class ApiFileType(val value: String) {
    Nifti("nifti"),
    NiftiSegmented("nifti_segmented"),
    /** JSON naming each label in the label map: `{"<id>": {"name", "parent", "ml", "tissue"}}`. */
    LabelTable("label_table"),
    Mz3("mz3"),
    /** JSON: where each structure is in the textured mesh (`List<ApiMeshPart>`). Not in jobs meshed before it. */
    MeshParts("mesh_parts"),
    Unknown(""),
}

/** How a mesh is coloured. New results have only `textured`; older ones may also, or only, have `coloured`, which the
 *  app doesn't use (it decodes as [Unknown]). */
@Serializable(with = ApiMeshStyleSerializer::class)
enum class ApiMeshStyle(val value: String) {
    Textured("textured"),
    Unknown(""),
}

/** One structure's place in the record's textured mesh (an entry of the `mesh_parts` file): its vertices and faces
 *  are these contiguous ranges, and its faces use only its own vertices. */
@Serializable
data class ApiMeshPart(
    val label: Int,
    @SerialName("first_vertex") val firstVertex: Int,
    @SerialName("vertex_count") val vertexCount: Int,
    @SerialName("first_face") val firstFace: Int,
    @SerialName("face_count") val faceCount: Int,
)

/** The body of an error reply (4xx except 422). [code] stays the same between versions; [detail] is for people. */
@Serializable
data class ApiErrorReply(val detail: String? = null, val code: String? = null)

/** A single file. Download it with `GET /files/{file_id}`. */
@Serializable
data class ApiFileRecord(
    val id: String,
    @SerialName("file_type") val fileType: ApiFileType,
    /** Set for `mz3` files only. */
    @SerialName("mesh_style") val meshStyle: ApiMeshStyle? = null,
)

/** A record, linking all the files that belong to one upload. The server lists finished records only, newest first. */
@Serializable
data class ApiRecord(
    val id: String,
    val files: List<ApiFileRecord>,
    /** Display name set on the server (`PATCH /records/{id}`, added after v0.1.0); null until renamed, or on an
     *  older server. */
    val name: String? = null,
) {
    /** The mesh for the tissue shader: per vertex, ambient light in red and the tissue in green. Every new result has
     *  it; a record without it can't be opened. */
    val texturedMesh: ApiFileRecord?
        get() = files.firstOrNull { it.fileType == ApiFileType.Mz3 && it.meshStyle == ApiMeshStyle.Textured }

    /** The label map (`nifti_segmented`): which organ each voxel is, drawn over the CT on the slices. */
    val labelMap: ApiFileRecord? get() = files.firstOrNull { it.fileType == ApiFileType.NiftiSegmented }

    /** The structures' names, volumes and tissues (`label_table`). */
    val labelTable: ApiFileRecord? get() = files.firstOrNull { it.fileType == ApiFileType.LabelTable }

    /** Where each structure is in the textured mesh (`mesh_parts`). Without it the whole model is shown. */
    val meshParts: ApiFileRecord? get() = files.firstOrNull { it.fileType == ApiFileType.MeshParts }

    /** The CT itself (`nifti`). Can be hundreds of MB. */
    val ct: ApiFileRecord? get() = files.firstOrNull { it.fileType == ApiFileType.Nifti }

    /** Short form of the id (the server's job id) for lists, e.g. "1a2b3c4d". */
    val shortId: String get() = id.take(8)

    /** The server's name for the record, or "Scan 1a2b3c4d". */
    val title: String get() = name?.takeIf { it.isNotBlank() } ?: "Scan $shortId"

    companion object {
        /** The longest name the server takes (`RecordRename`). */
        const val MAX_NAME_LENGTH = 100

        /** [text] as the server would save it (trimmed), or null if it's empty or too long. The server counts
         *  characters as Python does (code points), so some emoji count as two or more (as iOS `validName`). */
        fun validName(text: String): String? {
            val name = text.trim()
            if (name.isEmpty() || name.codePointCount(0, name.length) > MAX_NAME_LENGTH) return null
            return name
        }
    }
}

/** The body of `PATCH /records/{id}` (`RecordRename`). */
@Serializable
data class ApiRecordRename(val name: String)

abstract class FallbackEnumSerializer<T : Enum<T>>(
    name: String,
    private val values: Array<T>,
    private val fallback: T,
    private val text: (T) -> String,
) : KSerializer<T> {
    override val descriptor = PrimitiveSerialDescriptor(name, PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: T) = encoder.encodeString(text(value))
    override fun deserialize(decoder: Decoder): T {
        val raw = decoder.decodeString()
        return values.firstOrNull { it != fallback && text(it) == raw } ?: fallback
    }
}

object ApiFileTypeSerializer : FallbackEnumSerializer<ApiFileType>(
    "ApiFileType", ApiFileType.entries.toTypedArray(), ApiFileType.Unknown, { it.value })

object ApiMeshStyleSerializer : FallbackEnumSerializer<ApiMeshStyle>(
    "ApiMeshStyle", ApiMeshStyle.entries.toTypedArray(), ApiMeshStyle.Unknown, { it.value })
