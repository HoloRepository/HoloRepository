using System.Diagnostics;
using System.Net.Http;

namespace HoloRepository.App.Services;

/// <summary>
/// Starts the HoloRepository server on this computer when the app needs it and it is not already running, so nobody
/// has to start it from a terminal. Only for a server address on this computer (localhost) and a server folder set
/// under Settings › Advanced. The server runs hidden; its output goes to logs\server-console.log. A server the app
/// started is stopped when the app closes (it holds a lot of GPU memory); one started elsewhere is left alone.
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
    public bool CanStart => IsLocal(Address) && IsServerFolder(_settings.ServerFolder);

    /// <summary>True while a server the app started is running.</summary>
    public bool IsStartedByApp => _process is { HasExited: false };

    private Uri? Address => Uri.TryCreate(_settings.ServerAddress.Trim().TrimEnd('/') + "/", UriKind.Absolute, out var uri) ? uri : null;

    /// <summary>
    /// Makes sure a server answers at the configured address, starting it hidden when possible. Returns true when one
    /// answers (it may still be loading its models: jobs sent meanwhile wait in its queue).
    /// </summary>
    public async Task<bool> EnsureRunningAsync(IProgress<string>? progress = null, CancellationToken cancellationToken = default)
    {
        if (Address is not { } address) return false;
        if (await AnswersAsync(address, cancellationToken)) return true;
        if (!CanStart) return false;

        await _gate.WaitAsync(cancellationToken);
        try
        {
            if (await AnswersAsync(address, cancellationToken)) return true;
            if (!IsStartedByApp)
            {
                progress?.Report("Starting the HoloRepository server…");
                Start(address);
            }

            var started = DateTime.UtcNow;
            while (DateTime.UtcNow - started < StartTimeout)
            {
                await Task.Delay(TimeSpan.FromSeconds(1), cancellationToken);
                if (_process is { HasExited: true })
                    throw new InvalidOperationException(
                        $"The HoloRepository server stopped while starting. Details are in {ConsoleLogPath}.");
                if (await AnswersAsync(address, cancellationToken)) return true;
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

    private static bool IsLocal(Uri? address) =>
        address is not null && (address.IsLoopback || string.Equals(address.Host, "localhost", StringComparison.OrdinalIgnoreCase));

    /// <summary>The folder holding the server: src/holo/main.py and its pyproject.toml.</summary>
    public static bool IsServerFolder(string? folder) =>
        !string.IsNullOrWhiteSpace(folder)
        && File.Exists(Path.Combine(folder, "pyproject.toml"))
        && File.Exists(Path.Combine(folder, "src", "holo", "main.py"));
}
