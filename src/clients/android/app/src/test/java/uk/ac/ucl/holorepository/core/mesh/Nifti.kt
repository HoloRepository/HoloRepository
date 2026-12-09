package uk.ac.ucl.holorepository.core.mesh

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Test label maps, built in code (iOS has no NIfTI fixtures). */
internal object Nifti {
    /** Builds a NIfTI-1 file: [values] in x-fastest order, written as [datatype]. */
    fun nifti(
        nx: Int, ny: Int, nz: Int, values: IntArray, datatype: Int = 2,
        pixdim: DoubleArray = doubleArrayOf(1.0, 1.0, 1.0, 1.0),
        sform: Array<DoubleArray>? = null,
        quatern: DoubleArray? = null, // b, c, d, then offsets x, y, z
        voxOffset: Int = 352,
    ): ByteArray {
        val bytes = mapOf(2 to 1, 256 to 1, 4 to 2, 512 to 2, 8 to 4, 768 to 4)[datatype]!!
        val buffer = ByteBuffer.allocate(voxOffset + values.size * bytes).order(ByteOrder.LITTLE_ENDIAN)
        buffer.putInt(0, 348)
        listOf(3, nx, ny, nz).forEachIndexed { i, v -> buffer.putShort(40 + 2 * i, v.toShort()) }
        buffer.putShort(70, datatype.toShort())
        pixdim.forEachIndexed { i, v -> buffer.putFloat(76 + 4 * i, v.toFloat()) }
        buffer.putFloat(108, voxOffset.toFloat())
        if (quatern != null) {
            buffer.putShort(252, 1)
            quatern.forEachIndexed { i, v -> buffer.putFloat(256 + 4 * i, v.toFloat()) }
        }
        if (sform != null) {
            buffer.putShort(254, 1)
            sform.forEachIndexed { row, r -> r.forEachIndexed { i, v -> buffer.putFloat(280 + 16 * row + 4 * i, v.toFloat()) } }
        }
        values.forEachIndexed { i, v ->
            val at = voxOffset + i * bytes
            when (bytes) {
                1 -> buffer.put(at, v.toByte())
                2 -> buffer.putShort(at, v.toShort())
                else -> buffer.putInt(at, v)
            }
        }
        return buffer.array()
    }

}
