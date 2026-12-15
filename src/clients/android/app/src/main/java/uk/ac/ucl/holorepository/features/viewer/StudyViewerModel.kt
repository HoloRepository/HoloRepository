package uk.ac.ucl.holorepository.features.viewer

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.model.StructureGroup
import uk.ac.ucl.holorepository.core.model.StudyModel
import uk.ac.ucl.holorepository.core.viewer.ViewerBridge

/**
 * Which structures are shown, how opaque each group is and which one is highlighted, for one scan's organs (iOS
 * `StudyViewerModel`). Every change is sent to the page, which keeps the slices and 3D in step. Kept while the viewer
 * is open.
 *
 * @param showingRelevantOnly start with only the relevant structures visible (the patient's guided view).
 */
class StudyViewerModel(
    val studyModel: StudyModel,
    private val bridge: ViewerBridge,
    showingRelevantOnly: Boolean = false,
) {
    data class Selection(
        val visibleIds: Set<String>,
        val opacity: Map<StructureGroup, Double>,
        /** The structure found with Find: kept bright while the rest dim, and the slices move to it. */
        val highlightedId: String? = null,
    )

    private val _selection = MutableStateFlow(
        Selection(
            visibleIds = (if (showingRelevantOnly) studyModel.relevantStructureIds else studyModel.structures.map { it.id }).toSet(),
            opacity = StructureGroup.entries.associateWith { 1.0 },
        )
    )
    val selection: StateFlow<Selection> = _selection.asStateFlow()

    /** Groups that have structures, in display order (lesions first). */
    val groups: List<StructureGroup> = StructureGroup.entries.filter { studyModel.structures(it).isNotEmpty() }

    /** Visible ids in the model's order, so the page call is stable. */
    val orderedVisibleIds: List<String>
        get() = studyModel.structures.map { it.id }.filter { it in selection.value.visibleIds }

    fun isVisible(structure: Structure) = structure.id in selection.value.visibleIds

    fun structure(id: String?): Structure? = id?.let { studyModel.structures.firstOrNull { s -> s.id == it } }

    val highlighted: Structure? get() = structure(selection.value.highlightedId)

    /**
     * Sends the opacity (and highlight) again after the page loaded the case, e.g. a new page after the screen turned.
     * The case itself is sent by the caller with [orderedVisibleIds].
     */
    fun sendAfterLoad() {
        for (group in StructureGroup.entries) {
            val value = selection.value.opacity[group] ?: 1.0
            if (group.hasAdjustableOpacity && value != 1.0) bridge.setOpacity(group, value)
        }
        selection.value.highlightedId?.let { bridge.highlight(it) }
    }

    fun showAll() = setVisible(studyModel.structures.map { it.id }.toSet())

    fun showRelevant() = setVisible(studyModel.relevantStructureIds.toSet())

    /** Show only this structure. */
    fun isolate(structure: Structure) = setVisible(setOf(structure.id))

    fun toggleVisibility(structure: Structure) {
        val ids = selection.value.visibleIds
        setVisible(if (structure.id in ids) ids - structure.id else ids + structure.id)
    }

    fun setOpacity(value: Double, group: StructureGroup) {
        if (!group.hasAdjustableOpacity) return
        _selection.update { it.copy(opacity = it.opacity + (group to value.coerceIn(0.0, 1.0))) }
        bridge.setOpacity(group, value)
    }

    /**
     * Find: highlights a structure (showing it if hidden) so the page keeps it bright, dims the rest and moves the
     * slices to it; `null` ends the highlight.
     */
    fun highlight(structure: Structure?) {
        if (structure != null && !isVisible(structure)) setVisible(selection.value.visibleIds + structure.id)
        _selection.update { it.copy(highlightedId = structure?.id) }
        bridge.highlight(structure?.id)
    }

    private fun setVisible(ids: Set<String>) {
        val highlighted = selection.value.highlightedId
        _selection.update { it.copy(visibleIds = ids, highlightedId = it.highlightedId?.takeIf { id -> id in ids }) }
        if (highlighted != null && highlighted !in ids) bridge.highlight(null)
        bridge.setVisible(orderedVisibleIds)
    }

    companion object {
        /** Search as iOS: every word of [query] is in the name, ignoring case. */
        fun matches(structure: Structure, query: String): Boolean {
            val words = query.lowercase().split(' ').filter { it.isNotEmpty() }
            val name = structure.name.lowercase()
            return words.all { name.contains(it) }
        }
    }
}
