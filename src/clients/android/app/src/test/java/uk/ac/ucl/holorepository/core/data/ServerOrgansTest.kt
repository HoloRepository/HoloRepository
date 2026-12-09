package uk.ac.ucl.holorepository.core.data

import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import uk.ac.ucl.holorepository.core.api.ApiFileRecord
import uk.ac.ucl.holorepository.core.api.ApiFileType
import uk.ac.ucl.holorepository.core.api.ApiMeshStyle
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.mesh.MZ3
import uk.ac.ucl.holorepository.core.mesh.Nifti
import uk.ac.ucl.holorepository.core.mesh.SurfaceMesh
import uk.ac.ucl.holorepository.core.model.StructureGroup

class ServerLabelCatalogueTest {
    @Test fun groupsAsIos() {
        assertEquals(StructureGroup.Lesions, ServerLabelCatalogue.group("kidney cyst"))
        assertEquals(StructureGroup.Lesions, ServerLabelCatalogue.group("bone lesion"))
        assertEquals(StructureGroup.Lesions, ServerLabelCatalogue.group("Lung Tumor"))
        assertEquals(StructureGroup.Vessels, ServerLabelCatalogue.group("inferior vena cava"))
        assertEquals(StructureGroup.Vessels, ServerLabelCatalogue.group("brachiocephalic trunk"))
        assertEquals(StructureGroup.Muscles, ServerLabelCatalogue.group("left gluteus maximus"))
        assertEquals(StructureGroup.Bones, ServerLabelCatalogue.group("left rib 9"))
        assertEquals(StructureGroup.Bones, ServerLabelCatalogue.group("costal cartilages"))
        assertEquals(StructureGroup.Organs, ServerLabelCatalogue.group("liver"))
    }

    @Test fun displayNameCapitalisesTheFirstLetter() {
        assertEquals("Right kidney", ServerLabelCatalogue.displayName("right kidney"))
        assertEquals("", ServerLabelCatalogue.displayName(""))
    }

    @Test fun readsLabelTables() {
        val table = ServerLabelCatalogue.table("""{"1": {"name": "liver", "parent": null, "ml": 1500.5}, "x": {"name": "no"}, "5": {"name": "right kidney"}}""")!!
        assertEquals(setOf(1, 5), table.keys)
        assertEquals(1500.5, table[1]!!.ml!!, 0.0)
        assertNull(table[5]!!.ml)
        assertNull(ServerLabelCatalogue.table("[1, 2]"))
        assertNull(ServerLabelCatalogue.table("not json"))
    }

    @Test fun bundledLabelsFileIsReadable() {
        // The same file the build copies into assets.
        val file = File("../../ios/HoloRepository/Resources/Server/server_labels.json")
        val table = ServerLabelCatalogue.table(file.readText())!!
        assertEquals("liver", table[1]!!.name)
        assertTrue(table.size > 100)
    }

    @Test fun colourIsTheFirstVertexButNeverTheLesionColour() {
        fun mesh(vararg rgba: Int) = SurfaceMesh(FloatArray(3), IntArray(0), rgba.map { it.toByte() }.toByteArray())
        assertEquals("#DC3C1E", ServerOrgansCache.hex(mesh(220, 60, 30, 255)))
        assertEquals("#C8A28C", ServerOrgansCache.hex(mesh(0xFF, 0x2D, 0x95, 255)))
        assertEquals("#C8A28C", ServerOrgansCache.hex(SurfaceMesh(FloatArray(3), IntArray(0))))
    }
}

class ServerTissueTest {
    private fun mesh(vararg rgba: Int) = SurfaceMesh(FloatArray(3), IntArray(0), rgba.map { it.toByte() }.toByteArray())

    @Test fun tablesMatchTheServerTissues() {
        assertEquals(19, ServerTissue.names.size)
        assertEquals(ServerTissue.names.size, ServerTissue.averageHex.size)
        assertEquals("kidney", ServerTissue.names[2])
        assertEquals("#833427", ServerTissue.averageHex[2])
    }

    @Test fun tissueIsTheFirstVertexGreen() {
        assertEquals(2, ServerTissue.index(mesh(180, 2, 0, 255)))
        assertEquals(18, ServerTissue.index(mesh(0, 18, 0, 255)))
        assertNull(ServerTissue.index(mesh(0, 19, 0, 255))) // not a tissue
        assertNull(ServerTissue.index(mesh(0, 200, 0, 255)))
        assertNull(ServerTissue.index(mesh(0, 2, 0))) // too short
        assertNull(ServerTissue.index(SurfaceMesh(FloatArray(3), IntArray(0))))
    }
}

class ServerOrgansCacheTest {
    @get:Rule val folder = TemporaryFolder()

