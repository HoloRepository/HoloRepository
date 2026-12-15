using HoloRepository.App.Services;
using HoloRepository.Core.Imaging;
using HoloRepository.Core.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media.Imaging;
using System.IO;

namespace HoloRepository.App.Controls;

/// <summary>Shows the 3D render; left-drag or one finger rotates, the wheel or two fingers zoom. Rendering itself is done by the daemon.</summary>
public sealed partial class VolumeViewport : UserControl
{
    private WriteableBitmap? _bitmap;
    private RenderedImage? _image;
    private Windows.Foundation.Point? _dragOrigin;
    private readonly TouchGesture _touch = new();

    private TaskCompletionSource<bool>? _niivueReady;
    private TaskCompletionSource<string>? _niivueLoad;
    // Each load gets its own id, which the page echoes back, so a late answer from an earlier load is ignored.
    private int _niivueLoadId;
    private bool _webViewSetUp;

    public VolumeViewport()
    {
        InitializeComponent();
    }

    // ---- NiiVue (GPU) view ----------------------------------------------------------------------

    public bool IsNiiVueShown => NiiVueWeb.Visibility == Visibility.Visible;

    /// <summary>
    /// Shows the scene in NiiVue (WebGL 2 in WebView2) instead of the CPU render.
    /// Returns null on success, or a message describing why the view could not be shown; on failure the CPU view is
    /// shown again, so the panel is never left blank.
    /// </summary>
    public async Task<string?> ShowNiiVueAsync(NiiVueSceneDescription scene, string urlPrefix, bool allowDevTools)
    {
        NiiVueWeb.Visibility = Visibility.Visible;
        RenderImage.Visibility = InfoBadge.Visibility = EmptyText.Visibility = Visibility.Collapsed;
        NiiVueStatus.Visibility = Visibility.Visible;
        NiiVueStatusText.Text = "Preparing 3D view…";
        string? error;
        try
        {
            await EnsureNiiVueAsync(allowDevTools);
            int id = ++_niivueLoadId;
            var load = new TaskCompletionSource<string>();
            _niivueLoad = load;
            string prefix = System.Text.Json.JsonSerializer.Serialize(urlPrefix);
            await NiiVueWeb.ExecuteScriptAsync($"holo.load({scene.ToJson()}, {prefix}, {id})");
            string result = await load.Task.WaitAsync(TimeSpan.FromMinutes(2));
            error = result == "loaded" ? null : result;
        }
        catch (TimeoutException)
        {
            error = "The 3D view took too long to load.";
        }
        catch (Exception ex)
        {
            error = ex.Message;
        }
        finally
        {
            NiiVueStatus.Visibility = Visibility.Collapsed;
        }
        if (error is not null) HideNiiVue();
        return error;
    }

    public async Task SetNiiVueWindowAsync(double min, double max)
    {
        if (!IsNiiVueShown || _niivueReady?.Task.IsCompletedSuccessfully != true) return;
        await NiiVueWeb.ExecuteScriptAsync(FormattableString.Invariant($"holo.setWindow({min}, {max})"));
    }

    /// <summary>Hides these labels' surfaces and overlay in the loaded NiiVue scene (and shows every other label).</summary>
    public Task SetNiiVueHiddenAsync(IEnumerable<byte> labels) => RunNiiVueAsync($"holo.setHidden([{string.Join(',', labels)}])");

    /// <summary>What the NiiVue pane shows: the organ surfaces in 3D, or the scan's three planes with the labels.</summary>
    public Task SetNiiVueModeAsync(bool slices) => RunNiiVueAsync(slices ? "holo.setMode('slices')" : "holo.setMode('3d')");

    public Task SetNiiVueLabelOpacityAsync(double value) => RunNiiVueAsync(FormattableString.Invariant($"holo.setLabelOpacity({value})"));

