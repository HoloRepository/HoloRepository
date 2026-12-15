package uk.ac.ucl.holorepository.features.viewer

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.model.StructureGroup
import uk.ac.ucl.holorepository.core.model.StructureGroupList
import uk.ac.ucl.holorepository.core.model.StudyModel
import uk.ac.ucl.holorepository.core.viewer.ViewerBridge

/**
 * Which structures are shown, how opaque each group and structure is and which one is highlighted, for one scan's organs (iOS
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
        /** Structures with their own opacity, over their group's (cleared when the group's slider moves). */
        val structureOpacity: Map<String, Double> = emptyMap(),
        /** The structure to show in the Structures list (tapped in 3D): its row is marked and scrolled to. */
        val focusedId: String? = null,
    ) {
        /** A structure's opacity in 3D: its own, else its group's. Lesions are always 1. */
        fun opacity(structure: Structure): Double =
            if (!structure.group.hasAdjustableOpacity) 1.0
            else structureOpacity[structure.id] ?: opacity[structure.group] ?: 1.0
    }

    /** Whether all, some or none of a list of structures are shown (a tick box). */
    enum class Shown { All, Some, None }

    private val _selection = MutableStateFlow(
        Selection(
            visibleIds = (if (showingRelevantOnly) studyModel.relevantStructureIds else studyModel.structures.map { it.id }).toSet(),
            opacity = StructureGroup.entries.associateWith { 1.0 },
        )
    )
    val selection: StateFlow<Selection> = _selection.asStateFlow()

    /** Groups that have structures, in display order (lesions first). */
    val groups: List<StructureGroup> = StructureGroup.entries.filter { studyModel.structures(it).isNotEmpty() }

    /** The groups as the Structures list shows them, with their parts (vertebrae, ribs, lung lobes). */
    val groupLists: List<StructureGroupList> = groups.map { StructureGroupList.make(it, studyModel.structures(it)) }

    fun shown(structures: List<Structure>): Shown {
        val count = structures.count { it.id in selection.value.visibleIds }
        return when (count) {
            0 -> Shown.None
            structures.size -> Shown.All
            else -> Shown.Some
        }
    }

    /** True when the group's structures don't all have the same opacity (its slider says "Mixed"). */
    fun isOpacityMixed(group: StructureGroup): Boolean =
        studyModel.structures(group).map { selection.value.opacity(it) }.toSet().size > 1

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
        selection.value.structureOpacity.toSortedMap().forEach { (id, value) -> bridge.setStructureOpacity(id, value) }
        selection.value.highlightedId?.let { bridge.highlight(it) }
    }

    /** Shows every structure again, fully solid. */
    fun showAll() {
        for (group in groups) {
            val faded = studyModel.structures(group).any { selection.value.opacity(it) != 1.0 }
            if (faded || selection.value.opacity[group] != 1.0) setOpacity(1.0, group)
        }
        setVisible(studyModel.structures.map { it.id }.toSet())
    }

    /** Shows these structures, fully solid (what a search found). */
    fun show(structures: List<Structure>) {
        structures.filter { selection.value.opacity(it) != 1.0 }.forEach { setOpacity(1.0, it) }
        setVisible(structures, true)
    }

    fun showRelevant() = setVisible(studyModel.relevantStructureIds.toSet())

    /** Show only this structure. */
    fun isolate(structure: Structure) = setVisible(setOf(structure.id))

    fun toggleVisibility(structure: Structure) {
        val ids = selection.value.visibleIds
        setVisible(if (structure.id in ids) ids - structure.id else ids + structure.id)
    }

    /** Sets the whole group, its structures' own opacities included (as the page does). */
    fun setOpacity(value: Double, group: StructureGroup) {
        if (!group.hasAdjustableOpacity) return
        val ids = studyModel.structures(group).map { it.id }.toSet()
        _selection.update {
            it.copy(opacity = it.opacity + (group to value.coerceIn(0.0, 1.0)),
                    structureOpacity = it.structureOpacity.filterKeys { id -> id !in ids })
        }
        bridge.setOpacity(group, value)
    }

    /** One structure's opacity; null goes back to its group's. */
    fun setOpacity(value: Double?, structure: Structure) {
        if (!structure.group.hasAdjustableOpacity) return
        _selection.update {
            it.copy(structureOpacity = if (value == null) it.structureOpacity - structure.id
                                       else it.structureOpacity + (structure.id to value.coerceIn(0.0, 1.0)))
        }
        bridge.setStructureOpacity(structure.id, value)
    }

    /** Shows or hides several structures at once (a group, a part, or what a search found). */
    fun setVisible(structures: List<Structure>, shown: Boolean) {
        val ids = structures.map { it.id }.toSet()
        setVisible(if (shown) selection.value.visibleIds + ids else selection.value.visibleIds - ids)
    }

    /** Marks a structure in the Structures list (tapped in 3D), or nothing. */
    fun focus(id: String?) = _selection.update { it.copy(focusedId = id) }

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

}
