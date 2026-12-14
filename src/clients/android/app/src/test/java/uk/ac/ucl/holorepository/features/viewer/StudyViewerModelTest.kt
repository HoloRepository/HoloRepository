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

    @Test fun searchMatchesEveryWordIgnoringCase() {
        val kidney = structure("right kidney", StructureGroup.Organs)
        assertTrue(StudyViewerModel.matches(kidney, ""))
        assertTrue(StudyViewerModel.matches(kidney, "KID"))
        assertTrue(StudyViewerModel.matches(kidney, "kidney right"))
        assertTrue(StudyViewerModel.matches(kidney, "  right   kid "))
        assertFalse(StudyViewerModel.matches(kidney, "left kidney"))
    }

    @Test fun volumeTextAsIos() {
        assertEquals("4.2 mL", volumeText(4.21))
        assertEquals("10.0 mL", volumeText(9.96))
        assertEquals("1,045 mL", volumeText(1044.657))
        assertEquals("0.1 mL", volumeText(0.081))
        assertEquals("< 0.1 mL", volumeText(0.049))
    }
}
