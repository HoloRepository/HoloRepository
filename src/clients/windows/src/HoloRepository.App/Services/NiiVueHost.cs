namespace HoloRepository.App.Services;

/// <summary>
/// Local folder served to the embedded NiiVue viewer as https://holo.niivue/. It holds the bundled NiiVue
/// files and the scene folders (the exported scan, labels and meshes), so everything loads from a single local
/// origin and no data leaves the computer. Each viewer window owns its scene folders: it deletes its previous
/// scene once a new one is shown, and never touches another window's scene.
/// </summary>
public static class NiiVueHost
{
    public const string HostName = "holo.niivue";

    public static string Root { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HoloRepository", "niivue");

    public static string UserDataFolder { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HoloRepository", "WebView2");

    public static Uri PageUri { get; } = new($"https://{HostName}/index.html");

    private static readonly object Gate = new();
    private static readonly HashSet<string> LiveScenes = new(StringComparer.OrdinalIgnoreCase);
    private static bool _leftoversRemoved, _assetsCopied;

    /// <summary>
    /// Copies the bundled NiiVue page and scripts next to the scene folders, once per run, and only files that
    /// changed, so a page another window is already showing is not rewritten under it.
    /// </summary>
    public static void PrepareAssets()
    {
        lock (Gate)
        {
            if (_assetsCopied) return;
            Directory.CreateDirectory(Root);
            string source = Path.Combine(AppContext.BaseDirectory, "NiiVue");
            foreach (var file in Directory.EnumerateFiles(source))
            {
                var target = new FileInfo(Path.Combine(Root, Path.GetFileName(file)));
                var from = new FileInfo(file);
                if (target.Exists && target.Length == from.Length && target.LastWriteTimeUtc >= from.LastWriteTimeUtc) continue;
                File.Copy(file, target.FullName, overwrite: true);
            }
            _assetsCopied = true;
        }
    }

    /// <summary>Creates an empty folder for a new scene and returns its path and the URL prefix NiiVue should use.</summary>
    public static (string Folder, string UrlPrefix) NewScene()
    {
        lock (Gate)
        {
            // Scenes left over from an earlier run are removed once, before the first new scene is written.
            if (!_leftoversRemoved)
            {
                if (Directory.Exists(Root))
                    foreach (var dir in Directory.EnumerateDirectories(Root, "scene-*")) TryDelete(dir);
                _leftoversRemoved = true;
            }
            string name = "scene-" + Guid.NewGuid().ToString("N")[..12];
            string folder = Path.Combine(Root, name);
            Directory.CreateDirectory(folder);
            LiveScenes.Add(folder);
            return (folder, $"https://{HostName}/{name}/");
        }
    }

    /// <summary>Deletes a scene folder made by <see cref="NewScene"/> once its window no longer shows it.</summary>
    public static void ReleaseScene(string? folder)
    {
        if (folder is null) return;
        lock (Gate)
        {
            if (!LiveScenes.Remove(folder)) return;
        }
        TryDelete(folder);
    }

    private static void TryDelete(string dir)
    {
        try { Directory.Delete(dir, recursive: true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
    }
}
