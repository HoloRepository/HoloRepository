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
        ServerFolderBox.Text = s.ServerFolder;
        DisplayNameBox.Text = s.DisplayName;
        TechnicalToggle.IsOn = s.ShowTechnicalDetails;
        TechnicalPanel.Visibility = _services.TechnicalVisibility;

        var version = typeof(App).Assembly.GetName().Version;
        VersionText.Text = $"HoloRepository for Windows {version?.ToString(3)}";
        UpdateServer();
        _ = UpdateLocalServerAsync();
        _loading = false;
    }

    // ---- Server on this computer: Start server / Stop server --------------------------------------

    /// <summary>Shows whether the server on this computer is running and which of Start / Stop apply.</summary>
    private async Task UpdateLocalServerAsync()
    {
        var server = _services.Server;
        if (server.WhyNotStartable is { } reason)
        {
            LocalServerText.Text = $"The server cannot be started from here: {reason}. The folder is under Advanced (turn on Show technical details).";
            StartServerButton.IsEnabled = StopServerButton.IsEnabled = false;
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
        _services.Server.Stop();
        await Task.Delay(500);
        await UpdateLocalServerAsync();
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
        _services.Settings.ServerAddress = ServerBox.Text.Trim();
        _services.Settings.Save();
        _ = UpdateLocalServerAsync();
    }

    private void ServerFolder_LostFocus(object sender, RoutedEventArgs e)
    {
        string folder = ServerFolderBox.Text.Trim().Trim('"');
        _services.Settings.ServerFolder = folder;
        _services.Settings.Save();
        ServerFolderNote.Text = folder.Length == 0 || LocalServer.IsServerFolder(folder)
            ? "The server's folder (src/server in a HoloRepository checkout). With it and an address on this computer, Start server above starts it in the background; it stops with Stop server or when the app closes."
            : "That folder does not hold the HoloRepository server (it needs pyproject.toml and src\\holo\\main.py).";
        _ = UpdateLocalServerAsync();
    }

    private void DisplayName_LostFocus(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(DisplayNameBox.Text)) return;
        _services.Settings.DisplayName = DisplayNameBox.Text.Trim();
        _services.Settings.Save();
    }
}
