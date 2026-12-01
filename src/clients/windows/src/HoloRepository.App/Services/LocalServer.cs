using System.Diagnostics;
using System.Net.Http;

namespace HoloRepository.App.Services;

/// <summary>
/// Starts and stops the HoloRepository server on this computer from the Settings page (Start server / Stop server), so
/// nobody has to start it from a terminal. Only for a server address on this computer (localhost) and a server folder
/// set under Settings › Advanced. The server runs hidden; its output goes to logs\server-console.log. A server the
/// app started is stopped when the app closes (it holds a lot of GPU memory); one started elsewhere is left alone.
/// </summary>
public sealed class LocalServer
{
    private static readonly TimeSpan StartTimeout = TimeSpan.FromMinutes(3);

    private static readonly string ConsoleLogPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HoloRepository", "logs", "server-console.log");

    private readonly AppSettings _settings;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private Process? _process;

    public LocalServer(AppSettings settings) => _settings = settings;

    /// <summary>Whether the app can start the server itself: a local address and a folder that holds the server.</summary>
    public bool CanStart => WhyNotStartable is null;

    /// <summary>Why the app cannot start the server itself, in words for the user; null when it can.</summary>
    public string? WhyNotStartable =>
        Address is not { } address ? "the server address is not valid"
        : !IsLocal(address) ? "the server address is not on this computer"
        : string.IsNullOrWhiteSpace(_settings.ServerFolder) ? "no server folder is chosen above"
        : !IsServerFolder(_settings.ServerFolder) ? $"{_settings.ServerFolder} does not hold the HoloRepository server"
        : null;

    /// <summary>True while a server the app started is running.</summary>
    public bool IsStartedByApp => _process is { HasExited: false };

    private Uri? Address => Uri.TryCreate(_settings.ServerAddress.Trim().TrimEnd('/') + "/", UriKind.Absolute, out var uri) ? uri : null;

    /// <summary>Whether a server answers at the configured address now.</summary>
    public async Task<bool> IsRunningAsync(CancellationToken cancellationToken = default) =>
        Address is { } address && await AnswersAsync(address, cancellationToken);

    /// <summary>
    /// Starts the server hidden unless one already answers, and waits until it answers (it may still be loading its
    /// models: jobs sent meanwhile wait in its queue). Throws with the reason when it cannot be started here.
    /// </summary>
    public async Task StartAsync(CancellationToken cancellationToken = default)
    {
        if (WhyNotStartable is { } reason)
            throw new InvalidOperationException($"The server cannot be started from here: {reason}.");
        var address = Address!;
        if (await AnswersAsync(address, cancellationToken)) return;

        await _gate.WaitAsync(cancellationToken);
        try
        {
            if (await AnswersAsync(address, cancellationToken)) return;
            if (!IsStartedByApp)
            {
                Log($"Starting the server in {_settings.ServerFolder} for {address}");
                Start(address);
            }

            var started = DateTime.UtcNow;
            while (DateTime.UtcNow - started < StartTimeout)
            {
                await Task.Delay(TimeSpan.FromSeconds(1), cancellationToken);
                if (_process is { HasExited: true })
                    throw new InvalidOperationException(
                        $"The HoloRepository server stopped while starting. Details are in {ConsoleLogPath}.");
                if (await AnswersAsync(address, cancellationToken)) return;
            }
            throw new TimeoutException("The HoloRepository server did not start in time.");
        }
        finally
        {
            _gate.Release();
        }
    }

    /// <summary>Stops the server if the app started it.</summary>
    public void Stop()
    {
        var process = _process;
        _process = null;
        if (process is null) return;
        try
        {
            if (!process.HasExited) process.Kill(entireProcessTree: true); // uv and the Python server under it
        }
        catch (InvalidOperationException)
        {
        }
        catch (System.ComponentModel.Win32Exception)
        {
        }
        process.Dispose();
    }

