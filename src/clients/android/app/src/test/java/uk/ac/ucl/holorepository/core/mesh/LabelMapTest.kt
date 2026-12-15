package uk.ac.ucl.holorepository.core.mesh

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.GZIPOutputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import uk.ac.ucl.holorepository.core.mesh.Nifti.nifti

/**
 * iOS has no NIfTI tests, so these label maps are built here, with expected values worked out by hand from the
 * NIfTI-1 header rules that iOS `LabelMap` follows.
 */
class LabelMapTest {
    @get:Rule val folder = TemporaryFolder()

    private val cube = IntArray(2 * 3 * 4) { i -> if (i % 5 == 0) 7 else i % 3 } // labels 0, 1, 2, 7

    @Test fun readsDimensionsAndValuesInXFastestOrder() {
        val map = LabelMap.read(nifti(2, 3, 4, cube))
        assertEquals(listOf(2, 3, 4), listOf(map.nx, map.ny, map.nz))
        assertEquals(cube[1 + 2 * (2 + 3 * 3)], map.label(1, 2, 3))
        assertEquals(cube[0], map.label(0, 0, 0))
        assertEquals(0, map.label(-1, 0, 0))
        assertEquals(0, map.label(2, 0, 0))
        assertEquals(0, map.label(0, 0, 4))
    }

    @Test fun countsLabels() {
        val counts = LabelMap.read(nifti(2, 3, 4, cube)).labelCounts()
        for (label in listOf(0, 1, 2, 7)) assertEquals(cube.count { it == label }.toLong(), counts[label])
        assertEquals(cube.size.toLong(), counts.sum())
    }

    @Test fun everyDatatypeIOSReads() {
        val values = intArrayOf(0, 5, 132, 255, 1, 2, 3, 4)
        for (type in listOf(2, 4, 512, 8, 768)) {
            val map = LabelMap.read(nifti(2, 2, 2, values, datatype = type))
            assertEquals("datatype $type", 132, map.label(0, 1, 0))
            assertEquals("datatype $type", 255, map.label(1, 1, 0))
        }
        // Int8: 255 reads as -1 and isn't counted.
        val signed = LabelMap.read(nifti(2, 2, 2, values, datatype = 256))
        assertEquals(-1, signed.label(1, 1, 0))
        assertEquals(0L, signed.labelCounts()[255])
        // Values above 255 are ignored by the counts.
        val big = LabelMap.read(nifti(2, 2, 2, intArrayOf(300, 0, 0, 0, 0, 0, 0, 0), datatype = 4))
        assertEquals(300, big.label(0, 0, 0))
        assertEquals(7L, big.labelCounts().sum())
    }

    @Test fun sformMapsVoxelsToMillimetres() {
        // 0.8 mm in x and y, 2.5 mm slices, flipped x, origin at (100, -50, 20).
        val sform = arrayOf(
            doubleArrayOf(-0.8, 0.0, 0.0, 100.0),
            doubleArrayOf(0.0, 0.8, 0.0, -50.0),
            doubleArrayOf(0.0, 0.0, 2.5, 20.0),
        )
        val map = LabelMap.read(nifti(2, 3, 4, cube, sform = sform))
        assertEquals(0.8 * 0.8 * 2.5, map.voxelVolume, 1e-6)
        // Voxel (1, 2, 3) is at (100 - 0.8, -50 + 1.6, 20 + 7.5).
        assertArrayEquals(intArrayOf(1, 2, 3), map.voxelNearest(99.2f, -48.4f, 27.5f))
        // Nearest: 0.3 mm from voxel 1 in x rounds to it.
        assertArrayEquals(intArrayOf(1, 2, 3), map.voxelNearest(99.0f, -48.2f, 28.0f))
        assertArrayEquals(intArrayOf(-2, 0, 0), map.voxelNearest(101.6f, -50f, 20f))
    }

    @Test fun halvesRoundAwayFromZeroAsSwift() {
        val map = LabelMap.read(nifti(2, 3, 4, cube)) // no orientation: pixdim only
        assertArrayEquals(intArrayOf(1, -1, 3), map.voxelNearest(0.5f, -0.5f, 2.5f))
    }

    @Test fun qformTurnsScalesAndFlips() {
        // 90° about z (b = c = 0, d = sin 45°), qfac -1 flips z, 2 mm voxels, origin (10, 20, 30).
        val d = Math.sqrt(0.5)
        val map = LabelMap.read(
            nifti(2, 3, 4, cube, pixdim = doubleArrayOf(-1.0, 2.0, 2.0, 2.0), quatern = doubleArrayOf(0.0, 0.0, d, 10.0, 20.0, 30.0))
        )
        val expected = arrayOf(
            doubleArrayOf(0.0, -2.0, 0.0, 10.0),
            doubleArrayOf(2.0, 0.0, 0.0, 20.0),
            doubleArrayOf(0.0, 0.0, -2.0, 30.0),
        )
        for (row in 0..2) assertArrayEquals(expected[row], map.affine[row], 1e-6)
        assertEquals(8.0, map.voxelVolume, 1e-6)
        // Voxel (1, 2, 3) → (10 - 4, 20 + 2, 30 - 6).
        assertArrayEquals(intArrayOf(1, 2, 3), map.voxelNearest(6f, 22f, 24f))
    }

    @Test fun sformWinsOverQform() {
        val sform = arrayOf(doubleArrayOf(3.0, 0.0, 0.0, 0.0), doubleArrayOf(0.0, 3.0, 0.0, 0.0), doubleArrayOf(0.0, 0.0, 3.0, 0.0))
        val map = LabelMap.read(nifti(2, 3, 4, cube, sform = sform, quatern = doubleArrayOf(0.0, 0.0, 0.0, 5.0, 5.0, 5.0)))
        assertEquals(27.0, map.voxelVolume, 1e-6)
    }

    @Test fun opensFilesMappedAndGzipped() {
        val bytes = nifti(2, 3, 4, cube, voxOffset = 400)
        val plain = folder.newFile("labels.nii").apply { writeBytes(bytes) }
        assertEquals(cube[5], LabelMap.open(plain).label(1, 2, 0))

        val gz = folder.newFile("labels.nii.gz").apply {
            writeBytes(ByteArrayOutputStream().also { out -> GZIPOutputStream(out).use { it.write(bytes) } }.toByteArray())
        }
        val temp = folder.newFolder("temp")
        val map = LabelMap.open(gz, tempDir = temp)
        assertEquals(cube[5], map.label(1, 2, 0))
        assertEquals(cube.count { it == 7 }.toLong(), map.labelCounts()[7])
        assertTrue("the temporary file is removed", temp.listFiles()!!.isEmpty())
    }

    @Test fun rejectsBadFiles() {
        fun rejects(bytes: ByteArray) = try { LabelMap.read(bytes); fail("should reject") } catch (_: ServerFileFormatError) {}
        rejects(ByteArray(100))
        rejects(ByteArray(400)) // sizeof_hdr isn't 348
        rejects(nifti(2, 3, 4, cube).copyOf(360)) // voxels missing
        rejects(nifti(2, 3, 4, cube).also { it[70] = 16 }) // float32 isn't a label type
        rejects(nifti(2, 3, 4, cube).also { it[42] = 0 }) // nx = 0
        val singular = arrayOf(DoubleArray(4), DoubleArray(4), DoubleArray(4))
        rejects(nifti(2, 3, 4, cube, sform = singular))
    }
}
