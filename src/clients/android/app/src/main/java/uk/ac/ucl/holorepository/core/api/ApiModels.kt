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
    /** JSON naming each label in the label map: `{"<id>": {"name", "parent", "ml"}}` (added after v0.1.0). */
    LabelTable("label_table"),
    Mz3("mz3"),
    Unknown(""),
}

/** How a mesh is coloured. Both styles of one record share the same geometry. */
@Serializable(with = ApiMeshStyleSerializer::class)
enum class ApiMeshStyle(val value: String) {
    Coloured("coloured"),
    Textured("textured"),
    Unknown(""),
}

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
    /** The mesh in flat colours, one per tissue. Every finished record has it. */
    val colouredMesh: ApiFileRecord?
        get() = files.firstOrNull { it.fileType == ApiFileType.Mz3 && it.meshStyle == ApiMeshStyle.Coloured }

    /** The same mesh for the tissue shader (newer servers only). */
    val texturedMesh: ApiFileRecord?
        get() = files.firstOrNull { it.fileType == ApiFileType.Mz3 && it.meshStyle == ApiMeshStyle.Textured }

    /** The label map (`nifti_segmented`): which organ each voxel is. */
    val labelMap: ApiFileRecord? get() = files.firstOrNull { it.fileType == ApiFileType.NiftiSegmented }

    /** The label map's names (`label_table`), on newer servers. */
    val labelTable: ApiFileRecord? get() = files.firstOrNull { it.fileType == ApiFileType.LabelTable }

    /** The CT itself (`nifti`). Can be hundreds of MB. */
    val ct: ApiFileRecord? get() = files.firstOrNull { it.fileType == ApiFileType.Nifti }

    /** Short form of the id (the server's job id) for lists, e.g. "1a2b3c4d". */
    val shortId: String get() = id.take(8)

    /** The server's name for the record, or "Scan 1a2b3c4d". */
    val title: String get() = name?.takeIf { it.isNotBlank() } ?: "Scan $shortId"
}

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
