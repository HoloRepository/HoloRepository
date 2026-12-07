using HoloRepository.Core.Imaging;

namespace HoloRepository.Core.Segmentation;

/// <summary>
/// Splits the server's combined organ mesh back into one mesh per label, so each structure can be shown, hidden and
/// coloured on its own without meshing the label map again on this computer.
/// <para>
/// The server meshes each label separately and appends the meshes one after another in increasing label order, but
/// records no label per vertex. Each label's mesh only references its own vertices, so the combined mesh falls apart
/// into contiguous vertex blocks. Each block is matched to a label by looking at the label map around its vertices,
/// and the labels are chosen in increasing order along the blocks, which settles close calls such as a cyst inside
/// its kidney.
/// </para>
/// <para>
/// The order can force a block under a label that is not its own (for example when a label's mesh is missing or out of
/// order): then a label ends up with no block while another label's block looks largely like it. Such labels are left
/// out of the result, so their surfaces are built from the label map instead of being shown and hidden with another
/// organ.
/// </para>
/// </summary>
public static class ServerMeshSplitter
{
    private const int SamplesPerBlock = 400;

    /// <summary>
    /// One mesh per label found in <paramref name="labels"/>. <paramref name="mesh"/> must be in the volume's
    /// millimetre space (as the label map). Labels the mesh has no block for, and labels whose blocks could not be
    /// matched with confidence, are missing from the result.
    /// </summary>
    public static Dictionary<byte, SurfaceMesh> SplitByLabel(SurfaceMesh mesh, Volume volume, byte[] labels)
    {
        var blocks = FindBlocks(mesh);
        var present = PresentLabels(labels);
        if (blocks.Count == 0 || present.Length == 0) return new Dictionary<byte, SurfaceMesh>();

        var votes = blocks.Select(b => Vote(mesh, b, volume, labels, present)).ToList();
        var assigned = AssignInOrder(votes, present.Length);
        var unsure = UnsureLabels(votes, assigned, present.Length);

        var byLabel = new Dictionary<byte, List<Block>>();
        for (int i = 0; i < blocks.Count; i++)
        {
            if (assigned[i] < 0 || unsure.Contains(assigned[i])) continue;
            byte label = present[assigned[i]];
            if (!byLabel.TryGetValue(label, out var list)) byLabel[label] = list = new List<Block>();
            list.Add(blocks[i]);
        }
        return byLabel.ToDictionary(kv => kv.Key, kv => Build(mesh, kv.Value));
    }

    /// <summary>
    /// One mesh per label from the server's own table of where each label's surface sits (<see cref="ApiMeshPart"/>),
    /// so nothing is guessed. Null when the table does not fit the mesh (another job's table, or a mesh whose faces
    /// cross from one label's vertices into another's): then <see cref="SplitByLabel"/> is used instead.
    /// </summary>
    public static Dictionary<byte, SurfaceMesh>? SplitByParts(SurfaceMesh mesh, IReadOnlyList<ApiMeshPart> parts)
    {
        if (parts.Count == 0) return null;
        long vertices = 0, faces = 0;
        var byLabel = new Dictionary<byte, List<Block>>();
        foreach (var part in parts)
        {
            if (part.Label is < 1 or > 255 || part.VertexCount <= 0 || part.FaceCount <= 0 || part.FirstVertex < 0 || part.FirstFace < 0
                || (long)part.FirstVertex + part.VertexCount > mesh.VertexCount || (long)part.FirstFace + part.FaceCount > mesh.TriangleCount)
                return null;
            vertices += part.VertexCount;
            faces += part.FaceCount;
            var block = new Block(part.FirstVertex, part.FirstVertex + part.VertexCount - 1);
            for (int t = part.FirstFace; t < part.FirstFace + part.FaceCount; t++)
            {
                for (int k = 0; k < 3; k++)
                {
                    int v = mesh.Indices[t * 3 + k];
                    if (v < block.First || v > block.Last) return null;
                }
                block.Triangles.Add(t);
            }
            byte label = (byte)part.Label;
            if (!byLabel.TryGetValue(label, out var list)) byLabel[label] = list = new List<Block>();
            list.Add(block);
        }
        if (vertices != mesh.VertexCount || faces != mesh.TriangleCount) return null;
        return byLabel.ToDictionary(kv => kv.Key, kv => Build(mesh, kv.Value));
    }

    /// <summary>A run of vertices [First, Last] and the triangles that use them.</summary>
    internal sealed record Block(int First, int Last)
    {
        public List<int> Triangles { get; } = new();
    }

    /// <summary>
    /// Splits the vertex list into the smallest contiguous runs that no triangle crosses: each label's mesh is at least
    /// one such run (a label with several separate pieces gives several).
    /// </summary>
    internal static List<Block> FindBlocks(SurfaceMesh mesh)
    {
        int n = mesh.VertexCount;
        var reach = new int[n];
        for (int v = 0; v < n; v++) reach[v] = v;
        var indices = mesh.Indices;
        var firstOf = new int[mesh.TriangleCount];
        for (int t = 0; t < mesh.TriangleCount; t++)
        {
            int a = indices[t * 3], b = indices[t * 3 + 1], c = indices[t * 3 + 2];
            int lo = Math.Min(a, Math.Min(b, c)), hi = Math.Max(a, Math.Max(b, c));
            firstOf[t] = lo;
            if (hi > reach[lo]) reach[lo] = hi;
        }

        var blocks = new List<Block>();
        var blockOf = new int[n];
        int start = 0, end = -1;
        for (int v = 0; v < n; v++)
        {
            end = Math.Max(end, reach[v]);
            blockOf[v] = blocks.Count;
            if (end == v)
            {
                blocks.Add(new Block(start, v));
                start = v + 1;
            }
        }
        for (int t = 0; t < firstOf.Length; t++) blocks[blockOf[firstOf[t]]].Triangles.Add(t);
        blocks.RemoveAll(b => b.Triangles.Count == 0); // stray vertices no triangle uses
        return blocks;
    }