    private val address = ServerAddress.parse("http://holo.test")!!
    private val server = ServerFileCache.cacheKey(address) // holo_test-80
    private lateinit var files: ServerFileCache
    private val bundled = mapOf(3 to ServerLabelCatalogue.Entry("right kidney"), 9 to ServerLabelCatalogue.Entry("kidney cyst"))
    private val logs = mutableListOf<String>()
    private lateinit var texturedKidney: ByteArray

    private fun cache() = ServerOrgansCache(files, { bundled }, Dispatchers.Unconfined, Dispatchers.Unconfined, log = { logs += it })

    private fun record(withTable: Boolean = true, withLabels: Boolean = true) = ApiRecord(
        id = "rec1",
        files = listOfNotNull(
            ApiFileRecord("mesh1", ApiFileType.Mz3, ApiMeshStyle.Coloured),
            ApiFileRecord("mesh2", ApiFileType.Mz3, ApiMeshStyle.Textured),
            ApiFileRecord("labels1", ApiFileType.NiftiSegmented).takeIf { withLabels },
            ApiFileRecord("table1", ApiFileType.LabelTable).takeIf { withTable },
        ),
    )

    /**
     * A kidney (label 3) and a cyst (label 9) beside it, 1 mm voxels; the mesh is each box's 8 corners, in the server's
     * order. (A cyst inside the kidney needs a denser mesh than 8 corners; ServerMeshSplitterTest covers that.)
     */
    private fun setUp(
        table: String? = """{"3": {"name": "right kidney", "ml": 120.0}, "9": {"name": "kidney cyst"}}""",
        kidneyTissue: Int = 2,
    ) {
        files = ServerFileCache(folder.newFolder("ServerFiles"))
        val n = 20
        val values = IntArray(n * n * n)
        fun box(label: Int, a: Int, b: Int) {
            for (z in a until b) for (y in a until b) for (x in a until b) values[x + n * (y + n * z)] = label
        }
        box(3, 2, 14); box(9, 15, 19)
        val sform = Array(3) { row -> DoubleArray(4) { if (it == row) 1.0 else 0.0 } }
        File(files.directory, "$server-labels1.nii").writeBytes(Nifti.nifti(n, n, n, values, sform = sform))

        fun corners(a: Int, b: Int): FloatArray {
            val c = listOf(a, b - 1)
            return c.flatMap { z -> c.flatMap { y -> c.flatMap { x -> listOf(x.toFloat(), y.toFloat(), z.toFloat()) } } }.toFloatArray()
        }
        val faces = intArrayOf(0, 1, 3, 0, 3, 2, 4, 6, 7, 4, 7, 5, 0, 4, 5, 0, 5, 1, 2, 3, 7, 2, 7, 6, 0, 2, 6, 0, 6, 4, 1, 5, 7, 1, 7, 3)
        val mesh = SurfaceMesh(
            corners(2, 14) + corners(15, 19),
            faces + faces.map { it + 8 },
            ByteArray(32) { if (it % 4 == 0) 200.toByte() else 40 } + ByteArray(32) { if (it % 4 == 1) 120 else 10 },
        )
        File(files.directory, "$server-mesh1.mz3").writeBytes(MZ3.write(mesh, colours = true))
        // The textured style: ambient light in red, the tissue index in green.
        texturedKidney = ByteArray(32) { byteArrayOf(180.toByte(), kidneyTissue.toByte(), 0, 255.toByte())[it % 4] }
        val textured = SurfaceMesh(mesh.vertices, mesh.indices, texturedKidney + ByteArray(32) { byteArrayOf(90, 2, 0, 255.toByte())[it % 4] })
        File(files.directory, "$server-mesh2.mz3").writeBytes(MZ3.write(textured, colours = true))
        if (table != null) File(files.directory, "$server-table1.json").writeText(table)
    }

    @Test fun splitsNamesAndCaches() = runBlocking {
        setUp()
        val progress = mutableListOf<ServerOrgansCache.Progress>()
        val organs = cache().organs(record(), address, "$server-mesh1.mz3") { progress += it }!!

        assertEquals(ServerOrgans.VERSION, organs.version)
        val (kidney, cyst) = organs.studyModel.structures
        assertEquals("right kidney", kidney.id)
        assertEquals("Right kidney", kidney.name)
        assertEquals(StructureGroup.Organs, kidney.group)
        assertEquals("#C82828", kidney.colorHex)
        assertEquals(120.0, kidney.volumeML, 0.0) // from the table
        assertEquals(StructureGroup.Lesions, cyst.group)
        assertEquals("#FF2D95", cyst.colorHex) // lesions always
        assertEquals(64 / 1000.0, cyst.volumeML, 1e-9) // 4×4×4 voxels of 1 mm³
        assertEquals(mapOf("right kidney" to 3, "kidney cyst" to 9), organs.labelValues)
        assertEquals("$server-rec1-organ-3.mz3", organs.meshNames["right kidney"])
        assertEquals(8, MZ3.read(files.file("$server-rec1-organ-9.mz3")!!.readBytes()).vertexCount)
        assertEquals(listOf("right kidney", "kidney cyst"), organs.studyModel.relevantStructureIds)
        assertTrue(progress.last() is ServerOrgansCache.Progress.Separating)

        // Cached: the label map isn't needed again.
        files.file("$server-labels1.nii")!!.delete()
        assertEquals(organs, cache().organs(record(), address, "$server-mesh1.mz3"))
        assertNotNull(files.file("$server-rec1-organs.json"))
    }

