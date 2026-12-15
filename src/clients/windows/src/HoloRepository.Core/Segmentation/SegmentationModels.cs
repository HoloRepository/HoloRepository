using HoloRepository.Core.Imaging;

namespace HoloRepository.Core.Segmentation;

/// <summary>
/// A segmentation model offered by the HoloRepository server (`SegmentationModel` in the API contract),
/// with wording suitable for clinicians.
/// </summary>
public sealed record SegmentationModelInfo(string Id, string DisplayName, string Description)
{
    public static SegmentationModelInfo WholeBodyCt { get; } =
        new("nv-segment-ct", "Organs and structures (CT)", "Outlines the major organs, bones and vessels on a CT scan.");

    public static IReadOnlyList<SegmentationModelInfo> All { get; } = [WholeBodyCt];

    public static SegmentationModelInfo FromId(string id) =>
        All.FirstOrDefault(m => m.Id == id) ?? new SegmentationModelInfo(id, id, string.Empty);
}

/// <summary>
/// An optional add-on the server runs after the model (`SegmentationAddon` in the API contract) to add detail to
/// a part of the body. The server skips it when that part is not in the scan.
/// </summary>
public sealed record SegmentationAddonInfo(string Id, string DisplayName, string Description)
{
    public static SegmentationAddonInfo Kidney { get; } =
        new("kidney", "Kidney cysts", "Adds cysts in the kidneys. Skipped when the scan shows no kidneys.");

    public static SegmentationAddonInfo Liver { get; } =
        new("liver", "Liver vessels", "Adds the blood vessels inside the liver. Skipped when the scan shows no liver.");

    public static SegmentationAddonInfo HeartChambers { get; } =
        new("heart_chambers", "Heart chambers", $"Splits the heart into its chambers and muscle, and adds the pulmonary artery. {Licensed}");

    public static SegmentationAddonInfo CoronaryArteries { get; } =
        new("coronary_arteries", "Coronary arteries", $"Adds the arteries that supply the heart. {Licensed}");

    public static SegmentationAddonInfo LungVessels { get; } =
        new("lung_vessels", "Lung vessels", "Adds the arteries and veins inside the lungs. Skipped when the scan shows no lungs.");

    public static SegmentationAddonInfo NeckVessels { get; } =
        new("neck_vessels", "Neck vessels", "Adds the internal carotid arteries and internal jugular veins. Skipped when the scan shows no neck.");

    public static SegmentationAddonInfo AbdominalArteries { get; } =
        new("abdominal_arteries", "Abdominal arteries", $"Adds the celiac trunk and the superior mesenteric and renal arteries. {Licensed}");

    public static SegmentationAddonInfo VenousSinuses { get; } =
        new("venous_sinuses", "Venous sinuses", $"Adds the large veins around the brain. {Licensed}");

    /// <summary>The heart and blood vessel add-ons, offered together as the server's viewer does (its "Circulatory system add-ons").</summary>
    public static IReadOnlyList<SegmentationAddonInfo> HeartAndVessels { get; } =
        [HeartChambers, CoronaryArteries, LungVessels, NeckVessels, AbdominalArteries, Liver, VenousSinuses];

    public static SegmentationAddonInfo BrainRegions { get; } =
        new("brain_regions", "Brain regions", $"Splits the brain into its lobes and deeper regions. {Licensed}");

    public static SegmentationAddonInfo Larynx { get; } =
        new("larynx", "Larynx and cartilages", "Adds the thyroid and cricoid cartilages, hyoid, cheekbone arches and styloid processes. Skipped when the scan shows no neck.");

    public static SegmentationAddonInfo AirwayWall { get; } =
        new("airway_wall", "Airway wall", "Adds the walls of the airways inside the lungs. Skipped when the scan shows no lungs.");

    public static SegmentationAddonInfo HeadGlands { get; } =
        new("head_glands", "Eyes, glands and head cavities", "Adds the eyes, optic nerves, salivary glands, throat, nose, ear canals and palate. Skipped when the scan shows no skull.");

    /// <summary>The add-ons for everything else, together as in the server's viewer (its "Other structure add-ons").</summary>
    public static IReadOnlyList<SegmentationAddonInfo> OtherStructures { get; } = [BrainRegions, Larynx, AirwayWall, HeadGlands];

    public static IReadOnlyList<SegmentationAddonInfo> All { get; } = [Kidney, .. HeartAndVessels, .. OtherStructures];

