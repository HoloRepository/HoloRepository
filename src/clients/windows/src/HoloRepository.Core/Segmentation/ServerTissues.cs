using HoloRepository.Core.Imaging;

namespace HoloRepository.Core.Segmentation;

/// <summary>
/// The server's tissue looks (src/server/src/holo/processing/texturing.py), for surfaces this app builds itself when the
/// server sent none it could match to a label. The textured 3D view reads each vertex's green channel as an index into
/// this list (NiiVue/holo-niivue.js), so such a surface must carry its tissue there too, or it is drawn as another tissue.
/// </summary>
public static class ServerTissues
{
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
        ("other", new Rgba(200, 170, 150, 1)),
    ];

    private static readonly string[] Bones =
        ["bone", "vertebrae", "rib", "humerus", "scapula", "clavicula", "femur", "hip", "sacrum", "skull", "sternum", "cartilage",
            "hyoid", "zygomatic", "styloid", "hard palate"];

    // Name words → tissue, checked in order, as the server's KEYWORDS.
    private static readonly (string[] Words, string Tissue)[] Keywords =
    [
        (["tumor", "cyst", "mass", "lesion", "cancer"], "other"),
        (["artery", "arteries", "aorta", "trunk"], "artery"),
        (["vein", "vena", "venous", "vessel"], "vein"),
        (["liver", "hepatic"], "liver"),
        (["kidney"], "kidney"),
        (["spleen"], "spleen"),
        (Bones, "bone"),
        (["heart", "atrium", "left ventricle", "right ventricle", "myocardium"], "heart"),
        (["gluteus", "autochthon", "iliopsoas", "soft palate"], "muscle"),
        (["lung"], "lung"),
        (["gallbladder"], "gallbladder"),
        (["bladder"], "bladder"),
        (["stomach", "duodenum", "bowel", "colon", "esophagus", "rectum"], "gut"),
        (["pancreas"], "pancreas"),
        (["adrenal"], "adrenal"),
        (["thyroid", "gland"], "thyroid"),
        (["prostate"], "prostate"),
        (["brain", "cerebellum", "caudate", "lentiform", "insular", "internal capsule", "sulcus", "frontal lobe", "parietal lobe",
            "occipital lobe", "temporal lobe", "thalamus", "subarachnoid", "septum pellucidum"], "brain"),
        (["spinal cord", "nerve"], "nerve"),
    ];

    /// <summary>The index of a label name's tissue in <see cref="All"/>; "other" when no word matches.</summary>
    public static int IndexOf(string name)
    {
        string n = name.ToLowerInvariant();
        foreach (var (words, tissue) in Keywords)
            if (words.Any(w => n.Contains(w, StringComparison.Ordinal)))
                return Find(tissue);
        return Find("other");
    }

    /// <summary>The server's flat colour for a label name's tissue.</summary>
    public static Rgba ColourOf(string name) => All[IndexOf(name)].Colour;

    /// <summary>
    /// <paramref name="mesh"/> with the textured style's per-vertex data: full light in red, the tissue's index in green.
    /// </summary>
    public static SurfaceMesh WithTissue(SurfaceMesh mesh, string name)
    {
        byte tissue = (byte)IndexOf(name);
        var colours = new byte[mesh.VertexCount * 4];
        for (int i = 0; i < mesh.VertexCount; i++)
        {
            colours[i * 4] = 255;
            colours[i * 4 + 1] = tissue;
            colours[i * 4 + 3] = 255;
        }
        return new SurfaceMesh(mesh.Vertices, mesh.Indices, colours);
    }

    private static int Find(string tissue)
    {
        for (int i = 0; i < All.Count; i++)
            if (All[i].Name == tissue) return i;
        throw new InvalidOperationException($"Unknown tissue {tissue}.");
    }
}
