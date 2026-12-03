using System.Diagnostics;
using HoloRepository.Core.Segmentation;

namespace HoloRepository.App.Services;

/// <summary>
/// Starts and stops the HoloRepository server on this computer from the Settings page (Start server / Stop server), so
/// nobody has to start it from a terminal. Only for a plain http address on this computer with no path
/// (http://127.0.0.1:8000/), which is what the started server listens on, and a server folder set under Settings › Advanced. The server runs hidden; its output goes to logs\server-console.log. A server the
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
    private Uri? _processAddress;

    public LocalServer(AppSettings settings) => _settings = settings;

    /// <summary>Whether the app can start the server itself: a local address and a folder that holds the server.</summary>
    public bool CanStart => WhyNotStartable is null;

    /// <summary>Why the app cannot start the server itself, in words for the user; null when it can.</summary>
    public string? WhyNotStartable =>
        Address is not { } address ? "the server address is not valid"
        : !ServerAddress.IsLoopback(address) ? "the server address is not on this computer"
        : !ServerAddress.IsLocalHttpOrigin(address) ? "the address must be a plain http:// address with no path, such as http://127.0.0.1:8000/"
        : string.IsNullOrWhiteSpace(_settings.ServerFolder) ? "no server folder is chosen above"
        : !IsServerFolder(_settings.ServerFolder) ? $"{_settings.ServerFolder} does not hold the HoloRepository server"
        : null;

    /// <summary>True while a server the app started is running.</summary>
    public bool IsStartedByApp => _process is { HasExited: false };

    /// <summary>The address the server the app started listens on (it stays the same if the setting is edited).</summary>
    public Uri? StartedAddress => IsStartedByApp ? _processAddress : null;

    private Uri? Address => ServerAddress.Parse(_settings.ServerAddress);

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
            // One started earlier for another address: stop it first, so two servers never hold the GPU at once.
            if (IsStartedByApp && _processAddress != address) await StopCoreAsync();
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

    /// <summary>Stops the server if the app started it, and waits (briefly) until it has exited.</summary>
    public async Task StopAsync()
    {
        await _gate.WaitAsync();
        try
        {
            await StopCoreAsync();
        }
        finally
        {
            _gate.Release();
        }
    }

    /// <summary>Stops the server at once without waiting, when the app closes.</summary>
    public void Stop()
    {
        var process = _process;
        if (process is null) return;
        Kill(process);
        _process = null;
        _processAddress = null;
        process.Dispose();
    }

    private async Task StopCoreAsync()
    {
        var process = _process;
        if (process is null) return;
        Kill(process);
        try
        {
            // Ownership is only given up once the process (and its GPU memory) is gone.
            await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(15));
        }
        catch (TimeoutException)
        {
            Log("The server did not exit within 15 s of being stopped.");
            return;
        }
        Log($"Stopped the server at {_processAddress}");
        _process = null;
        _processAddress = null;
        process.Dispose();
    }

    private static void Kill(Process process)
    {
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
        _processAddress = address;
    }

    /// <summary>
    /// Whether a HoloRepository server answers: the same check as Connect (its job and result routes), bounded to a few
    /// seconds, so "running" here always means Connect will succeed.
    /// </summary>
    private static Task<bool> AnswersAsync(Uri address, CancellationToken cancellationToken) =>
        HoloRepositoryApiClient.AnswersAsync(address, TimeSpan.FromSeconds(3), cancellationToken: cancellationToken);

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
