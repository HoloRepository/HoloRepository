package uk.ac.ucl.holorepository.core.mesh

import java.io.ByteArrayInputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.GZIPInputStream
import uk.ac.ucl.holorepository.core.api.ApiMeshPart

// The server's mesh format, and cutting one structure out of the record's textured mesh with its `mesh_parts` range.
// A port of the iOS app's MZ3.swift; keep them in step. Plain Kotlin (no Android imports), so it runs in unit tests.

/** Why a server file couldn't be read (as iOS `ServerFileFormatError`). */
sealed class ServerFileFormatError(message: String) : IOException(message) {
    class NotGzip : ServerFileFormatError("Not a gzip file")
    class BadMZ3 : ServerFileFormatError("Not a valid MZ3 mesh")
}

/** A triangle mesh in RAS millimetres, as the server writes it (iOS `SurfaceMesh`). */
class SurfaceMesh(
    /** x, y, z per vertex. */
    val vertices: FloatArray,
    /** Three vertex indices per triangle. */
    val indices: IntArray,
    /** RGBA per vertex, when the file has colours. */
    val colours: ByteArray? = null,
) {
    val vertexCount: Int get() = vertices.size / 3
    val triangleCount: Int get() = indices.size / 3

    /**
     * One structure of the record's mesh, from its `mesh_parts` range: its vertices (and their colours) and its faces,
     * renumbered from 0, as iOS `SurfaceMesh.part`. Null if the range is outside the mesh or a face uses a vertex
     * outside the part.
     */
    fun part(range: ApiMeshPart): SurfaceMesh? {
        val v0 = range.firstVertex
        val f0 = range.firstFace
        if (v0 < 0 || range.vertexCount <= 0 || f0 < 0 || range.faceCount <= 0 ||
            v0.toLong() + range.vertexCount > vertexCount || f0.toLong() + range.faceCount > triangleCount) return null
        val end = v0 + range.vertexCount
        val faces = indices.copyOfRange(f0 * 3, (f0 + range.faceCount) * 3)
        for (i in faces.indices) {
            if (faces[i] < v0 || faces[i] >= end) return null
            faces[i] -= v0
        }
        return SurfaceMesh(
            vertices.copyOfRange(v0 * 3, end * 3),
            faces,
            colours?.takeIf { it.size == vertexCount * 4 }?.copyOfRange(v0 * 4, end * 4),
        )
    }

    override fun equals(other: Any?): Boolean =
        other is SurfaceMesh && vertices.contentEquals(other.vertices) && indices.contentEquals(other.indices) &&
            (colours?.contentEquals(other.colours) ?: (other.colours == null))

    override fun hashCode(): Int = 31 * vertices.contentHashCode() + indices.contentHashCode()

    override fun toString() = "SurfaceMesh($vertexCount vertices, $triangleCount triangles, colours=${colours != null})"
}

object MZ3 {
    private const val MAGIC = 0x5A4D // "MZ"
    private const val FACES_BIT = 1
    private const val VERTICES_BIT = 2
    private const val RGBA_BIT = 4

    /** Reads an MZ3 mesh, gzipped (as the server writes it) or not. */
    fun read(fileData: ByteArray): SurfaceMesh {
        val data = if (Gzip.isGzip(fileData)) Gzip.decompress(fileData) else fileData
        val buffer = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
        if (data.size < 16 || (buffer.getShort(0).toInt() and 0xFFFF) != MAGIC) throw ServerFileFormatError.BadMZ3()
        val attributes = buffer.getShort(2).toInt() and 0xFFFF
        val faceCount = buffer.getInt(4).toLong() and 0xFFFFFFFFL
        val vertexCount = buffer.getInt(8).toLong() and 0xFFFFFFFFL
        val skip = buffer.getInt(12).toLong() and 0xFFFFFFFFL
        if (attributes and FACES_BIT == 0 || attributes and VERTICES_BIT == 0) throw ServerFileFormatError.BadMZ3()

        val hasColours = attributes and RGBA_BIT != 0
        val start = 16 + skip
        val needed = start + faceCount * 12 + vertexCount * 12 + (if (hasColours) vertexCount * 4 else 0)
        if (data.size < needed) throw ServerFileFormatError.BadMZ3()

        buffer.position(start.toInt())
        val indices = IntArray((faceCount * 3).toInt())
        buffer.asIntBuffer().get(indices)
        buffer.position((start + faceCount * 12).toInt())
        val vertices = FloatArray((vertexCount * 3).toInt())
        buffer.asFloatBuffer().get(vertices)
        val colours = if (hasColours) {
            val from = (start + faceCount * 12 + vertexCount * 12).toInt()
            data.copyOfRange(from, from + (vertexCount * 4).toInt())
        } else null
        if (indices.any { it < 0 || it >= vertexCount }) throw ServerFileFormatError.BadMZ3()
        return SurfaceMesh(vertices, indices, colours)
    }

    /**
     * Writes the mesh uncompressed. Without [colours] (the default) only faces and vertices are written, and the viewer
     * colours the organ by its structure colour; with them, the per-vertex RGBA too (as iOS `MZ3.write(_:colours:)`,
     * which the textured style needs).
     */
    fun write(mesh: SurfaceMesh, colours: Boolean = false): ByteArray {
        val rgba = if (colours) mesh.colours?.takeIf { it.size == mesh.vertexCount * 4 } else null
        val size = 16 + mesh.indices.size * 4 + mesh.vertices.size * 4 + (rgba?.size ?: 0)
        val buffer = ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN)
        buffer.putShort(MAGIC.toShort())
        buffer.putShort((FACES_BIT or VERTICES_BIT or (if (rgba == null) 0 else RGBA_BIT)).toShort())
        buffer.putInt(mesh.triangleCount)
        buffer.putInt(mesh.vertexCount)
        buffer.putInt(0)
        buffer.asIntBuffer().put(mesh.indices)
        buffer.position(buffer.position() + mesh.indices.size * 4)
        buffer.asFloatBuffer().put(mesh.vertices)
        buffer.position(buffer.position() + mesh.vertices.size * 4)
        rgba?.let { buffer.put(it) }
        return buffer.array()
    }
}

object Gzip {
    fun isGzip(data: ByteArray) = data.size >= 2 && data[0] == 0x1F.toByte() && data[1] == 0x8B.toByte()

    /** Decompresses a gzip file (what Python's gzip module writes). */
    fun decompress(data: ByteArray): ByteArray {
        if (!isGzip(data)) throw ServerFileFormatError.NotGzip()
        return try {
            GZIPInputStream(ByteArrayInputStream(data), 64 * 1024).use { it.readBytes() }
        } catch (e: IOException) {
            throw ServerFileFormatError.NotGzip()
        }
    }
}
