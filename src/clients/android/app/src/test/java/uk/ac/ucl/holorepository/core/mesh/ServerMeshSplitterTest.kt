package uk.ac.ucl.holorepository.core.mesh

import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import uk.ac.ucl.holorepository.core.mesh.Nifti.nifti

/**
 * iOS has no splitter tests, so these port the Windows client's `ServerMeshSplitterTests` cases that match the iOS
 * algorithm (src/clients/windows/tests/HoloRepository.Core.Tests/SegmentationTests.cs). Windows builds its meshes
 * with its own surface extractor; here each organ is a box whose 8 corners sit on its outer voxels' centres.
 */
class ServerMeshSplitterTest {
    @get:Rule val folder = TemporaryFolder()

    private val spacing = doubleArrayOf(0.8, 0.8, 2.0)

    private class Box(val label: Int, val x0: Int, val x1: Int, val y0: Int, val y1: Int, val z0: Int, val z1: Int)

    /** Windows' phantom: a "kidney" with a "cyst" inside, a separate organ, and an organ in two pieces. */
    private val kidney = Box(3, 4, 20, 4, 20, 4, 20)
    private val cyst = Box(9, 9, 15, 9, 15, 9, 15)
    private val organ = Box(5, 26, 34, 4, 12, 4, 12)
    private val pieceA = Box(7, 26, 32, 20, 26, 20, 26)
    private val pieceB = Box(7, 26, 32, 30, 36, 30, 36)

    private fun labelMap(n: IntArray, boxes: List<Box>, spacing: DoubleArray = this.spacing): ByteArray {
        val values = IntArray(n[0] * n[1] * n[2])
        for (b in boxes) for (z in b.z0 until b.z1) for (y in b.y0 until b.y1) for (x in b.x0 until b.x1) {
            values[x + n[0] * (y + n[1] * z)] = b.label
        }
        val sform = Array(3) { row -> DoubleArray(4) { if (it == row) spacing[row] else 0.0 } }
        return nifti(n[0], n[1], n[2], values, sform = sform)
    }

    /** A closed box surface: its 8 corners (mm) and 12 triangles. */
    private fun boxMesh(b: Box, spacing: DoubleArray = this.spacing): SurfaceMesh {
        val xs = listOf(b.x0, b.x1 - 1); val ys = listOf(b.y0, b.y1 - 1); val zs = listOf(b.z0, b.z1 - 1)
        val vertices = FloatArray(24)
        var i = 0
        for (z in zs) for (y in ys) for (x in xs) {
            vertices[i++] = (x * spacing[0]).toFloat(); vertices[i++] = (y * spacing[1]).toFloat(); vertices[i++] = (z * spacing[2]).toFloat()
        }
        val faces = intArrayOf(
            0, 1, 3, 0, 3, 2, 4, 6, 7, 4, 7, 5, 0, 4, 5, 0, 5, 1,
            2, 3, 7, 2, 7, 6, 0, 2, 6, 0, 6, 4, 1, 5, 7, 1, 7, 3,
        )
        return SurfaceMesh(vertices, faces)
    }

    /** The server's layout: the meshes appended one after another, colours optional. */
    private fun append(meshes: List<SurfaceMesh>, colours: List<ByteArray>? = null): SurfaceMesh {
        val vertices = meshes.flatMap { it.vertices.toList() }.toFloatArray()
        var offset = 0
        val indices = meshes.flatMap { m -> m.indices.map { it + offset }.also { offset += m.vertexCount } }.toIntArray()
        return SurfaceMesh(vertices, indices, colours?.reduce { a, b -> a + b })
    }

    private val phantomBoxes get() = listOf(kidney, cyst, organ, pieceA, pieceB)
    private val dims = intArrayOf(40, 40, 40)

    private fun present(map: LabelMap) = map.labelCounts().let { c -> (1 until 256).filter { c[it] > 0 } }

    @Test fun splitsTheCombinedMeshBackIntoEachLabel() {
        val map = LabelMap.read(labelMap(dims, phantomBoxes))
        // Increasing label order, as the server appends them; label 7 is one mesh in two pieces.
        val parts = mapOf(3 to boxMesh(kidney), 5 to boxMesh(organ), 7 to append(listOf(boxMesh(pieceA), boxMesh(pieceB))), 9 to boxMesh(cyst))
        val split = ServerMeshSplitter.split(append(parts.values.toList()), map, present(map))

        assertEquals(listOf(3, 5, 7, 9), split.keys.toList())
        for ((label, mesh) in parts) {
            assertEquals("label $label", mesh.vertexCount, split[label]!!.vertexCount)
            assertEquals("label $label", mesh.triangleCount, split[label]!!.triangleCount)
            assertEquals("label $label", mesh, split[label])
        }
    }

    @Test fun keepsTheServerColoursPerOrgan() {
        val map = LabelMap.read(labelMap(dims, phantomBoxes))
        val meshes = listOf(boxMesh(kidney), boxMesh(organ), boxMesh(pieceA), boxMesh(pieceB), boxMesh(cyst))
        val labelsInOrder = listOf(3, 5, 7, 7, 9)
        val colours = meshes.indices.map { i -> ByteArray(8 * 4) { k -> if (k % 4 == 0) (labelsInOrder[i] * 20).toByte() else 100 } }
        // Through MZ3 with colours, as the app receives it.
        val read = MZ3.read(MZ3.write(append(meshes, colours), colours = true))
        val split = ServerMeshSplitter.split(read, map, present(map))
        assertEquals(140, split[7]!!.colours!![0].toInt() and 0xFF)
        assertEquals(16 * 4, split[7]!!.colours!!.size)
        assertEquals(60, split[3]!!.colours!![0].toInt() and 0xFF)
    }

