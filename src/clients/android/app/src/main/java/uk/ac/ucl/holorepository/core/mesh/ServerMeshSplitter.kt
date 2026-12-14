package uk.ac.ucl.holorepository.core.mesh

import java.io.File
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.job
import kotlinx.coroutines.withContext

/**
 * Splits the server's combined organ mesh back into one mesh per label, so each organ can be shown, hidden and
 * named on its own. A step-for-step port of the iOS app's `ServerMeshSplitter`
 * (src/clients/ios/HoloRepository/Core/Services/ServerMeshSplitter.swift), itself a port of the Windows client's
 * `SplitByLabel`; keep them in step.
 *
 * The server meshes each label separately and appends the meshes one after another in increasing label order, but
 * records no label per vertex. Each label's mesh only references its own vertices, so the combined mesh falls apart
 * into contiguous vertex blocks. Each block is matched to a label by looking at the label map around its vertices,
 * and the labels are chosen in increasing order along the blocks, which settles close calls such as a cyst inside
 * its kidney. Labels that can't be matched with confidence are left out rather than guessed.
 */
object ServerMeshSplitter {
    private const val SAMPLES_PER_BLOCK = 400

    /** A run of vertices first..last and the triangles that use them. */
    class Block(val first: Int, val last: Int, val triangles: IntArray)

    /** What [split] of two files gives: a mesh per label, and the label map's voxel counts and voxel volume. */
    class Result(val pieces: Map<Int, SurfaceMesh>, val labelCounts: LongArray, val voxelVolume: Double)

    /**
     * Reads the server's mesh and label map and splits the mesh, on [dispatcher] (Default: it's CPU work).
     * [onProgress] gets 0...1. Cancelling the caller stops it between steps. Throws [ServerFileFormatError] or
     * [java.io.IOException] when a file can't be read.
     */
    suspend fun split(
        meshFile: File,
        labelsFile: File,
        onProgress: (Double) -> Unit = {},
        dispatcher: CoroutineDispatcher = Dispatchers.Default,
    ): Result = withContext(dispatcher) {
        val job = coroutineContext.job
        onProgress(0.0)
        val mesh = MZ3.read(meshFile.readBytes())
        job.ensureActive()
        onProgress(0.1)
        val labels = LabelMap.open(labelsFile)
        job.ensureActive()
        onProgress(0.2)
        val counts = labels.labelCounts { fraction -> job.ensureActive(); onProgress(0.2 + 0.3 * fraction) }
        val present = (1 until 256).filter { counts[it] > 0 }
        val pieces = split(mesh, labels, present) { fraction -> job.ensureActive(); onProgress(0.5 + 0.5 * fraction) }
        onProgress(1.0)
        Result(pieces, counts, labels.voxelVolume)
    }

    /**
     * One mesh per label value found in the label map. Labels the mesh has no block for, and labels whose blocks
     * couldn't be matched with confidence, are missing from the result. [presentLabels] are the label values with
     * voxels, in increasing order. [onProgress] gets 0...1 as blocks are matched (and may throw to stop).
     */
    fun split(
        mesh: SurfaceMesh,
        labels: LabelMap,
        presentLabels: List<Int>,
        onProgress: (Double) -> Unit = {},
    ): Map<Int, SurfaceMesh> {
        val blocks = findBlocks(mesh)
        if (blocks.isEmpty() || presentLabels.isEmpty()) return emptyMap()

        val votes = blocks.mapIndexed { i, block ->
            vote(mesh, block, labels, presentLabels).also { onProgress((i + 1).toDouble() / blocks.size) }
        }
        val assigned = assignInOrder(votes, presentLabels.size)
        val unsure = unsureLabels(votes, assigned, presentLabels.size)

        val byLabel = sortedMapOf<Int, MutableList<Block>>()
        blocks.forEachIndexed { i, block ->
            val slot = assigned[i]
            if (slot >= 0 && slot !in unsure) byLabel.getOrPut(presentLabels[slot]) { mutableListOf() } += block
        }
        return byLabel.mapValues { (_, list) -> build(mesh, list) }
    }

    /** The smallest contiguous vertex runs that no triangle crosses: each label's mesh is at least one such run. */
    fun findBlocks(mesh: SurfaceMesh): List<Block> {
        val n = mesh.vertexCount
        if (n == 0) return emptyList()
        val idx = mesh.indices
        val reach = IntArray(n) { it }
        val firstOf = IntArray(mesh.triangleCount)
        for (t in 0 until mesh.triangleCount) {
            val a = idx[t * 3]; val b = idx[t * 3 + 1]; val c = idx[t * 3 + 2]
            val lo = minOf(a, b, c); val hi = maxOf(a, b, c)
            firstOf[t] = lo
            if (hi > reach[lo]) reach[lo] = hi
        }

        val firsts = ArrayList<Int>(); val lasts = ArrayList<Int>()
        val blockOf = IntArray(n)
        var start = 0
        var end = -1
        for (v in 0 until n) {
            end = maxOf(end, reach[v])
            blockOf[v] = firsts.size
            if (end == v) { firsts += start; lasts += v; start = v + 1 }
        }
        // Triangles per block, in triangle order, without boxing millions of indices.
        val counts = IntArray(firsts.size)
        for (t in firstOf.indices) counts[blockOf[firstOf[t]]]++
        val triangles = Array(firsts.size) { IntArray(counts[it]) }
        val filled = IntArray(firsts.size)
        for (t in firstOf.indices) { val b = blockOf[firstOf[t]]; triangles[b][filled[b]++] = t }
        return firsts.indices
            .filter { triangles[it].isNotEmpty() } // stray vertices no triangle uses
            .map { Block(firsts[it], lasts[it], triangles[it]) }
    }

