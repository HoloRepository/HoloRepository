using HoloRepository.Core.Imaging;

namespace HoloRepository.Core.Segmentation;

/// <summary>
/// The server's tissues (src/server/src/holo/processing/texturing.py). A record's label table names each structure's
/// tissue, which gives its colour and its group in the organ list. The textured 3D view reads each vertex's green channel
/// as an index into this list (NiiVue/holo-niivue.js), so a surface this app builds itself must carry its tissue there
/// too, or it is drawn as another tissue.
/// </summary>
public static class ServerTissues
{
    /// <summary>The tissue of anything without one of its own, and of values this app doesn't know.</summary>
    public const string Other = "other";

    /// <summary>Tissue names and flat colours, in the order of the server's Tissue enum (the index the shader uses).</summary>
    public static readonly IReadOnlyList<(string Name, Rgba Colour)> All =
    [
        ("liver", new Rgba(150, 60, 50, 1)),
        ("spleen", new Rgba(130, 50, 70, 1)),
        ("kidney", new Rgba(170, 80, 70, 1)),
        ("pancreas", new Rgba(225, 185, 140, 1)),
        ("adrenal", new Rgba(215, 170, 80, 1)),
        ("thyroid", new Rgba(160, 80, 65, 1)),
        ("prostate", new Rgba(205, 160, 140, 1)),
        ("gallbladder", new Rgba(95, 125, 65, 1)),
        ("heart", new Rgba(140, 50, 45, 1)),
        ("muscle", new Rgba(180, 70, 70, 1)),
        ("bone", new Rgba(230, 220, 195, 1)),
        ("lung", new Rgba(225, 150, 160, 1)),
        ("gut", new Rgba(210, 150, 130, 1)),
        ("bladder", new Rgba(225, 195, 185, 1)),
        ("artery", new Rgba(185, 60, 58, 1)),
        ("vein", new Rgba(80, 72, 135, 1)),
        ("nerve", new Rgba(235, 220, 175, 1)),
        ("brain", new Rgba(215, 180, 175, 1)),
        (Other, new Rgba(200, 170, 150, 1)),
    ];

    /// <summary>A tissue's index in <see cref="All"/>; that of "other" for one this app doesn't know.</summary>
    public static int IndexOf(string tissue)
    {
        for (int i = 0; i < All.Count; i++)
            if (All[i].Name == tissue) return i;
        return All.Count - 1;
    }

    /// <summary>The server's flat colour for a tissue.</summary>
    public static Rgba ColourOf(string tissue) => All[IndexOf(tissue)].Colour;

    /// <summary>
    /// The tissue a textured surface of the server's carries, or null when it carries none: results from before the label
    /// table named tissues still have it here.
    /// </summary>
    public static string? Of(SurfaceMesh? mesh) =>
        mesh is { VertexCount: > 0, Colours: { } colours } && colours[1] < All.Count ? All[colours[1]].Name : null;

    /// <summary>
    /// <paramref name="mesh"/> with the textured style's per-vertex data: full light in red, the tissue's index in green.
    /// </summary>
    public static SurfaceMesh WithTissue(SurfaceMesh mesh, string tissue)
    {
        byte index = (byte)IndexOf(tissue);
        var colours = new byte[mesh.VertexCount * 4];
        for (int i = 0; i < mesh.VertexCount; i++)
        {
            colours[i * 4] = 255;
            colours[i * 4 + 1] = index;
            colours[i * 4 + 3] = 255;
        }
        return new SurfaceMesh(mesh.Vertices, mesh.Indices, colours);
    }
}
