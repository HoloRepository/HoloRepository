using System.Net;
using System.Net.Http;
using HoloRepository.App.Services;
using HoloRepository.Core.Imaging;
using HoloRepository.Core.Segmentation;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;

namespace HoloRepository.App.Pages;

/// <summary>A scan on the HoloRepository server, in the Scans list.</summary>
public sealed class ServerScanRow(ApiRecord record)
{
    public ApiRecord Record => record;
    public string Title => RemoteSegmentationService.ScanTitle(record);
    public string MoreName => $"More options for {Title}";

    public string Detail
    {
        get
        {
            bool organs = record.Files.Any(f => f.FileType == ApiFileType.NiftiSegmented);
            bool surfaces = record.Files.Any(f => f.FileType == ApiFileType.Mz3);
            return organs && surfaces ? "Organs · 3D surfaces" : organs ? "Organs" : surfaces ? "3D surfaces" : "Scan only";
        }
    }
}

/// <summary>
/// The HoloRepository server: the scans on it (GET /records), which open in the viewer with their organs, and the
/// connection to it, including starting and stopping a server on this computer.
/// </summary>
public sealed partial class ServerPage : Page
{
    private readonly AppServices _services = AppServices.Current;

    public ServerPage()
    {
        InitializeComponent();
        ServerBox.Text = _services.Settings.ServerAddress;
        // The page is cached, so this subscribes once: connecting or disconnecting refreshes the server's scans.
        _services.ServerChanged += (_, _) => DispatcherQueue.TryEnqueue(() =>
        {
            UpdateServer();
            _ = RefreshScansAsync();
        });
        _ = LoadServerFoldersAsync();
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        // The address is for IT staff: shown with the technical details, as before.
        ServerBox.Visibility = _services.TechnicalVisibility;
        UpdateServer();
        _ = UpdateLocalServerAsync();
        _ = RefreshScansAsync();
    }

    // ---- Scans on the server ----------------------------------------------------------------

    private int _scansVersion;
    private bool _opening;

    /// <summary>Lists the server's scans, or says why there are none to show.</summary>
    private async Task RefreshScansAsync()
    {
        int version = ++_scansVersion;
        var (server, lease) = _services.BeginServerWork();
        using (lease)
        {
            RefreshScansButton.IsEnabled = server is not null;
            if (server is null)
            {
                ScanList.ItemsSource = null;
                ScansNote.Text = "Connect to the HoloRepository server to see the scans on it.";
                return;
            }
            ScansNote.Text = "Loading the server's scans…";
            try
            {
                var scans = await server.GetScansAsync();
                if (version != _scansVersion) return;
                ScanList.ItemsSource = scans.Select(r => new ServerScanRow(r)).ToList();
                ScansNote.Text = scans.Count == 0
                    ? "No scans on the server yet. Find organs on a scan to send it there."
                    : "Open a scan to see it in the viewer with the organs found on it.";
            }
            catch (Exception ex) when (ex is HttpRequestException or HoloRepositoryApiException or TaskCanceledException)
            {
                if (version != _scansVersion) return;
                ScanList.ItemsSource = null;
                ScansNote.Text = $"Could not list the server's scans. {RemoteSegmentationService.DescribeFailure(ex)}";
            }
        }
    }

    private void RefreshScans_Click(object sender, RoutedEventArgs e) => _ = RefreshScansAsync();

