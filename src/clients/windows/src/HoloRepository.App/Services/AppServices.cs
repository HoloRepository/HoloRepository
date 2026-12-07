using HoloRepository.Core.Daemon;
using HoloRepository.Core.Imaging;
using HoloRepository.Core.Segmentation;
using Microsoft.UI.Xaml;

namespace HoloRepository.App.Services;

/// <summary>
/// Composition root for the client. Swap <see cref="Daemon"/> for a networked implementation without touching the
/// pages.
/// </summary>
public sealed class AppServices
{
    private readonly Dictionary<string, SegmentationResult> _segmentations = new();
    private readonly DemoSegmentationService _demoSegmentation = new();
    private string? _currentSeriesId;
    private HoloRepositoryApiClient? _api;
    private Uri? _apiAddress; // the address Connect checked for _api

    private AppServices()
    {
        Settings = AppSettings.Load();
        Server = new LocalServer(Settings);
        Daemon = new InProcessDaemonClient { PreferredBackend = Settings.Backend };
        if (Settings.UseServer)
        {
            // Reconnect to the address Connect checked, without waiting on the network (if the server is down, Find
            // organs says so). An address saved since then is not used until Connect has checked it.
            var address = ServerAddress.Parse(Settings.ServerAddress);
            if (address is not null && address == ServerAddress.Parse(Settings.ConnectedAddress) && ServerAddress.WhyNotForScans(address) is null)
                (_api, _apiAddress) = (new HoloRepositoryApiClient(address), address);
            else
                Settings.UseServer = false;
        }
    }

    public static AppServices Current { get; } = new();

    public AppSettings Settings { get; }
    public IComputeDaemonClient Daemon { get; }

    public event EventHandler? CurrentSeriesChanged;

    public event EventHandler? TechnicalDetailsChanged;

    public event EventHandler<string>? SegmentationChanged;

    public event EventHandler? ServerChanged;

    public string? CurrentSeriesId
    {
        get => _currentSeriesId;
        set
        {
            if (_currentSeriesId == value) return;
            _currentSeriesId = value;
            CurrentSeriesChanged?.Invoke(this, EventArgs.Empty);
        }
    }

    public SeriesInfo? CurrentSeries => Daemon.LoadedSeries.FirstOrDefault(s => s.Id == CurrentSeriesId);

    // ---- Technical details --------------------------------------------------------------------

    public bool ShowTechnicalDetails
    {
        get => Settings.ShowTechnicalDetails;
        set
        {
            if (Settings.ShowTechnicalDetails == value) return;
            Settings.ShowTechnicalDetails = value;
            Settings.Save();
            TechnicalDetailsChanged?.Invoke(this, EventArgs.Empty);
        }
    }

    public Visibility TechnicalVisibility => ShowTechnicalDetails ? Visibility.Visible : Visibility.Collapsed;

    // ---- HoloRepository server ----------------------------------------------------------------

    /// <summary>
    /// Connected to the server at the address set on the Server page. A connection checked for another address does not
    /// count: editing the address ends it, so no scan goes to a server that was not checked.
    /// </summary>
    public bool IsConnected => _api is not null && _apiAddress == ServerAddress.Parse(Settings.ServerAddress);

    /// <summary>Starts and stops the server on this computer from the Server page (see <see cref="LocalServer"/>).</summary>
    public LocalServer Server { get; }

    /// <summary>Checks the server at <see cref="AppSettings.ServerAddress"/> answers, then uses it for Find organs.</summary>
    public async Task ConnectAsync()
    {
        var (api, address) = CreateApi();
        try
        {
            await api.CheckConnectionAsync();
        }
        catch
        {
            api.Dispose();
            throw;
        }
        Retire(_api);
        _api = api;
        _apiAddress = address;
        Settings.UseServer = true;
        Settings.ConnectedAddress = address.ToString();
        Settings.Save();
        ServerChanged?.Invoke(this, EventArgs.Empty);
    }

