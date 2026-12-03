using System.Net.Http;
using HoloRepository.App.Services;
using HoloRepository.Core.Daemon;
using HoloRepository.Core.Segmentation;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace HoloRepository.App.Pages;

public sealed partial class SettingsPage : Page
{
    private static readonly string[] Themes = ["Dark", "Light", "Default"];
    private readonly AppServices _services = AppServices.Current;
    private bool _loading = true;

    public SettingsPage()
    {
        InitializeComponent();
        var s = _services.Settings;

        ThemeButtons.SelectedIndex = Math.Max(0, Array.IndexOf(Themes, s.Theme));
        foreach (var b in Enum.GetValues<ComputeBackend>()) BackendBox.Items.Add(b.DisplayName());
        BackendBox.SelectedIndex = (int)s.Backend;
        EndpointBox.Text = s.DaemonEndpoint;
        ServerBox.Text = s.ServerAddress;
        DisplayNameBox.Text = s.DisplayName;
        TechnicalToggle.IsOn = s.ShowTechnicalDetails;
        TechnicalPanel.Visibility = _services.TechnicalVisibility;

        var version = typeof(App).Assembly.GetName().Version;
        VersionText.Text = $"HoloRepository for Windows {version?.ToString(3)}";
        UpdateServer();
        _ = LoadServerFoldersAsync();
        _ = UpdateLocalServerAsync();
        _loading = false;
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

    private void TechnicalToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        _services.ShowTechnicalDetails = TechnicalToggle.IsOn;
        TechnicalPanel.Visibility = _services.TechnicalVisibility;
    }

    private void Theme_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || ThemeButtons.SelectedIndex < 0) return;
        _services.Settings.Theme = Themes[ThemeButtons.SelectedIndex];
        _services.Settings.Save();
        WindowHelper.ApplyThemeEverywhere(_services.Settings.Theme);
    }

    private void Backend_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || BackendBox.SelectedIndex < 0) return;
        _services.Settings.Backend = (ComputeBackend)BackendBox.SelectedIndex;
        _services.Daemon.PreferredBackend = _services.Settings.Backend;
        _services.Settings.Save();
    }

    private void Endpoint_LostFocus(object sender, RoutedEventArgs e)
    {
        _services.Settings.DaemonEndpoint = EndpointBox.Text.Trim();
        _services.Settings.Save();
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
    }

    private void DisplayName_LostFocus(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(DisplayNameBox.Text)) return;
        _services.Settings.DisplayName = DisplayNameBox.Text.Trim();
        _services.Settings.Save();
    }
}
