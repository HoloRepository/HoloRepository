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
import uk.ac.ucl.holorepository.core.api.ApiMeshPart
import uk.ac.ucl.holorepository.core.api.ApiMeshStyle
import uk.ac.ucl.holorepository.core.api.ApiRecord
import uk.ac.ucl.holorepository.core.api.ServerAddress
import uk.ac.ucl.holorepository.core.mesh.MZ3
import uk.ac.ucl.holorepository.core.mesh.SurfaceMesh
import uk.ac.ucl.holorepository.core.model.StructureGroup

class ServerLabelCatalogueTest {
    @Test fun groupsByTissueAsTheServerViewer() {
        fun group(name: String, tissue: String?) = ServerLabelCatalogue.group(name, tissue)
        assertEquals(StructureGroup.Vessels, group("coronary arteries", "artery"))
        assertEquals(StructureGroup.Vessels, group("venous sinuses", "vein"))
        assertEquals(StructureGroup.Bones, group("hyoid", "bone"))
        assertEquals(StructureGroup.Bones, group("thyroid cartilage", "bone"))
        assertEquals(StructureGroup.Muscles, group("soft palate", "muscle"))
        assertEquals(StructureGroup.NervousSystem, group("left optic nerve", "nerve"))
        assertEquals(StructureGroup.NervousSystem, group("thalamus", "brain"))
        assertEquals(StructureGroup.Organs, group("liver", "liver"))
        assertEquals(StructureGroup.Organs, group("myocardium", "heart"))
        assertEquals(StructureGroup.Other, group("trachea", "other"))
        assertEquals(StructureGroup.Other, group("something new", "plasma")) // unknown values mean other
        assertEquals(StructureGroup.Other, group("liver", null))
    }

    @Test fun lesionsByNameFirst() {
        assertEquals(StructureGroup.Lesions, ServerLabelCatalogue.group("left kidney cyst", "other"))
        assertEquals(StructureGroup.Lesions, ServerLabelCatalogue.group("bone lesion", "other"))
        assertEquals(StructureGroup.Lesions, ServerLabelCatalogue.group("Liver Tumor", "liver"))
    }

    @Test fun displayNameCapitalisesTheFirstLetter() {
        assertEquals("Right kidney", ServerLabelCatalogue.displayName("right kidney"))
        assertEquals("", ServerLabelCatalogue.displayName(""))
    }

    @Test fun readsLabelTables() {
        val table = ServerLabelCatalogue.table("""{"1": {"name": "liver", "parent": null, "ml": 1500.5, "tissue": "liver"}, "x": {"name": "no"}, "5": {"name": "right kidney"}}""")!!
        assertEquals(setOf(1, 5), table.keys)
        assertEquals(1500.5, table[1]!!.ml!!, 0.0)
        assertEquals("liver", table[1]!!.tissue)
        assertNull(table[5]!!.ml)
        assertNull(table[5]!!.tissue)
        assertNull(ServerLabelCatalogue.table("[1, 2]"))
        assertNull(ServerLabelCatalogue.table("not json"))
    }