    private void Start(Uri address)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(ConsoleLogPath)!);
        var info = new ProcessStartInfo
        {
            FileName = "uv",
            // --no-sync: use the server's environment as installed (e.g. with the GPU build of PyTorch); a plain
            // `uv run` would reinstall the default (CPU) packages first.
            Arguments = $"run --no-sync fastapi run src/holo/main.py --host {address.Host} --port {address.Port}",
            WorkingDirectory = _settings.ServerFolder,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        info.Environment["PYTHONIOENCODING"] = "utf-8";

        var log = new StreamWriter(ConsoleLogPath, append: false) { AutoFlush = true };
        var process = new Process { StartInfo = info, EnableRaisingEvents = true };
        void Write(string? line)
        {
            if (line is null) return;
            lock (log) log.WriteLine(line);
        }
        process.OutputDataReceived += (_, e) => Write(e.Data);
        process.ErrorDataReceived += (_, e) => Write(e.Data);
        process.Exited += (_, _) => { lock (log) log.Dispose(); };
        try
        {
            process.Start();
        }
        catch (System.ComponentModel.Win32Exception)
        {
            log.Dispose();
            process.Dispose();
            throw new InvalidOperationException("Could not start the HoloRepository server: the 'uv' tool was not found. Install uv, or start the server yourself.");
        }
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();
        _process = process;
    }

    private static async Task<bool> AnswersAsync(Uri address, CancellationToken cancellationToken)
    {
        try
        {
            using var http = new HttpClient { BaseAddress = address, Timeout = TimeSpan.FromSeconds(2) };
            using var response = await http.GetAsync("openapi.json", cancellationToken);
            return response.IsSuccessStatusCode;
        }
        catch (HttpRequestException)
        {
            return false;
        }
        catch (TaskCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            return false;
        }
    }

    /// <summary>Notes what the launcher decided in the app's log (logs\app.log), to explain a server that did not start.</summary>
    private static void Log(string message)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(App.LogPath)!);
            File.AppendAllText(App.LogPath, $"{DateTimeOffset.Now:O} [server] {message}{Environment.NewLine}");
        }
        catch (IOException)
        {
        }
        catch (UnauthorizedAccessException)
        {
        }
    }

    private static bool IsLocal(Uri? address) =>
        address is not null && (address.IsLoopback || string.Equals(address.Host, "localhost", StringComparison.OrdinalIgnoreCase));

    private static readonly HashSet<string> SkippedFolders = new(StringComparer.OrdinalIgnoreCase)
    {
        "AppData", "node_modules", ".git", ".venv", "venv", "bin", "obj", "packages", ".nuget", ".cache", "__pycache__",
        "$Recycle.Bin", "Windows", "Program Files", "Program Files (x86)", "ProgramData",
    };

    /// <summary>
    /// HoloRepository server folders (src/server in a checkout) under the user's folders: a bounded search that skips
    /// app data and package folders and stops after <paramref name="timeLimit"/>. Shortest paths first.
    /// </summary>
    public static IReadOnlyList<string> FindServerFolders(TimeSpan timeLimit, int maxDepth = 8)
    {
        var found = new List<string>();
        var stopwatch = Stopwatch.StartNew();
        var options = new EnumerationOptions
        {
            IgnoreInaccessible = true,
            RecurseSubdirectories = false,
            AttributesToSkip = FileAttributes.ReparsePoint | FileAttributes.System | FileAttributes.Hidden,
        };
        var queue = new Queue<(string Path, int Depth)>();
        queue.Enqueue((Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), 0));
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        while (queue.Count > 0 && stopwatch.Elapsed < timeLimit)
        {
            var (dir, depth) = queue.Dequeue();
            if (!seen.Add(dir)) continue;
            if (string.Equals(Path.GetFileName(dir), "server", StringComparison.OrdinalIgnoreCase)
                && string.Equals(Path.GetFileName(Path.GetDirectoryName(dir)), "src", StringComparison.OrdinalIgnoreCase)
                && IsServerFolder(dir))
            {
                found.Add(dir);
                continue;
            }
            if (depth >= maxDepth) continue;
            IEnumerable<string> children;
            try
            {
                children = Directory.EnumerateDirectories(dir, "*", options);
                foreach (var child in children)
                    if (!SkippedFolders.Contains(Path.GetFileName(child))) queue.Enqueue((child, depth + 1));
            }
            catch (IOException)
            {
            }
            catch (UnauthorizedAccessException)
            {
            }
        }
        return found.OrderBy(f => f.Length).ThenBy(f => f, StringComparer.OrdinalIgnoreCase).ToList();
    }

    /// <summary>The folder holding the server: src/holo/main.py and its pyproject.toml.</summary>
    public static bool IsServerFolder(string? folder) =>
        !string.IsNullOrWhiteSpace(folder)
        && File.Exists(Path.Combine(folder, "pyproject.toml"))
        && File.Exists(Path.Combine(folder, "src", "holo", "main.py"));
}