    /// <summary>Organ surfaces with the tissue textures (true) or in flat colours (false).</summary>
    public Task SetNiiVueTexturedAsync(bool textured) => RunNiiVueAsync(textured ? "holo.setStyle('textured')" : "holo.setStyle('coloured')");

    public Task SetNiiVueMeshOpacityAsync(double value) => RunNiiVueAsync(FormattableString.Invariant($"holo.setMeshOpacity({value})"));

    /// <summary>Each organ's own opacity in 3D (0-1, by label); organs left out are drawn solid.</summary>
    public Task SetNiiVueOrganOpacityAsync(IReadOnlyDictionary<byte, double> opacity) =>
        RunNiiVueAsync("holo.setOrganOpacity({" + string.Join(',', opacity.Select(kv => FormattableString.Invariant($"\"{kv.Key}\":{kv.Value}"))) + "})");

    /// <summary>An organ was clicked in the 3D view (its label), or empty space (0).</summary>
    public event EventHandler<byte>? OrganClicked;

    /// <summary>Runs a call on the NiiVue page when it is ready; settings made before then are applied by the page on load.</summary>
    private async Task RunNiiVueAsync(string script)
    {
        if (_niivueReady?.Task.IsCompletedSuccessfully != true) return;
        await NiiVueWeb.ExecuteScriptAsync(script);
    }

    /// <summary>Returns to the CPU-rendered 3D view.</summary>
    public void HideNiiVue()
    {
        NiiVueWeb.Visibility = NiiVueStatus.Visibility = Visibility.Collapsed;
        RenderImage.Visibility = Visibility.Visible;
        if (_image is null) EmptyText.Visibility = Visibility.Visible;
    }

    /// <summary>
    /// Raised when the NiiVue page stopped drawing: its page or GPU process ended, or WebGL lost its context (e.g. the
    /// GPU ran out of memory or was reset). The page is reloaded; the owner shows its scene again.
    /// </summary>
    public event EventHandler<string>? NiiVueCrashed;

    /// <summary>
    /// Starts the NiiVue page once and waits until it is ready. A failed or timed-out start is forgotten, so the
    /// next use tries again instead of waiting for ever.
    /// </summary>
    private async Task EnsureNiiVueAsync(bool allowDevTools)
    {
        var ready = _niivueReady;
        if (ready is not null)
        {
            try
            {
                await ready.Task.WaitAsync(TimeSpan.FromSeconds(45));
                return;
            }
            catch
            {
                if (_niivueReady == ready) _niivueReady = null;
                throw;
            }
        }

        ready = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        _niivueReady = ready;
        try
        {
            if (_webViewSetUp)
            {
                // A previous start failed after the WebView itself was created: load a fresh page, which says "ready" again.
                NiiVueWeb.CoreWebView2.Navigate(NiiVueHost.PageUri.ToString());
            }
            else
            {
                await Task.Run(NiiVueHost.PrepareAssets);
                var environment = await Microsoft.Web.WebView2.Core.CoreWebView2Environment.CreateWithOptionsAsync(
                    null, NiiVueHost.UserDataFolder, new Microsoft.Web.WebView2.Core.CoreWebView2EnvironmentOptions());
                await NiiVueWeb.EnsureCoreWebView2Async(environment);
                SetUpWebView(environment, allowDevTools);
                _webViewSetUp = true;
                NiiVueWeb.Source = NiiVueHost.PageUri;
            }
            await ready.Task.WaitAsync(TimeSpan.FromSeconds(30));
        }
        catch (Exception ex)
        {
            ready.TrySetException(ex);
            if (_niivueReady == ready) _niivueReady = null;
            throw;
        }
    }

