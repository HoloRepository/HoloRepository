package uk.ac.ucl.holorepository.features.viewer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.model.StructureGroup
import uk.ac.ucl.holorepository.core.model.StudyModel
import uk.ac.ucl.holorepository.core.viewer.ViewerBridge

class StudyViewerModelTest {
    private val sent = mutableListOf<String>()
    private val bridge = ViewerBridge(log = {}).apply {
        attach { sent += it }
        receive("""{"type":"ready"}""")
    }

    private fun structure(id: String, group: StructureGroup) = Structure(id, id.replaceFirstChar { it.uppercase() }, group = group, colorHex = "#C8A28C", volumeML = 1.0)

    private val liver = structure("liver", StructureGroup.Organs)
    private val cyst = structure("kidney cyst", StructureGroup.Lesions)
    private val rib = structure("left rib 1", StructureGroup.Bones)
    private val study = StudyModel("rec", "Server scan", listOf(liver, cyst, rib), listOf("liver", "kidney cyst"))

    @Test fun doctorSeesEverythingPatientTheRelevantOnes() {
        assertEquals(setOf("liver", "kidney cyst", "left rib 1"), StudyViewerModel(study, bridge).selection.value.visibleIds)
        val patient = StudyViewerModel(study, bridge, showingRelevantOnly = true)
        assertEquals(listOf("liver", "kidney cyst"), patient.orderedVisibleIds)
        assertEquals(listOf(StructureGroup.Lesions, StructureGroup.Organs, StructureGroup.Bones), patient.groups)
    }

    @Test fun showHideIsolateAndShowAllTellThePage() {
        val model = StudyViewerModel(study, bridge)
        model.toggleVisibility(liver)
        assertFalse(model.isVisible(liver))
        assertEquals("""HoloViewer.setVisible(["kidney cyst","left rib 1"])""", sent.last())
        model.isolate(rib)
        assertEquals("""HoloViewer.setVisible(["left rib 1"])""", sent.last())
        model.showRelevant()
        assertEquals("""HoloViewer.setVisible(["liver","kidney cyst"])""", sent.last())
        model.showAll()
        assertEquals("""HoloViewer.setVisible(["liver","kidney cyst","left rib 1"])""", sent.last()) // model order
    }

    @Test fun opacityPerGroupButNeverLesions() {
        val model = StudyViewerModel(study, bridge)
        model.setOpacity(0.4, StructureGroup.Bones)
        assertEquals(0.4, model.selection.value.opacity[StructureGroup.Bones]!!, 0.0)
        assertEquals("""HoloViewer.setOpacity("bones", 0.4)""", sent.last())
        val count = sent.size
        model.setOpacity(0.2, StructureGroup.Lesions)
        assertEquals(count, sent.size)
        assertEquals(1.0, model.selection.value.opacity[StructureGroup.Lesions]!!, 0.0)

        // A new page gets the opacity again after the case.
        sent.clear()
        model.sendAfterLoad()
        assertEquals(listOf("""HoloViewer.setOpacity("bones", 0.4)"""), sent)
    }

    @Test fun findHighlightsShowingAHiddenStructureFirst() {
        val model = StudyViewerModel(study, bridge, showingRelevantOnly = true)
        sent.clear()
        model.highlight(rib) // hidden for the patient's start
        assertTrue(model.isVisible(rib))
        assertEquals(rib, model.highlighted)
        assertEquals(
            listOf("""HoloViewer.setVisible(["liver","kidney cyst","left rib 1"])""", """HoloViewer.highlight("left rib 1")"""),
            sent,
        )
        model.highlight(null)
        assertEquals(null, model.selection.value.highlightedId)
        assertEquals("HoloViewer.highlight(null)", sent.last())
    }

    @Test fun hidingTheHighlightedStructureEndsTheHighlight() {
        val model = StudyViewerModel(study, bridge)
        model.highlight(liver)
        sent.clear()
        model.toggleVisibility(liver)
        assertEquals(null, model.selection.value.highlightedId)
        assertEquals(listOf("HoloViewer.highlight(null)", """HoloViewer.setVisible(["kidney cyst","left rib 1"])"""), sent)

        // A new page gets the highlight again.
        model.highlight(rib)
        sent.clear()
        model.sendAfterLoad()
        assertEquals(listOf("""HoloViewer.highlight("left rib 1")"""), sent)
    }