    @Test fun findsBlocksNoTriangleCrosses() {
        val mesh = SurfaceMesh(FloatArray(18), intArrayOf(0, 1, 2, 2, 1, 0, 3, 5, 4))
        val blocks = ServerMeshSplitter.findBlocks(mesh)
        assertEquals(listOf(0 to 2, 3 to 5), blocks.map { it.first to it.last })
        assertArrayEquals(intArrayOf(0, 1), blocks[0].triangles)
        assertArrayEquals(intArrayOf(2), blocks[1].triangles)
    }

    @Test fun strayVerticesAreNotABlock() {
        val mesh = SurfaceMesh(FloatArray(12), intArrayOf(0, 1, 2)) // vertex 3 is used by nothing
        assertEquals(listOf(0 to 2), ServerMeshSplitter.findBlocks(mesh).map { it.first to it.last })
    }

    @Test fun keepsLabelsInIncreasingOrderAlongTheBlocks() {
        // Block 1 looks more like label 0 than label 1, but it comes after a block of label 1, so it must be 1 or 2.
        val votes = listOf(intArrayOf(0, 10, 0), intArrayOf(6, 5, 0), intArrayOf(0, 0, 9), intArrayOf(0, 0, 0))
        assertArrayEquals(intArrayOf(1, 1, 2, -1), ServerMeshSplitter.assignInOrder(votes, 3))
    }

    @Test fun aBlockForcedUnderAnotherLabelIsNotTrusted() {
        val votes = listOf(intArrayOf(10, 0), intArrayOf(7, 4))
        val assigned = ServerMeshSplitter.assignInOrder(votes, 2)
        assertArrayEquals(intArrayOf(0, 0), assigned)
        assertEquals(setOf(0, 1), ServerMeshSplitter.unsureLabels(votes, assigned, 2))
        // Every label has its own block: nothing to doubt.
        assertTrue(ServerMeshSplitter.unsureLabels(listOf(intArrayOf(10, 2), intArrayOf(3, 9)), intArrayOf(0, 1), 2).isEmpty())
    }

    /** Windows' two organs sharing a face at x = 15, 1 mm voxels. */
    private val four = Box(4, 3, 15, 4, 16, 4, 16)
    private val six = Box(6, 15, 27, 4, 16, 4, 16)
    private val one = doubleArrayOf(1.0, 1.0, 1.0)

    @Test fun adjacentOrgansSplitAtTheirSharedBoundary() {
        val map = LabelMap.read(labelMap(intArrayOf(30, 20, 20), listOf(four, six), one))
        val split = ServerMeshSplitter.split(append(listOf(boxMesh(four, one), boxMesh(six, one))), map, present(map))
        assertEquals(boxMesh(four, one), split[4])
        assertEquals(boxMesh(six, one), split[6])
    }

    @Test fun adjacentOrgansOutOfOrderAreLeftOut() {
        val map = LabelMap.read(labelMap(intArrayOf(30, 20, 20), listOf(four, six), one))
        // Not in increasing label order, so the order rule would put both under one label: neither is trusted.
        val split = ServerMeshSplitter.split(append(listOf(boxMesh(six, one), boxMesh(four, one))), map, present(map))
        assertTrue(split.isEmpty())
    }

    @Test fun nothingToSplit() {
        val map = LabelMap.read(labelMap(dims, phantomBoxes))
        assertTrue(ServerMeshSplitter.split(SurfaceMesh(FloatArray(0), IntArray(0)), map, present(map)).isEmpty())
        assertTrue(ServerMeshSplitter.split(boxMesh(kidney), map, emptyList()).isEmpty())
    }

    private fun files(): Pair<File, File> {
        val parts = listOf(boxMesh(kidney), boxMesh(organ), boxMesh(pieceA), boxMesh(pieceB), boxMesh(cyst))
        val mesh = folder.newFile("mesh.mz3").apply { writeBytes(MZ3.write(append(parts))) }
        val labels = folder.newFile("labels.nii").apply { writeBytes(labelMap(dims, phantomBoxes)) }
        return mesh to labels
    }

    @Test fun splitsFilesWithProgressAndCounts() = runBlocking {
        val (mesh, labels) = files()
        val progress = mutableListOf<Double>()
        val result = ServerMeshSplitter.split(mesh, labels, onProgress = { progress += it }, dispatcher = Dispatchers.Unconfined)
        assertEquals(listOf(3, 5, 7, 9), result.pieces.keys.toList())
        assertEquals(6L * 6 * 6, result.labelCounts[9])
        assertEquals(16L * 16 * 16 - 6 * 6 * 6, result.labelCounts[3])
        assertEquals(0.8 * 0.8 * 2.0, result.voxelVolume, 1e-6)
        assertEquals(0.0, progress.first(), 0.0)
        assertEquals(1.0, progress.last(), 0.0)
        assertEquals(progress.sorted(), progress)
    }

    @Test fun stopsWhenCancelled() = runBlocking {
        val (mesh, labels) = files()
        try {
            ServerMeshSplitter.split(mesh, labels, dispatcher = Dispatchers.Unconfined, onProgress = {
                if (it > 0.3) throw CancellationException("stop")
            })
            fail("should stop")
        } catch (_: CancellationException) {
        }
    }

    @Test fun badFilesThrow() = runBlocking {
        val (_, labels) = files()
        val notMesh = folder.newFile("bad.mz3").apply { writeBytes(ByteArray(20)) }
        try {
            ServerMeshSplitter.split(notMesh, labels, dispatcher = Dispatchers.Unconfined)
            fail("should throw")
        } catch (_: ServerFileFormatError) {
        }
    }
}
