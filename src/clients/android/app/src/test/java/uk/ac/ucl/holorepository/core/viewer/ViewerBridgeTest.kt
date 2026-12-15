package uk.ac.ucl.holorepository.core.viewer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uk.ac.ucl.holorepository.core.model.Structure
import uk.ac.ucl.holorepository.core.model.StructureGroup

class ViewerMessageTest {
    @Test fun parsesEveryPageMessage() {
        assertEquals(ViewerMessage.Ready, ViewerMessage.parse("""{"type":"ready"}"""))
        assertEquals(ViewerMessage.Tap("liver"), ViewerMessage.parse("""{"type":"tap","id":"liver"}"""))
        assertEquals(ViewerMessage.Tap(null), ViewerMessage.parse("""{"type":"tap","id":null}"""))
        assertEquals(ViewerMessage.Loaded("rec"), ViewerMessage.parse("""{"type":"loaded","id":"rec"}"""))
        assertEquals(ViewerMessage.Error("no WebGL"), ViewerMessage.parse("""{"type":"error","message":"no WebGL"}"""))
        assertEquals(ViewerMessage.SlicesLoaded("rec"), ViewerMessage.parse("""{"type":"slicesLoaded","id":"rec"}"""))
        assertEquals(ViewerMessage.SlicesError("x"), ViewerMessage.parse("""{"type":"slicesError","message":"x"}"""))
        assertEquals(ViewerMessage.PinTapped("p1"), ViewerMessage.parse("""{"type":"pinTapped","id":"p1"}"""))
    }

    @Test fun parsesSliceWithAndWithoutStructure() {
        assertEquals(
            ViewerMessage.Slice(0.25, listOf(1.5, -2.0, 30.0), "spleen"),
            ViewerMessage.parse("""{"type":"slice","value":0.25,"mm":[1.5,-2,30],"structure":"spleen"}"""),
        )
        assertEquals(
            ViewerMessage.Slice(1.0, listOf(0.0, 0.0, 0.0), null),
            ViewerMessage.parse("""{"type":"slice","value":1,"mm":[0,0,0],"structure":null}"""),
        )
    }

    @Test fun parsesMeasurement() {
        val text = """{"type":"measured","measurement":{"startMM":[1,2,3],"endMM":[4,6,3],"distance":5,
            "sliceType":0,"slicePosition":0.5,"sliceIndex":42}}"""
        assertEquals(
            ViewerMessage.Measured(ViewerMeasurement(listOf(1.0, 2.0, 3.0), listOf(4.0, 6.0, 3.0), 5.0, 0, 0.5, 42)),
            ViewerMessage.parse(text),
        )
    }

    @Test fun ignoresUnknownAndMalformedMessages() {
        assertNull(ViewerMessage.parse("""{"type":"somethingNew","x":1}"""))
        assertNull(ViewerMessage.parse("""{"id":"no type"}"""))
        assertNull(ViewerMessage.parse("not json"))
        assertNull(ViewerMessage.parse("""{"type":"measured"}"""))
        // Extra fields from a newer page are fine.
        assertEquals(ViewerMessage.Ready, ViewerMessage.parse("""{"type":"ready","version":2}"""))
    }
}

class ViewerBridgeTest {
    private val sent = mutableListOf<String>()
    private val logs = mutableListOf<String>()
    private val bridge = ViewerBridge(log = { logs += it }).apply { attach { sent += it } }

    @Test fun queuesCallsUntilReadyThenSendsInOrder() {
        bridge.setView(ViewerView.Axial)
        bridge.resetView()
        assertTrue(sent.isEmpty())
        bridge.receive("""{"type":"ready"}""")
        assertEquals(listOf("""HoloViewer.setView("axial")""", "HoloViewer.resetView()"), sent)
        bridge.setTool(ViewerTool.Measure)
        assertEquals("""HoloViewer.setTool("measure")""", sent.last())
    }

    @Test fun displayCallsAsIos() {
        bridge.receive("""{"type":"ready"}""")
        bridge.setWindow(WindowPreset.Lung)
        assertEquals("HoloViewer.setWindow(-1350.0, 150.0)", sent.last())
        bridge.setWindow(WindowPreset.SoftTissue) // the page's default
        assertEquals("HoloViewer.setWindow(-160.0, 240.0)", sent.last())
        bridge.setLabelOpacity(0.0)
        assertEquals("HoloViewer.setLabelOpacity(0.0)", sent.last())
        bridge.setLabelOpacity(null)
        assertEquals("HoloViewer.setLabelOpacity(null)", sent.last())
        bridge.setCamera(CameraSide.Left)
        assertEquals("""HoloViewer.setCamera("left")""", sent.last())
        bridge.setStructureOpacity("liver", 1.4)
        assertEquals("""HoloViewer.setStructureOpacity("liver", 1.0)""", sent.last())
        bridge.setView(ViewerView.All)
        assertEquals("""HoloViewer.setView("all")""", sent.last())
        assertTrue(ViewerView.All.needsCt && ViewerView.All.showsModel && !ViewerView.All.isSlice)
        assertFalse(ViewerView.ThreeD.needsCt)
    }

