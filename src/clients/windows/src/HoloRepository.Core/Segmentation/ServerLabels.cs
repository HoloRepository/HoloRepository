using System.Reflection;
using System.Text.Json;

namespace HoloRepository.Core.Segmentation;

/// <summary>
/// The HoloRepository server's shared label table (src/server/src/segmentation/labels.json): the same ids and
/// names for every model and add-on. Bundled because the API contract does not return organ names with a result.
/// Copy the server's file over ServerLabels.json when it changes.
/// </summary>
public static class ServerLabels
{
    private static readonly IReadOnlyDictionary<int, string> Names = Load();

    public static int Count => Names.Count;

    /// <summary>The server's name for a label id, e.g. "right kidney"; null for an unknown id.</summary>
    public static string? NameOf(int id) => Names.TryGetValue(id, out var name) ? name : null;

    /// <summary>The name as shown to clinicians, e.g. "Right kidney"; "Structure 140" for an unknown id.</summary>
    public static string DisplayName(int id) => NameOf(id) is { Length: > 0 } name ? Display(name) : $"Structure {id}";

    /// <summary>A server label name as shown to clinicians: "right kidney" → "Right kidney".</summary>
    public static string Display(string name) => name.Length == 0 ? name : char.ToUpperInvariant(name[0]) + name[1..];

    private static IReadOnlyDictionary<int, string> Load()
    {
        using var stream = typeof(ServerLabels).Assembly.GetManifestResourceStream("HoloRepository.Core.Segmentation.ServerLabels.json")
                           ?? throw new InvalidOperationException("ServerLabels.json is missing from the build.");
        using var doc = JsonDocument.Parse(stream);
        var names = new Dictionary<int, string>();
        foreach (var entry in doc.RootElement.EnumerateObject())
            names[int.Parse(entry.Name)] = entry.Value.GetProperty("name").GetString() ?? string.Empty;
        return names;
    }
}