    /// <summary>Downloads the scan and the organs found on it, then shows them in the viewer.</summary>
    private async void ScanList_ItemClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is not ServerScanRow row) return;
        if (_opening)
        {
            ShowStatus(InfoBarSeverity.Informational, "Already opening a scan", "Wait for the current scan to open, then try again.");
            return;
        }
        // Already open: show it again instead of downloading it a second time.
        if (_services.Daemon.LoadedSeries.FirstOrDefault(s => s.Metadata is { SourceFormat: SeriesFormat.Nifti, SourceFiles: null }
                && s.Metadata.SeriesInstanceUid == row.Record.Id) is { } open)
        {
            _services.CurrentSeriesId = open.Id;
            WindowHelper.Main?.Navigate("viewer");
            return;
        }
        var (server, lease) = _services.BeginServerWork();
        if (server is null)
        {
            lease.Dispose();
            await RefreshScansAsync();
            return;
        }
        _opening = true;
        Progress.Visibility = Visibility.Visible;
        ShowStatus(InfoBarSeverity.Informational, "Working", $"Opening {row.Title}…");
        bool opened = false;
        try
        {
            using (lease)
            {
                string? id = null;
                var progress = new Progress<SegmentationProgress>(p => ShowStatus(InfoBarSeverity.Informational, "Working", p.Message));
                var (_, result) = await server.OpenScanAsync(row.Record, s => id = _services.Daemon.AddSeries(s).Id, progress);
                if (result is not null) _services.SetSegmentation(result);
                _services.CurrentSeriesId = id;
                Status.IsOpen = false;
                opened = true;
            }
        }
        catch (Exception ex)
        {
            ShowStatus(InfoBarSeverity.Error, "Could not open the scan", ex.Message);
        }
        finally
        {
            _opening = false;
            Progress.Visibility = Visibility.Collapsed;
        }
        if (opened) WindowHelper.Main?.Navigate("viewer");
    }

    // ---- Rename and delete -------------------------------------------------------------------

    /// <summary>Gives a scan a name on the server, which everyone who uses the server sees.</summary>
    private async void RenameScan_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not ServerScanRow row) return;
        var box = new TextBox
        {
            Text = row.Record.Name ?? string.Empty,
            PlaceholderText = row.Title,
            MaxLength = HoloRepositoryApiClient.MaxRecordName,
            Header = "Name",
        };
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = "Rename scan",
            Content = new StackPanel
            {
                Spacing = 12,
                MinWidth = 400,
                Children =
                {
                    new TextBlock { Text = "Everyone who uses this server will see the new name.", TextWrapping = TextWrapping.Wrap },
                    box,
                },
            },
            PrimaryButtonText = "Rename",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
        };
        void Check() => dialog.IsPrimaryButtonEnabled = box.Text.Trim() is { Length: > 0 } name && name != row.Record.Name;
        box.TextChanged += (_, _) => Check();
        box.Loaded += (_, _) => box.SelectAll();
        Check();
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;

        string name = box.Text.Trim();
        await ChangeScanAsync(row, "Could not rename the scan", server => server.RenameScanAsync(row.Record, name),
            $"Renamed to {name}.");
    }

    /// <summary>Deletes a scan and the organs found on it from the server, after asking.</summary>
    private async void DeleteScan_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not ServerScanRow row) return;
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = $"Delete {row.Title}?",
            Content = new TextBlock
            {
                Text = "This deletes the scan and the organs found on it from the HoloRepository server, for everyone who uses it. " +
                       "It can't be undone. If it's open in this app, it stays open until you close the app.",
                TextWrapping = TextWrapping.Wrap,
                MaxWidth = 440,
            },
            PrimaryButtonText = "Delete",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;

        await ChangeScanAsync(row, "Could not delete the scan", server => server.DeleteScanAsync(row.Record), $"{row.Title} was deleted.");
    }

    /// <summary>Renames or deletes a scan on the server, says how it went, and lists the server's scans again.</summary>
    private async Task ChangeScanAsync(ServerScanRow row, string failedTitle, Func<RemoteSegmentationService, Task> change, string done)
    {
        var (server, lease) = _services.BeginServerWork();
        using (lease)
        {
            if (server is null)
            {
                ShowStatus(InfoBarSeverity.Error, failedTitle, "Connect to the HoloRepository server first.");
                return;
            }
            try
            {
                await change(server);
                ShowStatus(InfoBarSeverity.Success, "Done", done);
            }
            catch (HoloRepositoryApiException ex) when (ex.Code == ApiErrorCode.RecordNotFound)
            {
                ShowStatus(InfoBarSeverity.Warning, failedTitle, $"{row.Title} is no longer on the server. Someone may have deleted it.");
            }
            catch (HoloRepositoryApiException ex) when (ex.Code == ApiErrorCode.JobNotFinished)
            {
                ShowStatus(InfoBarSeverity.Warning, failedTitle, "The server is still working on this scan. Try again once it has finished.");
            }
            catch (HoloRepositoryApiException ex) when (ex.Status == HttpStatusCode.Conflict) // file_in_use, or a server that sends no code
            {
                ShowStatus(InfoBarSeverity.Warning, failedTitle, "This scan is being used on the server. Try again in a moment.");
            }
            catch (Exception ex) when (ex is HttpRequestException or HoloRepositoryApiException or TaskCanceledException or ArgumentException)
            {
                ShowStatus(InfoBarSeverity.Error, failedTitle, RemoteSegmentationService.DescribeFailure(ex));
            }
        }
        await RefreshScansAsync();
    }

    private void ShowStatus(InfoBarSeverity severity, string title, string message)
    {
        Status.Severity = severity;
        Status.Title = title;
        Status.Message = message;
        Status.IsOpen = true;
    }

    // ---- Connection ----------------------------------------------------------------------------

    private void UpdateServer()
    {
        bool connected = _services.IsConnected;
        ConnectButton.Content = connected ? "Reconnect" : "Connect";
        DisconnectButton.Visibility = connected ? Visibility.Visible : Visibility.Collapsed;
        ServerStatus.Severity = connected ? InfoBarSeverity.Success : InfoBarSeverity.Informational;
        ServerStatus.Title = connected ? "Connected" : "Not connected";
        ServerStatus.Message = connected ? "Find organs will use the HoloRepository server." : "Find organs will use the offline demo.";
    }

    private async void Connect_Click(object sender, RoutedEventArgs e)
    {
        ConnectButton.IsEnabled = DisconnectButton.IsEnabled = false;
        ServerProgress.IsActive = true;
        try
        {
            await _services.ConnectAsync();
            UpdateServer();
        }
        catch (HoloRepositoryApiException ex)
        {
            ShowServerError(ex.Message);
        }
        catch (HttpRequestException)
        {
            ShowServerError(_services.Server.CanStart
                ? "Could not reach the HoloRepository server. Start it below with Start server."
                : "Could not reach the HoloRepository server. Check that it is running, or ask IT for the address.");
        }
        catch (TaskCanceledException)
        {
            ShowServerError("The HoloRepository server did not respond in time.");
        }
        catch (InvalidOperationException ex)
        {
            ShowServerError(ex.Message);
        }
        finally
        {
            ConnectButton.IsEnabled = DisconnectButton.IsEnabled = true;
            ServerProgress.IsActive = false;
        }
    }

    private void ShowServerError(string message)
    {
        ServerStatus.Severity = InfoBarSeverity.Error;
        ServerStatus.Title = "Could not connect";
        ServerStatus.Message = message;
    }

    private void Disconnect_Click(object sender, RoutedEventArgs e)
    {
        _services.Disconnect();
        UpdateServer();
    }

    private void Server_LostFocus(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(ServerBox.Text)) return;
        string address = ServerBox.Text.Trim();
        if (address == _services.Settings.ServerAddress) return;
        _services.Settings.ServerAddress = address;
        _services.Settings.Save();
        // A connection belongs to the address that was checked: no scan goes to the new one until Connect checks it.
        bool wasConnected = _services.IsConnected || _services.Settings.UseServer;
        _services.ServerAddressEdited();
        UpdateServer();
        if (wasConnected && !_services.IsConnected)
        {
            ServerStatus.Title = "Server changed";
            ServerStatus.Message = "Press Connect to check the new address before Find organs uses it.";
        }
        _ = UpdateLocalServerAsync();
        _ = RefreshScansAsync();
    }

    // ---- Server folder: found on this computer, or browsed for --------------------------------------

    private const string BrowseItem = "Browse…";
    private bool _fillingFolders;

    /// <summary>
    /// Lists the server folders found on this computer (and the one in use) with Browse… at the end. When none is set
    /// yet, the first one found is used.
    /// </summary>
    private async Task LoadServerFoldersAsync()
    {
        ServerSearchProgress.IsActive = true;
        var found = await Task.Run(() => LocalServer.FindServerFolders(TimeSpan.FromSeconds(5)));
        ServerSearchProgress.IsActive = false;

        string current = _services.Settings.ServerFolder;
        bool chosenNow = string.IsNullOrWhiteSpace(current) && found.Count > 0;
        if (chosenNow) current = found[0];
        FillServerFolders(found, current);
        if (chosenNow) SetServerFolder(current, note: "Found on this computer and selected.");
        else if (found.Count == 0 && string.IsNullOrWhiteSpace(current))
            ServerFolderBox.PlaceholderText = "No server found on this computer: choose Browse…";
    }

    private void FillServerFolders(IEnumerable<string> folders, string? selected)
    {
        _fillingFolders = true;
        var items = folders.ToList();
        if (!string.IsNullOrWhiteSpace(selected) && !items.Contains(selected, StringComparer.OrdinalIgnoreCase)) items.Insert(0, selected);
        ServerFolderBox.Items.Clear();
        foreach (var item in items) ServerFolderBox.Items.Add(item);
        ServerFolderBox.Items.Add(BrowseItem);
        ServerFolderBox.SelectedItem = items.FirstOrDefault(i => string.Equals(i, selected, StringComparison.OrdinalIgnoreCase));
        _fillingFolders = false;
    }

    private async void ServerFolder_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_fillingFolders || ServerFolderBox.SelectedItem is not string choice) return;
        if (choice != BrowseItem)
        {
            SetServerFolder(choice);
            return;
        }

        var picker = WindowHelper.WithOwner(new Windows.Storage.Pickers.FolderPicker
        {
            SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.DocumentsLibrary,
        });
        picker.FileTypeFilter.Add("*");
        var folder = await picker.PickSingleFolderAsync();
        var listed = ServerFolderBox.Items.OfType<string>().Where(i => i != BrowseItem).ToList();
        if (folder is null)
        {
            FillServerFolders(listed, _services.Settings.ServerFolder); // back to the folder in use
            return;
        }
        // A HoloRepository checkout's root works too: its server is in src\server.
        string path = LocalServer.IsServerFolder(folder.Path) ? folder.Path : Path.Combine(folder.Path, "src", "server");
        if (!LocalServer.IsServerFolder(path)) path = folder.Path;
        FillServerFolders(listed, path);
        SetServerFolder(path);
    }

    private void SetServerFolder(string folder, string? note = null)
    {
        _services.Settings.ServerFolder = folder;
        _services.Settings.Save();
        bool valid = LocalServer.IsServerFolder(folder);
        ServerFolderNote.Text = !valid
            ? "That folder does not hold the HoloRepository server (it needs pyproject.toml and src/holo/main.py)."
            : note ?? string.Empty;
        ServerFolderNote.Visibility = ServerFolderNote.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        _ = UpdateLocalServerAsync();
    }

    // ---- Server on this computer: Start server / Stop server --------------------------------------

    /// <summary>Shows whether the server on this computer is running and which of Start / Stop apply.</summary>
    private async Task UpdateLocalServerAsync()
    {
        var server = _services.Server;
        if (server.WhyNotStartable is { } reason)
        {
            // A server the app started keeps its Stop button whatever the address or folder now say.
            LocalServerText.Text = server.IsStartedByApp
                ? $"Running at {server.StartedAddress} (started here). A new one cannot be started from here: {reason}."
                : $"The server cannot be started from here: {reason}.";
            StartServerButton.IsEnabled = false;
            StopServerButton.IsEnabled = server.IsStartedByApp;
            return;
        }
        bool running = await server.IsRunningAsync();
        LocalServerText.Text = running
            ? server.IsStartedByApp
                ? "Running (started here). It stops when you press Stop server or close the app."
                : "Running (started outside this app)."
            : "Not running. Start server starts it in the background (it is ready in about a minute) and connects to it.";
        StartServerButton.IsEnabled = !running;
        StopServerButton.IsEnabled = server.IsStartedByApp;
    }

    private async void StartServer_Click(object sender, RoutedEventArgs e)
    {
        StartServerButton.IsEnabled = StopServerButton.IsEnabled = false;
        LocalServerProgress.IsActive = true;
        LocalServerText.Text = "Starting the server… This can take up to a minute.";
        try
        {
            await _services.Server.StartAsync();
            await _services.ConnectAsync(); // use it for Find organs straight away
            UpdateServer();
            await UpdateLocalServerAsync();
        }
        catch (Exception ex) when (ex is InvalidOperationException or TimeoutException or HttpRequestException or HoloRepositoryApiException)
        {
            LocalServerText.Text = $"Could not start the server: {ex.Message}";
            StartServerButton.IsEnabled = true;
            StopServerButton.IsEnabled = _services.Server.IsStartedByApp;
        }
        finally
        {
            LocalServerProgress.IsActive = false;
        }
    }

    private async void StopServer_Click(object sender, RoutedEventArgs e)
    {
        StartServerButton.IsEnabled = StopServerButton.IsEnabled = false;
        LocalServerProgress.IsActive = true;
        LocalServerText.Text = "Stopping the server…";
        try
        {
            await _services.Server.StopAsync();
        }
        finally
        {
            LocalServerProgress.IsActive = false;
            await UpdateLocalServerAsync();
        }
    }
}