    @Test fun everyTapIsCounted() {
        bridge.receive("""{"type":"tap","id":"liver"}""")
        bridge.receive("""{"type":"tap","id":"liver"}""")
        assertEquals(2, bridge.state.value.tapCount)
        assertEquals("liver", bridge.state.value.tappedStructureId)
    }

    @Test fun aNewPageWaitsForItsOwnReady() {
        bridge.receive("""{"type":"ready"}""")
        bridge.attach { sent += it }
        assertFalse(bridge.state.value.isReady)
        bridge.highlight(null)
        assertTrue(sent.isEmpty())
    }

    @Test fun encodesCaseLikeIos() {
        bridge.receive("""{"type":"ready"}""")
        val liver = Structure("liver", "Liver", group = StructureGroup.Organs, colorHex = "#C8A28C", volumeML = 1500.0)
        bridge.loadCase("rec", listOf(liver), listOf("liver"), meshNames = mapOf("liver" to "rec-organ-5.mz3"))
        assertEquals(
            """HoloViewer.loadCase({"id":"rec","region":"","structures":[{"id":"liver","name":"Liver","group":"organs",""" +
                """"colorHex":"#C8A28C","volumeML":1500.0,"mesh":"server/rec-organ-5.mz3"}],"visible":["liver"]})""",
            sent.last(),
        )
        // Textured structures say so (as iOS); others leave it out.
        val cyst = Structure("cyst", "Cyst", group = StructureGroup.Lesions, colorHex = "#FF2D95", volumeML = 1.0)
        bridge.loadCase(
            "rec", listOf(liver, cyst), listOf("liver", "cyst"),
            meshNames = mapOf("liver" to "a.mz3", "cyst" to "b.mz3"), texturedIds = setOf("liver"),
        )
        assertTrue(sent.last().contains(""""mesh":"server/a.mz3","textured":true}"""))
        assertTrue(sent.last().contains(""""mesh":"server/b.mz3"}"""))
        bridge.loadServerMesh("rec", "srv-file.mz3")
        assertEquals(
            """HoloViewer.loadCase({"id":"rec","region":"","structures":[],"visible":[],"mesh":"server/srv-file.mz3",""" +
                """"meshTextured":true})""",
            sent.last(),
        )
        // A structure without a volume leaves it out.
        bridge.loadCase("rec", listOf(liver.copy(volumeML = null)), listOf("liver"))
        assertFalse(sent.last().contains("volumeML"))
    }

    @Test fun encodesSlicesPinsAndClamps() {
        bridge.receive("""{"type":"ready"}""")
        bridge.loadSlices("ct.nii", null, mapOf("liver" to 5))
        assertEquals("""HoloViewer.loadSlices({"ct":"server/ct.nii","labelValues":{"liver":5}})""", sent.last())
        bridge.setPins(listOf(ViewerPin("p", 1, listOf(1.0, 2.0, 3.0))))
        assertEquals("""HoloViewer.setPins([{"id":"p","number":1,"mm":[1.0,2.0,3.0]}])""", sent.last())
        bridge.setOpacity(StructureGroup.Bones, 2.0)
        assertEquals("""HoloViewer.setOpacity("bones", 1.0)""", sent.last())
        bridge.highlight("a\"b")
        assertEquals("""HoloViewer.highlight("a\"b")""", sent.last())
    }

    @Test fun updatesStateFromMessages() {
        bridge.receive("""{"type":"slice","value":0.3,"mm":[1,2,3],"structure":"liver"}""")
        assertEquals(0.3, bridge.state.value.slicePosition, 0.0)
        assertEquals(listOf(1.0, 2.0, 3.0), bridge.state.value.crosshairMm)
        assertEquals("liver", bridge.state.value.crosshairStructureId)
        bridge.receive("""{"type":"slicesError"}""")
        assertEquals("The CT couldn't be shown.", bridge.state.value.slicesError)
        bridge.receive("""{"type":"error","message":"no mesh"}""")
        assertEquals("no mesh", bridge.state.value.loadError)
    }

    @Test fun callbacksAndUnknownTypes() {
        var pin: String? = null
        var measured: ViewerMeasurement? = null
        bridge.onPinTapped = { pin = it }
        bridge.onMeasured = { measured = it }
        bridge.receive("""{"type":"pinTapped","id":"p1"}""")
        bridge.receive("""{"type":"measured","measurement":{"startMM":[0,0,0],"endMM":[3,4,0],"distance":5,"sliceType":1,"slicePosition":0.5,"sliceIndex":7}}""")
        assertEquals("p1", pin)
        assertEquals(5.0, measured?.distance ?: 0.0, 0.0)
        bridge.receive("""{"type":"zoomed"}""")
        assertTrue(logs.single().startsWith("Ignored page message"))
    }
}