    /**
     * For each present label (by its index in [present]), how many label-map voxels of that label lie around the
     * block's vertices (a 3×3×3 neighbourhood of each sampled vertex).
     */
    private fun vote(mesh: SurfaceMesh, block: Block, labels: LabelMap, present: List<Int>): IntArray {
        val slot = IntArray(256) { -1 }
        present.forEachIndexed { i, label -> if (label < 256) slot[label] = i }

        val votes = IntArray(present.size)
        val count = block.last - block.first + 1
        val stride = maxOf(1, count / SAMPLES_PER_BLOCK)
        val p = mesh.vertices
        var v = block.first
        while (v <= block.last) {
            val c = labels.voxelNearest(p[v * 3], p[v * 3 + 1], p[v * 3 + 2])
            for (z in c[2] - 1..c[2] + 1) for (y in c[1] - 1..c[1] + 1) for (x in c[0] - 1..c[0] + 1) {
                val label = labels.label(x, y, z)
                if (label in 1..255 && slot[label] >= 0) votes[slot[label]]++
            }
            v += stride
        }
        return votes
    }

    /**
     * Gives each block a label index so that indices never decrease along the blocks (the server's order), choosing
     * the assignment with the most votes in total. -1 for a block with no votes at all.
     */
    fun assignInOrder(votes: List<IntArray>, labelCount: Int): IntArray {
        val n = votes.size
        if (n == 0 || labelCount <= 0) return IntArray(0)
        val best = Array(n) { IntArray(labelCount) }
        val from = Array(n) { IntArray(labelCount) }
        for (l in 0 until labelCount) best[0][l] = votes[0][l]
        for (i in 1 until n) {
            var runMax = Int.MIN_VALUE
            var runArg = 0
            for (l in 0 until labelCount) {
                if (best[i - 1][l] > runMax) { runMax = best[i - 1][l]; runArg = l }
                best[i][l] = runMax + votes[i][l]
                from[i][l] = runArg
            }
        }

        val result = IntArray(n)
        var label = 0
        for (l in 1 until maxOf(1, labelCount)) if (best[n - 1][l] > best[n - 1][label]) label = l
        for (i in n - 1 downTo 0) {
            result[i] = label
            if (i > 0) label = from[i][label]
        }
        // A block with no votes keeps its place in the order but isn't trusted on its own.
        for (i in 0 until n) if (votes[i].all { it == 0 }) result[i] = -1
        return result
    }

    /**
     * Label indices whose blocks can't be trusted: a label that got no block although some block given another label
     * has at least a quarter as many votes for it. Both labels are returned (the block may be either).
     */
    fun unsureLabels(votes: List<IntArray>, assigned: IntArray, labelCount: Int): Set<Int> {
        val hasBlock = BooleanArray(labelCount)
        for (a in assigned) if (a >= 0) hasBlock[a] = true
        val unsure = sortedSetOf<Int>()
        assigned.forEachIndexed { i, a ->
            if (a < 0) return@forEachIndexed
            for (l in 0 until labelCount) {
                if (!hasBlock[l] && votes[i][l] != 0 && votes[i][l] * 4 >= votes[i][a]) { unsure += a; unsure += l }
            }
        }
        return unsure
    }

    private fun build(mesh: SurfaceMesh, blocks: List<Block>): SurfaceMesh {
        val vertexCount = blocks.sumOf { it.last - it.first + 1 }
        val vertices = FloatArray(vertexCount * 3)
        val indices = IntArray(blocks.sumOf { it.triangles.size } * 3)
        val source = mesh.colours
        val colours = source?.let { ByteArray(vertexCount * 4) }
        var vAt = 0
        var iAt = 0
        for (block in blocks) {
            val shift = vAt - block.first
            val runLength = block.last - block.first + 1
            System.arraycopy(mesh.vertices, block.first * 3, vertices, vAt * 3, runLength * 3)
            if (source != null && colours != null) System.arraycopy(source, block.first * 4, colours, vAt * 4, runLength * 4)
            for (t in block.triangles) for (k in 0..2) indices[iAt++] = mesh.indices[t * 3 + k] + shift
            vAt += runLength
        }
        return SurfaceMesh(vertices, indices, colours)
    }
}