    private void SetUpWebView(Microsoft.Web.WebView2.Core.CoreWebView2Environment environment, bool allowDevTools)
    {
        var core = NiiVueWeb.CoreWebView2;
        // Serve https://holo.niivue/ from the local NiiVue folder by answering the requests here. (WebView2's own
        // folder mapping stopped resolving the host in runtime 158, leaving "can't reach this page".)
        core.AddWebResourceRequestedFilter($"https://{NiiVueHost.HostName}/*", Microsoft.Web.WebView2.Core.CoreWebView2WebResourceContext.All);
        core.WebResourceRequested += (_, e) =>
        {
            var file = NiiVueHost.FileFor(new Uri(e.Request.Uri));
            e.Response = file is null
                ? environment.CreateWebResourceResponse(null, 404, "Not Found", "")
                : environment.CreateWebResourceResponse(File.OpenRead(file).AsRandomAccessStream(), 200, "OK",
                    $"Content-Type: {NiiVueHost.ContentType(file)}\nCache-Control: no-store");
        };
        core.Settings.AreDevToolsEnabled = allowDevTools;
        core.Settings.AreDefaultContextMenusEnabled = false;
        core.Settings.IsStatusBarEnabled = false;
        core.Settings.IsZoomControlEnabled = false;
        // Stay on the bundled page: never navigate anywhere else.
        core.NavigationStarting += (_, e) =>
        {
            if (!e.Uri.StartsWith($"https://{NiiVueHost.HostName}/", StringComparison.OrdinalIgnoreCase)) e.Cancel = true;
        };
        core.NewWindowRequested += (_, e) => e.Handled = true;
        core.WebMessageReceived += (_, e) => OnNiiVueMessage(e.TryGetWebMessageAsString());
        // The page's own process, or the GPU process it draws with, ended (the white page with a sad face).
        core.ProcessFailed += (_, e) => OnNiiVueCrashed(e.ProcessFailedKind.ToString());
    }

    /// <summary>
    /// Messages from the page: "ready", "failed:&lt;reason&gt;" (the page could not start), "contextlost" (WebGL
    /// stopped), "loaded:&lt;id&gt;" or "error:&lt;id&gt;:&lt;reason&gt;" for the load with that id, and
    /// "select:&lt;label&gt;" when an organ (or, with 0, empty space) is clicked in 3D.
    /// </summary>
    private void OnNiiVueMessage(string message)
    {
        if (message == "ready") _niivueReady?.TrySetResult(true);
        else if (message.StartsWith("select:", StringComparison.Ordinal))
        {
            if (byte.TryParse(message[7..], out byte label)) OrganClicked?.Invoke(this, label);
        }
        else if (message == "contextlost") OnNiiVueCrashed("WebGL context lost");
        else if (message.StartsWith("failed:", StringComparison.Ordinal))
            _niivueReady?.TrySetException(new InvalidOperationException(message[7..]));
        else if (message.StartsWith("loaded:", StringComparison.Ordinal))
        {
            if (int.TryParse(message[7..], out int id) && id == _niivueLoadId) _niivueLoad?.TrySetResult("loaded");
        }
        else if (message.StartsWith("error:", StringComparison.Ordinal))
        {
            string rest = message[6..];
            int colon = rest.IndexOf(':');
            if (colon > 0 && int.TryParse(rest[..colon], out int id) && id == _niivueLoadId)
                _niivueLoad?.TrySetResult(rest[(colon + 1)..]);
        }
    }

