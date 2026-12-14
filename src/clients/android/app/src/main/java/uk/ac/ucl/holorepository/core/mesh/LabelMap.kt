package uk.ac.ucl.holorepository.core.mesh

import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * A NIfTI-1 label map (the server's `nifti_segmented` file), as iOS `LabelMap`
 * (src/clients/ios/HoloRepository/Core/Services/ServerMeshSplitter.swift); keep the two in step.
 *
 * The voxels are read through a memory map, so a large scan isn't held on the Java heap (iOS maps the file too).
 * The server writes label maps uncompressed; a gzipped one is first streamed into a temporary uncompressed file.
 * Only what the splitter needs is kept: the size, the voxel → RAS mm affine and the voxel values.
 */
class LabelMap private constructor(
    private val data: ByteBuffer,
    val nx: Int,
    val ny: Int,
    val nz: Int,
    private val datatype: Int,
    private val voxelOffset: Int,
    /** Voxel index → RAS mm, as a 3×4 matrix (rows). */
    val affine: Array<DoubleArray>,
) {
    private val rasToVoxel: Array<DoubleArray> =
        invert(affine) ?: throw ServerFileFormatError.BadNIfTI("singular orientation")

    /** Volume of one voxel in mm³. */
    val voxelVolume: Double
        get() {
            val m = affine
            return abs(
                m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) -
                    m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) +
                    m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
            )
        }

    /**
     * Voxel count per label value 0...255 (higher values are ignored: the server's labels go up to 132).
     * [onSlice] gets 0...1 after each z slice (and may throw to stop).
     */
    fun labelCounts(onSlice: (Double) -> Unit = {}): LongArray {
        val counts = LongArray(256)
        val perSlice = nx.toLong() * ny
        var i = 0L
        for (z in 0 until nz) {
            val end = i + perSlice
            if (datatype == 2) {
                while (i < end) { counts[data.get((voxelOffset + i).toInt()).toInt() and 0xFF]++; i++ }
            } else {
                while (i < end) { val v = value(i); if (v in 0..255) counts[v]++; i++ }
            }
            onSlice((z + 1).toDouble() / nz)
        }
        return counts
    }

    /** The voxel index nearest to a RAS point (may be outside the volume), as x, y, z. */
    fun voxelNearest(x: Float, y: Float, z: Float): IntArray {
        val m = rasToVoxel
        fun axis(r: Int) = (m[r][0] * x + m[r][1] * y + m[r][2] * z + m[r][3]).roundHalfAway()
        return intArrayOf(axis(0), axis(1), axis(2))
    }

    /** The label value at a voxel; 0 (background) outside the volume. */
    fun label(x: Int, y: Int, z: Int): Int {
        if (x < 0 || y < 0 || z < 0 || x >= nx || y >= ny || z >= nz) return 0
        return value(x + nx.toLong() * (y + ny.toLong() * z))
    }

    private fun value(i: Long): Int {
        val at = voxelOffset + i * bytesPerVoxel(datatype)!!
        val index = at.toInt()
        return when (datatype) {
            2 -> data.get(index).toInt() and 0xFF
            256 -> data.get(index).toInt()
            4 -> data.getShort(index).toInt()
            512 -> data.getShort(index).toInt() and 0xFFFF
            8 -> data.getInt(index)
            // UInt32 values above Int.MAX are never labels; they read as negative and count as nothing.
            768 -> data.getInt(index)
            else -> 0
        }
    }

    companion object {
        private const val HEADER = 348
        private const val MIN_OFFSET = 352

        /**
         * Opens a label map file: mapped when uncompressed; when gzipped, streamed into a temporary file in
         * [tempDir], which is mapped and then deleted (the map stays valid).
         */
        fun open(file: File, tempDir: File = file.absoluteFile.parentFile ?: File(".")): LabelMap {
            val isGzip = file.inputStream().use { val b = ByteArray(2); it.read(b) == 2 && Gzip.isGzip(b) }
            if (!isGzip) return map(file)
            val temp = File.createTempFile(".labels", ".nii", tempDir)
            try {
                file.inputStream().use { input ->
                    try {
                        Gzip.maybeDecompressing(input).use { unzipped -> temp.outputStream().use { unzipped.copyTo(it, 64 * 1024) } }
                    } catch (e: java.io.IOException) {
                        throw ServerFileFormatError.NotGzip()
                    }
                }
                return map(temp)
            } finally {
                temp.delete()
            }
        }

        /** Reads a label map held in memory (gzipped or not); used by tests and small files. */
        fun read(bytes: ByteArray): LabelMap =
            parse(ByteBuffer.wrap(if (Gzip.isGzip(bytes)) Gzip.decompress(bytes) else bytes))

        private fun map(file: File): LabelMap = RandomAccessFile(file, "r").use { raf ->
            if (raf.length() > Int.MAX_VALUE) throw ServerFileFormatError.BadNIfTI("file too large")
            parse(raf.channel.map(FileChannel.MapMode.READ_ONLY, 0, raf.length()))
        }

        private fun parse(buffer: ByteBuffer): LabelMap {
            val data = buffer.order(ByteOrder.LITTLE_ENDIAN)
            val size = data.limit()
            if (size < MIN_OFFSET) throw ServerFileFormatError.BadNIfTI("file too short")
            if (data.getInt(0) != HEADER) throw ServerFileFormatError.BadNIfTI("not a little-endian NIfTI-1 file")
            fun i16(at: Int) = data.getShort(at).toInt()
            fun f32(at: Int) = data.getFloat(at).toDouble()

            val dims = IntArray(4) { i16(40 + 2 * it) }
            if (dims[0] < 3 || dims[1] <= 0 || dims[2] <= 0 || dims[3] <= 0) throw ServerFileFormatError.BadNIfTI("bad dimensions")
            val (nx, ny, nz) = Triple(dims[1], dims[2], dims[3])
            val datatype = i16(70)
            val bytes = bytesPerVoxel(datatype) ?: throw ServerFileFormatError.BadNIfTI("unsupported data type $datatype")
            val voxelOffset = max(MIN_OFFSET, f32(108).toInt())
            if (size < voxelOffset + nx.toLong() * ny * nz * bytes) throw ServerFileFormatError.BadNIfTI("file too short")

            val pixdim = DoubleArray(4) { f32(76 + 4 * it) }
            val affine: Array<DoubleArray> = if (i16(254) > 0) { // sform
                Array(3) { row -> DoubleArray(4) { f32(280 + 16 * row + 4 * it) } }
            } else if (i16(252) > 0) { // qform
                val b = f32(256); val c = f32(260); val d = f32(264)
                val a = sqrt(max(0.0, 1 - (b * b + c * c + d * d)))
                val r = arrayOf(
                    doubleArrayOf(a * a + b * b - c * c - d * d, 2 * (b * c - a * d), 2 * (b * d + a * c)),
                    doubleArrayOf(2 * (b * c + a * d), a * a + c * c - b * b - d * d, 2 * (c * d - a * b)),
                    doubleArrayOf(2 * (b * d - a * c), 2 * (c * d + a * b), a * a + d * d - c * c - b * b),
                )
                val scale = doubleArrayOf(pixdim[1], pixdim[2], (if (pixdim[0] < 0) -1 else 1) * pixdim[3])
                val origin = doubleArrayOf(f32(268), f32(272), f32(276))
                Array(3) { row -> DoubleArray(4) { if (it < 3) r[row][it] * scale[it] else origin[row] } }
            } else {
                arrayOf(
                    doubleArrayOf(pixdim[1], 0.0, 0.0, 0.0),
                    doubleArrayOf(0.0, pixdim[2], 0.0, 0.0),
                    doubleArrayOf(0.0, 0.0, pixdim[3], 0.0),
                )
            }
            return LabelMap(data, nx, ny, nz, datatype, voxelOffset, affine)
        }

        private fun bytesPerVoxel(datatype: Int): Int? = when (datatype) {
            2, 256 -> 1
            4, 512 -> 2
            8, 768 -> 4
            else -> null
        }

        /** Inverse of a 3×4 affine (rotation/scale + translation), or null when singular. */
        internal fun invert(m: Array<DoubleArray>): Array<DoubleArray>? {
            val a = m[0][0]; val b = m[0][1]; val c = m[0][2]
            val d = m[1][0]; val e = m[1][1]; val f = m[1][2]
            val g = m[2][0]; val h = m[2][1]; val k = m[2][2]
            val det = a * (e * k - f * h) - b * (d * k - f * g) + c * (d * h - e * g)
            if (abs(det) <= 1e-12) return null
            val r = arrayOf(
                doubleArrayOf((e * k - f * h) / det, (c * h - b * k) / det, (b * f - c * e) / det),
                doubleArrayOf((f * g - d * k) / det, (a * k - c * g) / det, (c * d - a * f) / det),
                doubleArrayOf((d * h - e * g) / det, (b * g - a * h) / det, (a * e - b * d) / det),
            )
            val t = doubleArrayOf(m[0][3], m[1][3], m[2][3])
            return Array(3) { row ->
                doubleArrayOf(r[row][0], r[row][1], r[row][2], -(r[row][0] * t[0] + r[row][1] * t[1] + r[row][2] * t[2]))
            }
        }

        /** Swift's `rounded()`: halves round away from zero (Kotlin's `roundToInt` rounds them up). */
        private fun Double.roundHalfAway(): Int = if (this < 0) -((-this).roundToInt()) else roundToInt()
    }
}
