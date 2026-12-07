namespace HoloRepository.Core.Segmentation;

/// <summary>Structures shown together in the organ list, so a whole group (e.g. the ribcage) can be hidden at once.</summary>
public sealed record StructureGroup(string Name, IReadOnlyList<SegmentedStructure> Structures);

/// <summary>
/// Sorts the server's structures (<see cref="ServerLabels"/>) into body groups by name. The server's label table has
/// no groups of its own, so the words that place each label are kept here.
/// </summary>
public static class StructureGroups
{
    public const string Findings = "Findings";
    public const string Ribcage = "Ribcage";
    public const string Spine = "Spine";
    public const string Lungs = "Lungs and airways";
    public const string HeartAndVessels = "Heart and vessels";
    public const string Arms = "Shoulders and arms";
    public const string Legs = "Pelvis and legs";
    public const string Muscles = "Muscles";
    public const string Digestive = "Digestive organs";
    public const string Urinary = "Kidneys and bladder";
    public const string HeadAndNeck = "Head and neck";
    public const string Other = "Other";

    // Name words → group, checked in order: findings first (a liver tumour is a finding, not liver), then bones before
    // the organs they share words with, vessels before the organs they are named after (portal vein, hepatic vessel),
    // and the gallbladder before the bladder.
    private static readonly (string[] Words, string Group)[] Rules =
    [
        (["tumor", "tumour", "cyst", "mass", "lesion", "cancer", "nodule"], Findings),
        (["rib", "costal cartilage", "sternum"], Ribcage),
        (["vertebra", "sacrum", "spinal cord"], Spine),
        (["humerus", "scapula", "clavicula", "clavicle"], Arms),
        (["hip", "femur"], Legs),
        (["skull", "brain", "thyroid"], HeadAndNeck),
        (["heart", "atrial appendage", "aorta", "vena cava", "artery", "vein", "vena", "vessel", "brachiocephalic trunk"], HeartAndVessels),
        (["lung", "trachea", "airway"], Lungs),
        (["gluteus", "autochthon", "iliopsoas", "muscle"], Muscles),
        (["gallbladder"], Digestive),
        (["kidney", "adrenal", "bladder", "prostate", "uterus"], Urinary),
        (["liver", "gallbladder", "pancreas", "spleen", "esophagus", "oesophagus", "stomach", "duodenum", "bowel", "colon", "rectum"], Digestive),
    ];

    /// <summary>The order groups are listed in: head to foot, then findings, then anything unplaced.</summary>
    public static IReadOnlyList<string> Order => OrderList;

    private static readonly string[] OrderList =
        [HeadAndNeck, Lungs, HeartAndVessels, Ribcage, Spine, Arms, Digestive, Urinary, Muscles, Legs, Findings, Other];

    /// <summary>The group a structure belongs to, from its name; <see cref="Other"/> when no word matches.</summary>
    public static string GroupOf(string name)
    {
        string n = name.ToLowerInvariant();
        foreach (var (words, group) in Rules)
            if (words.Any(w => n.Contains(w, StringComparison.Ordinal)))
                return group;
        return Other;
    }

    /// <summary>The structures in their groups, in <see cref="Order"/>, each sorted by name; empty groups are left out.</summary>
    public static IReadOnlyList<StructureGroup> Arrange(IEnumerable<SegmentedStructure> structures) =>
        structures.GroupBy(s => GroupOf(s.Name))
            .OrderBy(g => Array.IndexOf(OrderList, g.Key))
            .Select(g => new StructureGroup(g.Key, g.OrderBy(s => s.Name, NaturalOrder.Instance).ToList()))
            .ToList();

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