    // The server runs these only with its own TotalSegmentator licence, and the API doesn't say whether it has one.
    private const string Licensed = "Left out if the server has no licence for it.";

    public static SegmentationAddonInfo FromId(string id) =>
        All.FirstOrDefault(a => a.Id == id) ?? new SegmentationAddonInfo(id, id, string.Empty);
}

/// <summary>One labelled structure in a segmentation, with its surface for 3D display.</summary>
/// <param name="VolumeMl">The structure's volume: the server's measurement when <see cref="VolumeFromServer"/>, otherwise
/// counted on the label map here.</param>
public sealed record SegmentedStructure(byte Label, string Name, Rgba Colour, int VoxelCount, double VolumeMl, SurfaceMesh? Mesh)
{
    /// <summary>What it is made of, as the server names it ("liver", "bone", "artery"); it decides the group it is listed in.</summary>
    public string Tissue { get; init; } = ServerTissues.Other;

    /// <summary>The volume is the server's (from the record's label table), not counted on this computer.</summary>
    public bool VolumeFromServer { get; init; }

    /// <summary>"151 mL", "1.7 mL", or "&lt; 0.1 mL" for a structure too small to show at one decimal, as the server's viewer writes it.</summary>
    public string VolumeText => VolumeMl >= 10 ? $"{VolumeMl:0} mL" : VolumeMl >= 0.1 ? $"{VolumeMl:0.0} mL" : "< 0.1 mL";
}

/// <summary>Segmentation of one series, aligned voxel-for-voxel with that series' volume.</summary>
public sealed class SegmentationResult
{
    public required string SeriesId { get; init; }
    public required SegmentationModelInfo Model { get; init; }

    /// <summary>Add-ons that were asked for. The server skips any whose organ is not in the scan.</summary>
    public IReadOnlyList<SegmentationAddonInfo> Addons { get; init; } = Array.Empty<SegmentationAddonInfo>();

    /// <summary>The model and any add-ons, for headings, e.g. "Organs and structures (CT) + kidney cysts".</summary>
    public string Description
    {
        get
        {
            // A whole group would fill the heading, so it goes by its name.
            var single = Addons.AsEnumerable();
            var groups = new List<string>();
            foreach (var (name, group) in new[] { ("heart and blood vessels", SegmentationAddonInfo.HeartAndVessels), ("other structures", SegmentationAddonInfo.OtherStructures) })
            {
                if (!group.All(Addons.Contains)) continue;
                single = single.Except(group);
                groups.Add(name);
            }
            var names = single.Select(a => a.DisplayName.ToLowerInvariant()).Concat(groups);
            return Addons.Count == 0 ? Model.DisplayName : $"{Model.DisplayName} + {string.Join(", ", names)}";
        }
    }

    /// <summary>Label per voxel of the series volume (0 = background), or null when only a mesh was returned.</summary>
    public byte[]? Labels { get; init; }

    public IReadOnlyList<SegmentedStructure> Structures { get; init; } = Array.Empty<SegmentedStructure>();

    /// <summary>Where the result came from, e.g. "HoloRepository server" or "Offline demo".</summary>
    public required string Source { get; init; }

    public string? Note { get; init; }

    /// <summary>
    /// The structures' surfaces carry the server's textured-style data per vertex (light in R, tissue in G), so the
    /// 3D view can draw them with the tissue textures.
    /// </summary>
    public bool TexturedSurfaces { get; init; }

    public DateTimeOffset CompletedAt { get; init; } = DateTimeOffset.Now;

    public IReadOnlyList<MeshLayer> MeshLayers =>
        Structures.Where(s => s.Mesh is not null).Select(s => new MeshLayer(s.Mesh!, s.Colour)).ToList();

    public Rgba? ColourOf(byte label) => Structures.FirstOrDefault(s => s.Label == label)?.Colour;

