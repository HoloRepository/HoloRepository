package uk.ac.ucl.holorepository.core.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * Anatomical group of a segmented structure, as iOS `StructureGroup`: the server viewer's groups by tissue, plus
 * lesions. Entry order is the display order (lesions first).
 */
@Serializable
enum class StructureGroup(val displayName: String) {
    @SerialName("lesions") Lesions("Lesions"),
    @SerialName("organs") Organs("Organs"),
    @SerialName("vessels") Vessels("Vessels"),
    @SerialName("bones") Bones("Bones"),
    @SerialName("muscles") Muscles("Muscles"),
    @SerialName("nervousSystem") NervousSystem("Nervous system"),
    @SerialName("other") Other("Other structures");

    /** Lesions always stay fully opaque so they can't be faded out by mistake. */
    val hasAdjustableOpacity: Boolean get() = this != Lesions
}

/**
 * One segmented structure in a scan's 3D model, as iOS `Structure` (the fields the viewer page reads).
 * @property id the server's label name, e.g. "right kidney".
 * @property colorHex "#RRGGBB". Lesions use #FF2D95 and nothing else does.
 */
@Serializable
data class Structure(
    val id: String,
    val name: String,
    val patientFriendlyName: String? = null,
    val patientDescription: String? = null,
    val group: StructureGroup,
    val colorHex: String,
    /** The server's measurement in mL; null if its label table has none. */
    val volumeML: Double? = null,
) {
    /** Name shown to patients; falls back to the display name. */
    val patientName: String get() = patientFriendlyName ?: name
}