    private static byte[] PresentLabels(byte[] labels)
    {
        var seen = new bool[256];
        foreach (byte l in labels) seen[l] = true;
        return Enumerable.Range(1, 255).Where(l => seen[l]).Select(l => (byte)l).ToArray();
    }

    /// <summary>For each present label (by its index in <paramref name="present"/>), how many label-map voxels of
    /// that label lie around the block's vertices (a 3×3×3 neighbourhood of each sampled vertex).</summary>
    private static int[] Vote(SurfaceMesh mesh, Block block, Volume volume, byte[] labels, byte[] present)
    {
        var slot = new int[256];
        Array.Fill(slot, -1);
        for (int i = 0; i < present.Length; i++) slot[present[i]] = i;

        var votes = new int[present.Length];
        int count = block.Last - block.First + 1;
        int stride = Math.Max(1, count / SamplesPerBlock);
        for (int v = block.First; v <= block.Last; v += stride)
        {
            var p = mesh.Vertex(v);
            int cx = (int)Math.Floor(p.X / volume.Spacing.X), cy = (int)Math.Floor(p.Y / volume.Spacing.Y), cz = (int)Math.Floor(p.Z / volume.Spacing.Z);
            for (int z = cz - 1; z <= cz + 1; z++)
            for (int y = cy - 1; y <= cy + 1; y++)
            for (int x = cx - 1; x <= cx + 1; x++)
            {
                if (x < 0 || y < 0 || z < 0 || x >= volume.Width || y >= volume.Height || z >= volume.Depth) continue;
                int s = slot[labels[volume.IndexOf(x, y, z)]];
                if (s >= 0) votes[s]++;
            }
        }
        return votes;
    }

    /// <summary>
    /// Gives each block a label index so that indices never decrease along the blocks (the server's order), choosing
    /// the assignment with the most votes in total. Returns -1 for a block with no votes for any label it could take.
    /// </summary>
    internal static int[] AssignInOrder(IReadOnlyList<int[]> votes, int labelCount)
    {
        int n = votes.Count;
        // best[i, l]: most votes for blocks 0..i with block i given label l; from[i, l]: label of block i-1 then.
        var best = new long[n, labelCount];
        var from = new int[n, labelCount];
        for (int l = 0; l < labelCount; l++) best[0, l] = votes[0][l];
        for (int i = 1; i < n; i++)
        {
            long runMax = long.MinValue;
            int runArg = 0;
            for (int l = 0; l < labelCount; l++)
            {
                if (best[i - 1, l] > runMax) { runMax = best[i - 1, l]; runArg = l; }
                best[i, l] = runMax + votes[i][l];
                from[i, l] = runArg;
            }
        }

        var result = new int[n];
        int label = 0;
        for (int l = 1; l < labelCount; l++) if (best[n - 1, l] > best[n - 1, label]) label = l;
        for (int i = n - 1; i >= 0; i--)
        {
            result[i] = label;
            if (i > 0) label = from[i, label];
        }
        // A block with no votes at all keeps its place in the order but is not trusted on its own: leave it out.
        for (int i = 0; i < n; i++) if (HasNoVotes(votes[i])) result[i] = -1;
        return result;
    }

    private static bool HasNoVotes(int[] votes) => Array.TrueForAll(votes, v => v == 0);

    /// <summary>
    /// Label indices whose blocks cannot be trusted: a label that received no block although some block given another
    /// label has at least a quarter as many votes for it. Both labels are returned (the block may be either of them).
    /// </summary>
    internal static HashSet<int> UnsureLabels(IReadOnlyList<int[]> votes, int[] assigned, int labelCount)
    {
        var hasBlock = new bool[labelCount];
        foreach (int a in assigned) if (a >= 0) hasBlock[a] = true;
        var unsure = new HashSet<int>();
        for (int i = 0; i < assigned.Length; i++)
        {
            int a = assigned[i];
            if (a < 0) continue;
            for (int l = 0; l < labelCount; l++)
            {
                if (hasBlock[l] || votes[i][l] == 0 || votes[i][l] * 4L < votes[i][a]) continue;
                unsure.Add(a);
                unsure.Add(l);
            }
        }
        return unsure;
    }

    private static SurfaceMesh Build(SurfaceMesh mesh, List<Block> blocks)
    {
        int vertexCount = blocks.Sum(b => b.Last - b.First + 1);
        var vertices = new float[vertexCount * 3];
        var colours = mesh.Colours is null ? null : new byte[vertexCount * 4];
        var indices = new int[blocks.Sum(b => b.Triangles.Count) * 3];
        int vOut = 0, iOut = 0;
        foreach (var b in blocks)
        {
            int length = b.Last - b.First + 1;
            Array.Copy(mesh.Vertices, b.First * 3, vertices, vOut * 3, length * 3);
            if (colours is not null) Array.Copy(mesh.Colours!, b.First * 4, colours, vOut * 4, length * 4);
            int shift = vOut - b.First;
            foreach (int t in b.Triangles)
            {
                indices[iOut++] = mesh.Indices[t * 3] + shift;
                indices[iOut++] = mesh.Indices[t * 3 + 1] + shift;
                indices[iOut++] = mesh.Indices[t * 3 + 2] + shift;
            }
            vOut += length;
        }
        return new SurfaceMesh(vertices, indices, colours);
    }
}