    /// <summary>
    /// Builds structures (counts, volumes, colours and surfaces) for every label present in <paramref name="labels"/>.
    /// </summary>
    public static IReadOnlyList<SegmentedStructure> DescribeLabels(Volume volume, byte[] labels,
        Func<byte, string>? nameOf = null, Func<byte, string, Rgba>? colourOf = null, int meshStep = 2,
        Func<byte, SurfaceMesh?>? meshOf = null, Func<byte, string?>? tissueOf = null)
    {
        // One pass finds every label's voxel count and bounding box; each label is then meshed inside its own box, and
        // labels are meshed in parallel, so a whole-body result does not scan the full volume once per label.
        var bounds = LabelBounds.All(volume, labels);
        double voxelMl = volume.Spacing.X * volume.Spacing.Y * volume.Spacing.Z / 1000.0;
        var present = Enumerable.Range(1, 255).Where(l => bounds[l] is not null).Select(l => (byte)l).ToList();
        var structures = new SegmentedStructure[present.Count];
        Parallel.For(0, present.Count, i =>
        {
            byte label = present[i];
            var box = bounds[label]!.Value;
            string name = nameOf?.Invoke(label) ?? $"Structure {label}";
            var colour = colourOf?.Invoke(label, name) ?? LabelPalette.ColourFor(label, name);
            // A ready-made surface (the server's) when there is one. Otherwise small structures (e.g. lesions) get
            // full-resolution surfaces and large organs are meshed at half resolution.
            var mesh = meshOf?.Invoke(label) ?? SurfaceExtractor.Extract(volume, labels, label, box, box.Count < 20000 ? 1 : meshStep);
            structures[i] = new SegmentedStructure(label, name, colour, box.Count, box.Count * voxelMl, mesh)
            {
                Tissue = tissueOf?.Invoke(label) ?? ServerTissues.Other,
            };
        });
        return structures;
    }
}

/// <summary>Distinct colours for structures; soft or air-filled organs are drawn translucent so inner structures stay visible.</summary>
public static class LabelPalette
{
    private static readonly Rgba[] Colours =
    [
        new(230, 85, 70), new(80, 170, 230), new(240, 200, 80), new(120, 200, 120), new(200, 120, 220),
        new(250, 140, 60), new(90, 210, 200), new(220, 110, 150), new(160, 160, 240), new(180, 220, 90),
        new(240, 160, 160), new(110, 140, 200),
    ];

    public static Rgba ColourFor(byte label, string name)
    {
        string n = name.ToLowerInvariant();
        if (n.Contains("lung") || n.Contains("airway")) return new Rgba(120, 190, 240, 0.3);
        if (n.Contains("bone") || n.Contains("skeleton") || n.Contains("rib") || n.Contains("vertebra")) return new Rgba(235, 225, 200, 0.95);
        if (n.Contains("lesion") || n.Contains("nodule") || n.Contains("tumour") || n.Contains("tumor")) return new Rgba(255, 200, 40, 1);
        if (n.Contains("vessel") || n.Contains("aorta") || n.Contains("arter")) return new Rgba(220, 60, 60, 0.95);
        var c = Colours[(label - 1) % Colours.Length];
        return c with { Opacity = 0.8 };
    }
}

public enum SegmentationStage
{
    Preparing,
    Uploading,
    Queued,
    Processing,
    Downloading,
    Building,
    Done,
}

/// <param name="JobId">The server's id for the job, once the server has accepted the scan (null before, and offline).</param>
/// <param name="Fraction">How far along the job is on the server, 0 to 1; null when that isn't known.</param>
/// <param name="Detail">The time left and the scans ahead, in words, while the server can estimate them.</param>
/// <param name="EstimatedSince">When the server first gave an estimate for the job (see <see cref="JobProgress"/>).</param>
public sealed record SegmentationProgress(SegmentationStage Stage, string Message, string? JobId = null, double? Fraction = null,
    string? Detail = null, DateTimeOffset? EstimatedSince = null);

public sealed record SegmentationRequest(string SeriesId, LoadedSeries Series, SegmentationModelInfo Model,
    IReadOnlyList<SegmentationAddonInfo>? Addons = null)
{
    public IReadOnlyList<SegmentationAddonInfo> AddonList => Addons ?? Array.Empty<SegmentationAddonInfo>();

    /// <summary>
    /// A job the server already accepted for this scan (the user stopped waiting for it): wait for that job and fetch
    /// its results instead of uploading the scan again.
    /// </summary>
    public string? ResumeJobId { get; init; }

    /// <summary>
    /// When the server first gave an estimate for <see cref="ResumeJobId"/>, so the progress bar carries on from where
    /// it was instead of starting again.
    /// </summary>
    public DateTimeOffset? ResumeEstimatedSince { get; init; }
}

/// <summary>Runs a segmentation model on a series. Implemented by the server client and the offline demo.</summary>
public interface ISegmentationService
{
    /// <summary>Short name shown in results, e.g. "HoloRepository server".</summary>
    string Name { get; }

    Task<SegmentationResult> SegmentAsync(SegmentationRequest request, IProgress<SegmentationProgress>? progress = null,
        CancellationToken cancellationToken = default);
}
