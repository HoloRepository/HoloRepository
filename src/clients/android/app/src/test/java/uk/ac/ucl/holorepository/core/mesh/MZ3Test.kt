package uk.ac.ucl.holorepository.core.mesh

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.GZIPOutputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Test

/** iOS has no MZ3 tests or fixtures, so these meshes are built here. */
class MZ3Test {
    /** Two triangles sharing an edge (a square), with a colour per vertex. */
    private val square = SurfaceMesh(
        vertices = floatArrayOf(0f, 0f, 0f, 10f, 0f, 0f, 10f, 10f, 0f, 0f, 10f, -2.5f),
        indices = intArrayOf(0, 1, 2, 0, 2, 3),
        colours = byteArrayOf(-1, 0, 0, -1, 0, -1, 0, -1, 0, 0, -1, -1, 10, 20, 30, -1),
    )

    private fun gzip(bytes: ByteArray) = ByteArrayOutputStream().also { out -> GZIPOutputStream(out).use { it.write(bytes) } }.toByteArray()

    @Test fun writeWithoutColoursHasFacesAndVerticesOnly() {
        val data = MZ3.write(square)
        assertEquals(16 + 6 * 4 + 12 * 4, data.size)
        val header = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
        assertEquals(0x5A4D, header.getShort(0).toInt())
        assertEquals(3, header.getShort(2).toInt()) // faces | vertices
        assertEquals(2, header.getInt(4))
        assertEquals(4, header.getInt(8))
        assertEquals(0, header.getInt(12))

        val read = MZ3.read(data)
        assertArrayEquals(square.vertices, read.vertices, 0f)
        assertArrayEquals(square.indices, read.indices)
        assertNull(read.colours)
    }

    @Test fun writeReadWriteGivesTheSameMeshWithColours() {
        val data = MZ3.write(square, colours = true)
        assertEquals(7, ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN).getShort(2).toInt())
        val read = MZ3.read(data)
        assertEquals(square, read)
        assertArrayEquals(data, MZ3.write(read, colours = true))
    }

    @Test fun coloursOfTheWrongLengthAreLeftOut() {
        val odd = SurfaceMesh(square.vertices, square.indices, byteArrayOf(1, 2, 3))
        assertNull(MZ3.read(MZ3.write(odd, colours = true)).colours)
    }

    @Test fun readsGzippedFiles() {
        assertEquals(square, MZ3.read(gzip(MZ3.write(square, colours = true))))
    }

    @Test fun skipsTheHeaderExtra() {
        val plain = MZ3.write(square)
        val withSkip = ByteBuffer.allocate(plain.size + 8).order(ByteOrder.LITTLE_ENDIAN)
        withSkip.put(plain, 0, 12).putInt(8).put(ByteArray(8)).put(plain, 16, plain.size - 16)
        val read = MZ3.read(withSkip.array())
        assertArrayEquals(square.indices, read.indices)
        assertArrayEquals(square.vertices, read.vertices, 0f)
    }

    @Test fun rejectsBadFiles() {
        fun rejects(data: ByteArray) = try { MZ3.read(data); fail("should reject") } catch (_: ServerFileFormatError) {}
        rejects(ByteArray(0))
        rejects(ByteArray(16)) // no magic
        rejects(MZ3.write(square).copyOf(30)) // truncated
        val badIndex = MZ3.write(SurfaceMesh(square.vertices, intArrayOf(0, 1, 9)))
        rejects(badIndex)
        val noFaces = MZ3.write(square).also { it[2] = 2 }
        rejects(noFaces)
        rejects(byteArrayOf(0x1F, 0x8B.toByte(), 1, 2, 3)) // broken gzip
    }

    @Test fun gzipStreamPassesPlainBytesThrough() {
        val plain = byteArrayOf(1, 2, 3, 4)
        assertArrayEquals(plain, Gzip.maybeDecompressing(plain.inputStream()).readBytes())
        assertArrayEquals(plain, Gzip.maybeDecompressing(gzip(plain).inputStream()).readBytes())
    }
}