    @Test fun opacityPerStructureOverItsGroup() {
        val spleen = structure("spleen", StructureGroup.Organs)
        val model = StudyViewerModel(study.copy(structures = study.structures + spleen), bridge)
        model.setOpacity(0.25, liver)
        assertEquals("""HoloViewer.setStructureOpacity("liver", 0.25)""", sent.last())
        assertEquals(0.25, model.selection.value.opacity(liver), 0.0)
        assertEquals(1.0, model.selection.value.opacity(spleen), 0.0)
        assertTrue(model.isOpacityMixed(StructureGroup.Organs))
        // Lesions stay solid.
        val count = sent.size
        model.setOpacity(0.5, cyst)
        assertEquals(count, sent.size)
        assertEquals(1.0, model.selection.value.opacity(cyst), 0.0)

        // A new page gets it again; the group's slider then sets every organ.
        sent.clear()
        model.sendAfterLoad()
        assertEquals(listOf("""HoloViewer.setStructureOpacity("liver", 0.25)"""), sent)
        model.setOpacity(0.5, StructureGroup.Organs)
        assertFalse(model.isOpacityMixed(StructureGroup.Organs))
        assertEquals(0.5, model.selection.value.opacity(liver), 0.0)
        model.setOpacity(0.25, liver)
        model.setOpacity(null, liver)
        assertEquals("""HoloViewer.setStructureOpacity("liver", null)""", sent.last())
        assertEquals(0.5, model.selection.value.opacity(liver), 0.0)
    }

    @Test fun showAllMakesEveryStructureSolidAgain() {
        val model = StudyViewerModel(study, bridge)
        model.setOpacity(0.4, StructureGroup.Bones)
        model.setOpacity(0.0, liver)
        model.toggleVisibility(rib)
        sent.clear()
        model.showAll()
        assertEquals(
            listOf("HoloViewer.setOpacity(\"organs\", 1.0)", "HoloViewer.setOpacity(\"bones\", 1.0)",
                   "HoloViewer.setVisible([\"liver\",\"kidney cyst\",\"left rib 1\"])"),
            sent,
        )
        assertTrue(study.structures.all { model.selection.value.opacity(it) == 1.0 })

        // With nothing see-through, only the visibility is sent.
        sent.clear()
        model.showAll()
        assertEquals(1, sent.size)
    }

    @Test fun showTheseMakesOnlyWhatTheSearchFoundSolid() {
        val model = StudyViewerModel(study, bridge)
        model.setOpacity(0.4, StructureGroup.Bones)
        model.setOpacity(0.0, liver)
        model.toggleVisibility(liver)
        model.show(listOf(liver))
        assertTrue(model.isVisible(liver))
        assertEquals(1.0, model.selection.value.opacity(liver), 0.0)
        assertEquals(0.4, model.selection.value.opacity(rib), 0.0)

        // The bones are solid one by one, but their group's slider still says 40% until Show all.
        model.show(listOf(rib))
        assertEquals(0.4, model.selection.value.opacity[StructureGroup.Bones]!!, 0.0)
        model.showAll()
        assertEquals(1.0, model.selection.value.opacity[StructureGroup.Bones]!!, 0.0)
    }

    @Test fun tickBoxesShowAndHideSeveral() {
        val model = StudyViewerModel(study, bridge)
        assertEquals(StudyViewerModel.Shown.All, model.shown(listOf(liver, rib)))
        model.setVisible(listOf(rib), false)
        assertEquals("""HoloViewer.setVisible(["liver","kidney cyst"])""", sent.last())
        assertEquals(StudyViewerModel.Shown.Some, model.shown(listOf(liver, rib)))
        assertEquals(StudyViewerModel.Shown.None, model.shown(listOf(rib)))
        model.setVisible(listOf(liver, rib), true)
        assertEquals(StudyViewerModel.Shown.All, model.shown(listOf(liver, rib)))
    }

    @Test fun focusMarksTheTappedStructure() {
        val model = StudyViewerModel(study, bridge)
        model.focus("liver")
        assertEquals("liver", model.selection.value.focusedId)
        assertEquals(listOf("Bones"), model.groupLists.filter { it.group == StructureGroup.Bones }.map { it.group.displayName })
    }

    @Test fun volumeTextAsIos() {
        assertEquals("4.2 mL", volumeText(4.21))
        assertEquals("10.0 mL", volumeText(9.96))
        assertEquals("1,045 mL", volumeText(1044.657))
        assertEquals("0.1 mL", volumeText(0.081))
        assertEquals("< 0.1 mL", volumeText(0.049))
    }
}
