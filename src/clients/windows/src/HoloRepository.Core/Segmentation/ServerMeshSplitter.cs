using HoloRepository.Core.Imaging;

namespace HoloRepository.Core.Segmentation;

/// <summary>
/// Splits the server's combined organ mesh back into one mesh per label, so each structure can be shown, hidden and
/// coloured on its own without meshing the label map again on this computer. The record's <c>mesh_parts</c> file says
/// where each label's surface sits.
/// </summary>
public static class ServerMeshSplitter
{
    /// <summary>
    /// One mesh per label from the server's table of where each label's surface sits (<see cref="ApiMeshPart"/>). Null when
    /// the table does not fit the mesh (another job's table, or faces that cross from one label's vertices into another's).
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
    private sealed record Block(int First, int Last)
    {
        public List<int> Triangles { get; } = new();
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
