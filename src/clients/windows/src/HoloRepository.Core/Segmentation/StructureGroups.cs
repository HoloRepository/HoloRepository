using System.Text.RegularExpressions;

namespace HoloRepository.Core.Segmentation;

/// <summary>Structures shown together in the organ list, so a whole group (e.g. the bones) can be hidden at once.</summary>
/// <param name="Structures">Everything in the group, in the order shown: the subgroups' structures first.</param>
/// <param name="Subgroups">Groups within this one (e.g. the ribs in the bones); their structures are in <paramref name="Structures"/> too.</param>
public sealed record StructureGroup(string Name, IReadOnlyList<SegmentedStructure> Structures, IReadOnlyList<StructureGroup> Subgroups);

/// <summary>
/// Sorts structures into the groups of the server's own viewer (src/server/src/holo/viewer.py: organGroups, tissueGroups
/// and organSubgroups), so both list a scan the same way. A structure's group follows from its tissue
/// (<see cref="ServerTissues"/>); keep the names, order and patterns here in step with the viewer's.
/// </summary>
public static class StructureGroups
{
    public const string Organs = "Internal Organs";
    public const string Vessels = "Blood Vessels";
    public const string Bones = "Bones";
    public const string Muscles = "Muscles";
    public const string Nerves = "Nervous System";
    public const string Other = "Other Structures";

    private static readonly string[] OrderList = [Organs, Vessels, Bones, Muscles, Nerves, Other];

    /// <param name="Min">Fewer matches than this stay rows of their own: a heart without its chambers is one organ.</param>
    private sealed record Subgroup(string Parent, string Name, string Pattern, int Min = 1);

    private static readonly Subgroup[] Subgroups =
    [
        new(Bones, "Vertebrae", "^vertebrae [ctls][0-9]+$"),
        new(Bones, "Ribs", "^(left|right) rib [0-9]+$"),
        new(Organs, "Lung Lobes", "^(left|right) lung .+ lobe$"),
        new(Organs, "Heart", "^(heart|myocardium|(left|right) (atrium|ventricle))$", Min: 2),
    ];

    /// <summary>The group for a tissue; one this app doesn't know counts as "other".</summary>
    public static string GroupOf(string tissue) => ServerTissues.All[ServerTissues.IndexOf(tissue)].Name switch
    {
        "artery" or "vein" => Vessels,
        "bone" => Bones,
        "muscle" => Muscles,
        "nerve" or "brain" => Nerves,
        ServerTissues.Other => Other,
        _ => Organs,
    };

    /// <summary>The structures in their groups, in the server viewer's order, each sorted by name; empty groups are left out.</summary>
    public static IReadOnlyList<StructureGroup> Arrange(IEnumerable<SegmentedStructure> structures) =>
        structures.GroupBy(s => GroupOf(s.Tissue))
            .OrderBy(g => Array.IndexOf(OrderList, g.Key))
            .Select(g => WithSubgroups(g.Key, g.OrderBy(s => s.Name, NaturalOrder.Instance).ToList()))
            .ToList();

    private static StructureGroup WithSubgroups(string name, List<SegmentedStructure> remaining)
    {
        var subgroups = new List<StructureGroup>();
        foreach (var rule in Subgroups.Where(r => r.Parent == name))
        {
            var matching = remaining.Where(s => Regex.IsMatch(s.Name, rule.Pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
                .OrderBy(s => rule.Name == "Vertebrae" ? SpineRegion(s.Name) : 0).ToList(); // a stable sort: by number within a region
            if (matching.Count < rule.Min || matching.Count == 0) continue;
            remaining = remaining.Except(matching).ToList();
            subgroups.Add(new StructureGroup(rule.Name, matching, []));
        }
        return new StructureGroup(name, [.. subgroups.SelectMany(g => g.Structures), .. remaining], subgroups);
    }

    /// <summary>Neck to pelvis: "Vertebrae C3" before T1, L1 and S1.</summary>
    private static int SpineRegion(string name) => "CTLS".IndexOf(char.ToUpperInvariant(name[name.LastIndexOf(' ') + 1]));

    /// <summary>Orders "Left rib 2" before "Left rib 10".</summary>
    private sealed class NaturalOrder : IComparer<string>
    {
        public static readonly NaturalOrder Instance = new();

        public int Compare(string? x, string? y)
        {
            if (x is null || y is null) return string.Compare(x, y, StringComparison.OrdinalIgnoreCase);
            int i = 0, j = 0;
            while (i < x.Length && j < y.Length)
            {
                if (char.IsDigit(x[i]) && char.IsDigit(y[j]))
                {
                    int si = i, sj = j;
                    while (i < x.Length && char.IsDigit(x[i])) i++;
                    while (j < y.Length && char.IsDigit(y[j])) j++;
                    int c = long.Parse(x[si..i]).CompareTo(long.Parse(y[sj..j]));
                    if (c != 0) return c;
                }
                else
                {
                    int c = char.ToLowerInvariant(x[i]).CompareTo(char.ToLowerInvariant(y[j]));
                    if (c != 0) return c;
                    i++;
                    j++;
                }
            }
            return (x.Length - i).CompareTo(y.Length - j);
        }
    }
}