    /// <summary>Forgets the page (the next show loads it afresh), fails any load in progress and tells the owner.</summary>
    private void OnNiiVueCrashed(string reason)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            // One failure often arrives twice (the GPU process exits and the page loses its WebGL context): report it
            // once, until the page has been reloaded.
            if (_niivueReady is null && _niivueLoad is not { Task.IsCompleted: false }) return;
            _niivueReady = null;
            _niivueLoad?.TrySetResult($"the 3D view stopped ({reason})");
            NiiVueCrashed?.Invoke(this, reason);
        });
    }

    /// <summary>Raised while dragging with (delta yaw, delta pitch) in degrees.</summary>
    public event EventHandler<(double Yaw, double Pitch)>? Rotated;

    public event EventHandler? RotationFinished;

    public event EventHandler<double>? Zoomed;

    public string Title
    {
        get => TitleText.Text;
        set => TitleText.Text = value;
    }

    public bool IsDragging => _dragOrigin is not null;

    /// <summary>Edge length of the square drawing area, used to pick a render resolution.</summary>
    public double DisplaySize => Math.Max(1, Math.Min(Surface.ActualWidth, Surface.ActualHeight));

    public event EventHandler? FullScreenRequested;

    public bool IsFullScreen
    {
        get => FullScreenIcon.Glyph == "";
        set
        {
            FullScreenIcon.Glyph = value ? "" : "";
            ToolTipService.SetToolTip(FullScreenButton, value ? "Exit full screen (Esc)" : "Full screen");
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(FullScreenButton, value ? "Exit full screen" : "Full screen");
        }
    }

    private void FullScreen_Click(object sender, RoutedEventArgs e) => FullScreenRequested?.Invoke(this, EventArgs.Empty);

    private void Surface_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e) => FullScreenRequested?.Invoke(this, EventArgs.Empty);

    public void Show(RenderedImage image, string info)
    {
        _image = image;
        _bitmap = BitmapHelper.Write(image.Width, image.Height, image.Bgra, _bitmap);
        RenderImage.Source = _bitmap;
        InfoText.Text = info;
        InfoBadge.Visibility = string.IsNullOrEmpty(info) ? Visibility.Collapsed : Visibility.Visible;
        EmptyText.Visibility = Visibility.Collapsed;
        Layout();
    }

    public void Clear()
    {
        _image = null;
        RenderImage.Source = null;
        InfoText.Text = string.Empty;
        EmptyText.Visibility = Visibility.Visible;
    }

    private void Layout()
    {
        double size = DisplaySize;
        RenderImage.Width = RenderImage.Height = size;
    }

    private void Surface_SizeChanged(object sender, SizeChangedEventArgs e) => Layout();

    private void Surface_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(Surface);
        _dragOrigin = point.Position;
        if (e.Pointer.PointerDeviceType == Microsoft.UI.Input.PointerDeviceType.Touch) _touch.Down(point.PointerId, point.Position.X, point.Position.Y);
        Surface.CapturePointer(e.Pointer);
        e.Handled = true;
    }

    private void Surface_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (_dragOrigin is not Windows.Foundation.Point origin) return;
        var point = e.GetCurrentPoint(Surface);
        var p = point.Position;
        if (_touch.Active)
        {
            var change = _touch.Move(point.PointerId, p.X, p.Y);
            if (change.Fingers == 1) Rotated?.Invoke(this, (change.X * 0.5, change.Y * 0.5));
            else if (change.Zoom != 1) Zoomed?.Invoke(this, change.Zoom);
            return;
        }
        _dragOrigin = p;
        Rotated?.Invoke(this, ((p.X - origin.X) * 0.5, (p.Y - origin.Y) * 0.5));
    }

    private void Surface_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        _touch.Up(e.Pointer.PointerId);
        Surface.ReleasePointerCapture(e.Pointer);
        FinishDrag();
    }

    private void Surface_PointerCaptureLost(object sender, PointerRoutedEventArgs e)
    {
        _touch.Up(e.Pointer.PointerId);
        FinishDrag();
    }

    private void FinishDrag()
    {
        if (_dragOrigin is null || _touch.Active) return; // another finger is still down
        _dragOrigin = null;
        RotationFinished?.Invoke(this, EventArgs.Empty);
    }

    private void Surface_PointerWheelChanged(object sender, PointerRoutedEventArgs e)
    {
        int delta = e.GetCurrentPoint(Surface).Properties.MouseWheelDelta;
        Zoomed?.Invoke(this, delta > 0 ? 1.1 : 1 / 1.1);
        e.Handled = true;
    }
}