    @Test fun readsARealLabelTable() {
        // Saved from the server (a job from before `tissue`).
        val text = checkNotNull(javaClass.classLoader?.getResource("label-table.json")).readText()
        val table = ServerLabelCatalogue.table(text)!!
        assertEquals(42, table.size)
        assertEquals("liver", table[1]!!.name)
        assertEquals(1044.657, table[1]!!.ml!!, 0.0)
        assertEquals("right kidney cyst", table[117]!!.name)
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
    private val logs = mutableListOf<String>()
    private lateinit var kidneyColours: ByteArray

    private fun cache() = ServerOrgansCache(files, Dispatchers.Unconfined, Dispatchers.Unconfined, log = { logs += it })

    private fun record(withParts: Boolean = true, withTable: Boolean = true) = ApiRecord(
        id = "rec1",
        files = listOfNotNull(
            ApiFileRecord("mesh", ApiFileType.Mz3, ApiMeshStyle.Textured),
            ApiFileRecord("parts", ApiFileType.MeshParts).takeIf { withParts },
            ApiFileRecord("table", ApiFileType.LabelTable).takeIf { withTable },
        ),
    )

    /**
     * A kidney (label 3) and a cyst (label 9): two boxes of 8 corners and 12 faces, one after the other as the server
     * writes them, each vertex with its ambient light in red and its tissue in green.
     */
    private fun setUp(
        table: String? = """{"3": {"name": "right kidney", "ml": 120.0, "tissue": "kidney"}, "9": {"name": "kidney cyst", "ml": 0.04, "tissue": "other"}}""",
        parts: String = """[{"label": 3, "first_vertex": 0, "vertex_count": 8, "first_face": 0, "face_count": 12},""" +
            """ {"label": 9, "first_vertex": 8, "vertex_count": 8, "first_face": 12, "face_count": 12}]""",
        kidneyTissue: Int = 2,
    ) {
        if (!::files.isInitialized) files = ServerFileCache(folder.newFolder("ServerFiles"))
        fun corners(a: Int, b: Int): FloatArray {
            val c = listOf(a, b)
            return c.flatMap { z -> c.flatMap { y -> c.flatMap { x -> listOf(x.toFloat(), y.toFloat(), z.toFloat()) } } }.toFloatArray()
        }
        val faces = intArrayOf(0, 1, 3, 0, 3, 2, 4, 6, 7, 4, 7, 5, 0, 4, 5, 0, 5, 1, 2, 3, 7, 2, 7, 6, 0, 2, 6, 0, 6, 4, 1, 5, 7, 1, 7, 3)
        kidneyColours = ByteArray(32) { byteArrayOf(180.toByte(), kidneyTissue.toByte(), 0, 255.toByte())[it % 4] }
        val mesh = SurfaceMesh(
            corners(2, 13) + corners(15, 18),
            faces + faces.map { it + 8 },
            kidneyColours + ByteArray(32) { byteArrayOf(90, 18, 0, 255.toByte())[it % 4] },
        )
        File(files.directory, "$server-mesh.mz3").writeBytes(MZ3.write(mesh, colours = true))
        File(files.directory, "$server-parts.json").writeText(parts)
        if (table != null) File(files.directory, "$server-table.json").writeText(table)
    }

    @Test fun cutsNamesAndCaches() = runBlocking {
        setUp()
        val organs = cache().organs(record(), address, "$server-mesh.mz3")!!

        assertEquals(ServerOrgans.VERSION, organs.version)
        val (kidney, cyst) = organs.studyModel.structures
        assertEquals("right kidney", kidney.id)
        assertEquals("Right kidney", kidney.name)
        assertEquals(StructureGroup.Organs, kidney.group)
        assertEquals("#833427", kidney.colorHex) // the kidney texture's average, as on the slices
        assertEquals(120.0, kidney.volumeML!!, 0.0)
        assertEquals(StructureGroup.Lesions, cyst.group)
        assertEquals("#FF2D95", cyst.colorHex) // lesions always
        assertEquals(0.04, cyst.volumeML!!, 0.0)
        assertEquals(mapOf("right kidney" to 3, "kidney cyst" to 9), organs.labelValues)
        assertEquals(listOf("right kidney"), organs.texturedIDs) // the cyst is a lesion: flat
        assertEquals("$server-rec1-organ-3.mz3", organs.meshNames["right kidney"])
        assertEquals(listOf("right kidney", "kidney cyst"), organs.studyModel.relevantStructureIds)

        val kidneyPiece = MZ3.read(files.file("$server-rec1-organ-3.mz3")!!.readBytes())
        assertEquals(8, kidneyPiece.vertexCount)
        assertEquals(12, kidneyPiece.triangleCount)
        assertTrue(kidneyPiece.colours!!.contentEquals(kidneyColours)) // as iOS MZ3.write(colours: true)
        val cystPiece = MZ3.read(files.file("$server-rec1-organ-9.mz3")!!.readBytes())
        assertNull(cystPiece.colours)
        assertEquals(15f, cystPiece.vertices[0]) // the cyst's own corners, renumbered from 0
        assertTrue(cystPiece.indices.all { it in 0 until 8 })

        // Cached: the mesh parts aren't needed again.
        files.file("$server-parts.json")!!.delete()
        assertEquals(organs, cache().organs(record(), address, "$server-mesh.mz3"))
        assertNotNull(files.file("$server-rec1-organs.json"))
    }

    @Test fun aMissingOrganFileMeansCuttingAgain() = runBlocking {
        setUp()
        val first = cache().organs(record(), address, "$server-mesh.mz3")!!
        files.file("$server-rec1-organ-3.mz3")!!.delete()
        assertEquals(first, cache().organs(record(), address, "$server-mesh.mz3"))
        assertNotNull(files.file("$server-rec1-organ-3.mz3"))
    }

    @Test fun noMeshPartsOrTableMeansTheWholeModel() = runBlocking {
        setUp()
        assertNull(cache().organs(record(withParts = false), address, "$server-mesh.mz3"))
        assertNull(cache().organs(record(withTable = false), address, "$server-mesh.mz3"))
    }

    @Test fun aTableWithoutTissueUsesTheTissueInTheMesh() = runBlocking {
        setUp(table = """{"3": {"name": "right kidney", "ml": 120.0}, "9": {"name": "spinal cord"}}""")
        val (kidney, cord) = cache().organs(record(), address, "$server-mesh.mz3")!!.studyModel.structures
        assertEquals(StructureGroup.Organs, kidney.group) // green 2: kidney
        assertEquals(StructureGroup.Other, cord.group) // green 18: other
        assertNull(cord.volumeML)
    }

    @Test fun brokenFilesMeanTheWholeModel() = runBlocking {
        setUp(table = "[]")
        assertNull(cache().organs(record(), address, "$server-mesh.mz3"))
        assertFalse(logs.isEmpty())
        setUp(parts = "not json")
        assertNull(cache().organs(record(), address, "$server-mesh.mz3"))
    }

    @Test fun labelsWithoutNamesOrOutsideTheMeshAreLeftOut() = runBlocking {
        setUp(
            table = """{"3": {"name": "right kidney", "tissue": "kidney"}, "9": {"name": "kidney cyst"}}""",
            parts = """[{"label": 3, "first_vertex": 0, "vertex_count": 8, "first_face": 0, "face_count": 12},""" +
                """ {"label": 9, "first_vertex": 8, "vertex_count": 99, "first_face": 12, "face_count": 12},""" +
                """ {"label": 4, "first_vertex": 8, "vertex_count": 8, "first_face": 12, "face_count": 12}]""",
        )
        val organs = cache().organs(record(), address, "$server-mesh.mz3")!!
        assertEquals(listOf("right kidney"), organs.studyModel.structures.map { it.id })
    }

    @Test fun aPieceWithoutATissueIsFlatAndNotTextured() = runBlocking {
        setUp(kidneyTissue = 99)
        val organs = cache().organs(record(), address, "$server-mesh.mz3")!!
        assertTrue(organs.texturedIDs.isEmpty())
        assertEquals("#C8A28C", organs.studyModel.structures[0].colorHex)
        assertNull(MZ3.read(files.file("$server-rec1-organ-3.mz3")!!.readBytes()).colours)
    }
}

class SurfaceMeshPartTest {
    private val mesh = SurfaceMesh(
        FloatArray(18) { it.toFloat() }, // 6 vertices
        intArrayOf(0, 1, 2, 3, 4, 5, 3, 5, 4),
        ByteArray(24) { it.toByte() },
    )

    @Test fun cutsAPartAndRenumbersItsFaces() {
        val part = mesh.part(ApiMeshPart(label = 7, firstVertex = 3, vertexCount = 3, firstFace = 1, faceCount = 2))!!
        assertEquals(3, part.vertexCount)
        assertEquals(9f, part.vertices[0])
        assertTrue(part.indices.contentEquals(intArrayOf(0, 1, 2, 0, 2, 1)))
        assertTrue(part.colours!!.contentEquals(ByteArray(12) { (12 + it).toByte() }))
    }

    @Test fun refusesRangesOutsideThePart() {
        assertNull(mesh.part(ApiMeshPart(1, firstVertex = 3, vertexCount = 4, firstFace = 1, faceCount = 2))) // past the end
        assertNull(mesh.part(ApiMeshPart(1, firstVertex = 0, vertexCount = 3, firstFace = 0, faceCount = 2))) // face uses vertex 3
        assertNull(mesh.part(ApiMeshPart(1, firstVertex = 0, vertexCount = 0, firstFace = 0, faceCount = 1)))
    }
}