    public void Disconnect()
    {
        Retire(_api);
        _api = null;
        _apiAddress = null;
        Settings.UseServer = false;
        Settings.ConnectedAddress = null;
        Settings.Save();
        ServerChanged?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>Called when the server address on the Server page was edited: a connection to another address ends.</summary>
    public void ServerAddressEdited()
    {
        if (_api is not null && !IsConnected) Disconnect();
    }

    /// <summary>The server when connected, otherwise the offline demo.</summary>
    public ISegmentationService Segmentation => IsConnected
        ? new RemoteSegmentationService(_api!)
        : _demoSegmentation;

    // Clients that running jobs still use: disconnecting or connecting again replaces the client for new jobs, but a job that
    // has started keeps its own until it ends, instead of failing on a disposed client.
    private readonly Dictionary<HoloRepositoryApiClient, int> _inUse = new();
    private readonly HashSet<HoloRepositoryApiClient> _retired = new();

    /// <summary>
    /// The segmentation service for a new job, and a lease that keeps its server client alive until the job ends
    /// (dispose it then), even if the user disconnects or connects again meanwhile.
    /// </summary>
    public (ISegmentationService Service, IDisposable Lease) BeginSegmentation()
    {
        var (server, lease) = BeginServerWork();
        return (server ?? (ISegmentationService)_demoSegmentation, lease);
    }

    /// <summary>
    /// The server for work such as listing and opening its scans (null when not connected), and a lease that keeps its
    /// client alive until the work ends, as <see cref="BeginSegmentation"/> does.
    /// </summary>
    public (RemoteSegmentationService? Server, IDisposable Lease) BeginServerWork()
    {
        if (!IsConnected || _api is not { } api) return (null, new Lease(() => { }));
        _inUse[api] = _inUse.GetValueOrDefault(api) + 1;
        return (new RemoteSegmentationService(api), new Lease(() =>
        {
            if (--_inUse[api] > 0) return;
            _inUse.Remove(api);
            if (_retired.Remove(api)) api.Dispose();
        }));
    }

    /// <summary>Disposes a client no longer current, or once the last job using it has ended.</summary>
    private void Retire(HoloRepositoryApiClient? api)
    {
        if (api is null) return;
        if (_inUse.ContainsKey(api)) _retired.Add(api);
        else api.Dispose();
    }

    private sealed class Lease(Action release) : IDisposable
    {
        private Action? _release = release;
        public void Dispose() { _release?.Invoke(); _release = null; }
    }

    private (HoloRepositoryApiClient Api, Uri Address) CreateApi()
    {
        var uri = ServerAddress.Parse(Settings.ServerAddress)
                  ?? throw new InvalidOperationException("The server address is not valid. Check it on the Server page (shown with Settings › Advanced › Show technical details).");
        if (ServerAddress.WhyNotForScans(uri) is { } reason) throw new InvalidOperationException(reason);
        return (new HoloRepositoryApiClient(uri), uri);
    }

    // ---- Jobs left running on the server --------------------------------------------------------

    /// <summary>
    /// A job the server accepted that the user stopped waiting for; Find organs picks it up again.
    /// <paramref name="EstimatedSince"/> keeps the progress bar's place (see <see cref="JobProgress"/>).
    /// </summary>
    public sealed record PendingJob(string JobId, Uri Server, SegmentationModelInfo Model, IReadOnlyList<SegmentationAddonInfo> Addons,
        DateTimeOffset? EstimatedSince = null);

    private readonly Dictionary<string, PendingJob> _pendingJobs = new();

    /// <summary>The job still running for this series on the server in use now, if any.</summary>
    public PendingJob? PendingJobFor(string seriesId) =>
        _pendingJobs.TryGetValue(seriesId, out var job) && IsConnected && job.Server == _apiAddress ? job : null;

    public void SetPendingJob(string seriesId, PendingJob? job)
    {
        if (job is null) _pendingJobs.Remove(seriesId);
        else _pendingJobs[seriesId] = job;
    }

    /// <summary>The server address jobs go to now (null when using the offline demo).</summary>
    public Uri? ConnectedServer => IsConnected ? _apiAddress : null;

    // ---- Segmentation results ------------------------------------------------------------------

    public SegmentationResult? SegmentationFor(string? seriesId) =>
        seriesId is not null && _segmentations.TryGetValue(seriesId, out var r) ? r : null;

    public void SetSegmentation(SegmentationResult result)
    {
        _segmentations[result.SeriesId] = result;
        SegmentationChanged?.Invoke(this, result.SeriesId);
    }

    public LoadedSeries GetLoadedSeries(string seriesId)
    {
        var info = Daemon.LoadedSeries.First(s => s.Id == seriesId);
        return new LoadedSeries(info.Metadata, Daemon.GetGeometry(seriesId));
    }
}
