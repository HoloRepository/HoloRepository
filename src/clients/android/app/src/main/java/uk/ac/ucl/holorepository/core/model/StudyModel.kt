package uk.ac.ucl.holorepository.core.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** The 3D model of a scan: its segmented structures (iOS `StudyModel`). */
@Serializable
data class StudyModel(
    val studyId: String,
    /** Where it came from, e.g. "Server scan". */
    val caseName: String,
    val structures: List<Structure>,
    /** Structures shown by "Show relevant" and the patient's main organs: everything except bones and muscles. */
    @SerialName("relevantStructureIDs") val relevantStructureIds: List<String>,
) {
    fun structures(group: StructureGroup) = structures.filter { it.group == group }
}