    @Test fun aMissingOrganFileMeansSplittingAgain() = runBlocking {
        setUp()
        val first = cache().organs(record(), address, "$server-mesh1.mz3")!!
        files.file("$server-rec1-organ-3.mz3")!!.delete()
        assertEquals(first, cache().organs(record(), address, "$server-mesh1.mz3"))
        assertNotNull(files.file("$server-rec1-organ-3.mz3"))
    }

    @Test fun noLabelMapMeansTheWholeMesh() = runBlocking {
        setUp()
        assertNull(cache().organs(record(withLabels = false), address, "$server-mesh1.mz3"))
    }

    @Test fun bundledNamesWhenTheRecordHasNoTable() = runBlocking {
        setUp(table = null)
        val organs = cache().organs(record(withTable = false), address, "$server-mesh1.mz3")!!
        assertEquals(listOf("right kidney", "kidney cyst"), organs.studyModel.structures.map { it.id })
        assertEquals(1728 / 1000.0, organs.studyModel.structures[0].volumeML, 1e-9) // counted
        assertNotNull(files.file("$server-rec1-organs.json"))
    }

    @Test fun aBrokenTableUsesBundledNamesWithoutCaching() = runBlocking {
        setUp(table = "[]")
        val organs = cache().organs(record(), address, "$server-mesh1.mz3")!!
        assertEquals("right kidney", organs.studyModel.structures[0].id)
        assertFalse(logs.isEmpty())
        // Not kept, so the record's own names are tried next time.
        assertNull(files.file("$server-rec1-organs.json"))
    }

    @Test fun labelsWithoutNamesAreLeftOut() = runBlocking {
        setUp(table = """{"3": {"name": "right kidney"}}""")
        val organs = cache().organs(record(), address, "$server-mesh1.mz3")!!
        assertEquals(listOf("right kidney"), organs.studyModel.structures.map { it.id })
    }

    @Test fun colouredSplitHasNoTexturedOrgans() = runBlocking {
        setUp()
        val organs = cache().organs(record(), address, "$server-mesh1.mz3")!!
        assertTrue(organs.texturedIDs.isEmpty())
        assertNull(MZ3.read(files.file("$server-rec1-organ-3.mz3")!!.readBytes()).colours)
    }

    @Test fun texturedSplitKeepsTissueDataExceptForLesions() = runBlocking {
        setUp()
        val organs = cache().organs(record(), address, "$server-mesh2.mz3", ApiMeshStyle.Textured)!!
        assertEquals(listOf("right kidney"), organs.texturedIDs) // the cyst is a lesion: flat
        val (kidney, cyst) = organs.studyModel.structures
        assertEquals("#833427", kidney.colorHex) // the kidney texture's average, as on the slices
        assertEquals("#FF2D95", cyst.colorHex)
        assertEquals("$server-rec1-organ-3-textured.mz3", organs.meshNames["right kidney"])
        val kidneyPiece = MZ3.read(files.file("$server-rec1-organ-3-textured.mz3")!!.readBytes())
        assertTrue(kidneyPiece.colours!!.contentEquals(texturedKidney)) // as iOS MZ3.write(colours: true)
        assertNull(MZ3.read(files.file("$server-rec1-organ-9-textured.mz3")!!.readBytes()).colours)
        // Kept apart from the coloured split's files.
        assertNotNull(files.file("$server-rec1-organs-textured.json"))
        assertNull(files.file("$server-rec1-organs.json"))
        assertEquals(organs, cache().organs(record(), address, "$server-mesh2.mz3", ApiMeshStyle.Textured))
    }

    @Test fun texturedPieceWithoutATissueIsFlatAndNotTextured() = runBlocking {
        setUp(kidneyTissue = 99)
        val organs = cache().organs(record(), address, "$server-mesh2.mz3", ApiMeshStyle.Textured)!!
        assertTrue(organs.texturedIDs.isEmpty())
        assertEquals("#C8A28C", organs.studyModel.structures[0].colorHex)
        assertNull(MZ3.read(files.file("$server-rec1-organ-3-textured.mz3")!!.readBytes()).colours)
    }
}
