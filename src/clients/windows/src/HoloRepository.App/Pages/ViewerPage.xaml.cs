using HoloRepository.App.Controls;
using HoloRepository.App.Services;
using HoloRepository.Core.Imaging;
using HoloRepository.Core.Segmentation;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;
using System.ComponentModel;
using System.Globalization;
using Windows.UI;

namespace HoloRepository.App.Pages;

/// <summary>Row shown in the organs list.</summary>
public sealed class StructureRow(SegmentedStructure structure, bool visible, double opacity) : INotifyPropertyChanged
{
    private static readonly SolidColorBrush SelectedBrush = new(Color.FromArgb(56, 0x4F, 0xD1, 0xD9));
    private static readonly SolidColorBrush NoBrush = new(Colors.Transparent);
    private bool _isVisible = visible;
    private bool _isSelected;
    private double _opacity = opacity;

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>True while the row itself is telling its bindings about a change (not the user moving a slider).</summary>
    public bool Updating { get; private set; }

    public byte Label => structure.Label;
    public string Name => structure.Name;
    public string VolumeText => structure.VoxelCount > 0 ? structure.VolumeText : string.Empty;
    public string VolumeTip => structure.VolumeFromServer ? "Volume measured by the HoloRepository server" : "Volume counted on this computer";
    public SolidColorBrush Brush { get; } = new(Color.FromArgb(255, structure.Colour.R, structure.Colour.G, structure.Colour.B));

    public bool IsVisible
    {
        get => _isVisible;
        set => Set(ref _isVisible, value, nameof(IsVisible));
    }

    /// <summary>Picked in the 3D view: the row is highlighted.</summary>
    public bool IsSelected
    {
        get => _isSelected;
        set
        {
            if (Set(ref _isSelected, value, nameof(IsSelected))) Raise(nameof(Background));
        }
    }

    public SolidColorBrush Background => _isSelected ? SelectedBrush : NoBrush;

    /// <summary>How solid the organ is drawn in 3D, 0-100 (%).</summary>
    public double Opacity
    {
        get => _opacity;
        set
        {
            if (Set(ref _opacity, Math.Clamp(value, 0, 100), nameof(Opacity))) Raise(nameof(OpacityText));
        }
    }

    public string OpacityText => $"{_opacity:0}%";

    private bool Set<T>(ref T field, T value, string name)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        Raise(name);
        return true;
    }

    private void Raise(string name)
    {
        Updating = true;
        try { PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name)); }
        finally { Updating = false; }
    }
}

/// <summary>
/// A group in the organs list (e.g. Bones): one tick box and one opacity slider for the whole group, expanded to set
/// its subgroups (e.g. Ribs) and single organs.
/// </summary>
public sealed class StructureGroupRow : INotifyPropertyChanged
{
    private bool _isExpanded;

    public StructureGroupRow(StructureGroup group, ISet<byte> hidden, IReadOnlyDictionary<byte, double> opacity)
        : this(group, group.Structures.ToDictionary(s => s.Label,
            s => new StructureRow(s, !hidden.Contains(s.Label), 100 * opacity.GetValueOrDefault(s.Label, 1))))
    {
    }

    // A subgroup shares its organs' rows with the group it is in, so a change to one shows in both.
    private StructureGroupRow(StructureGroup group, IReadOnlyDictionary<byte, StructureRow> rows)
    {
        Name = group.Name;
        Rows = group.Structures.Select(s => rows[s.Label]).ToList();
        Subgroups = group.Subgroups.Select(g => new StructureGroupRow(g, rows)).ToList();
        SingleRows = Rows.Except(Subgroups.SelectMany(g => g.Rows)).ToList();
        foreach (var row in Rows)
            row.PropertyChanged += (_, e) =>
            {
                if (e.PropertyName == nameof(StructureRow.Opacity)) Raise(nameof(Opacity), nameof(OpacityText));
            };
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>True while the group is telling its bindings about a change (not the user moving its slider).</summary>
    public bool Updating { get; private set; }

    public string Name { get; }

    /// <summary>Every organ in the group, its subgroups' included.</summary>
    public IReadOnlyList<StructureRow> Rows { get; }
    public IReadOnlyList<StructureGroupRow> Subgroups { get; }

    /// <summary>The organs listed under the subgroups, in none of them.</summary>
    public IReadOnlyList<StructureRow> SingleRows { get; }
    public string CountText => Rows.Count.ToString(CultureInfo.CurrentCulture);

    /// <summary>Ticked when every organ is shown, cleared when none is, and in between otherwise.</summary>
    public bool? State => Rows.All(r => r.IsVisible) ? true : Rows.Any(r => r.IsVisible) ? null : false;

    public bool IsExpanded
    {
        get => _isExpanded;
        set
        {
            if (_isExpanded == value) return;
            _isExpanded = value;
            Raise(nameof(IsExpanded));
        }
    }

    /// <summary>The organs' opacity when they agree (their average otherwise); setting it sets every organ's.</summary>
    public double Opacity => Rows.Count == 0 ? 100 : Rows.Average(r => r.Opacity);

    /// <summary>"70%", or "Mixed" once the group's organs differ.</summary>
    public string OpacityText => Rows.Select(r => r.Opacity).Distinct().Count() > 1 ? "Mixed" : $"{Opacity:0}%";

    /// <summary>Takes the shown and hidden organs from <paramref name="hidden"/>.</summary>
    public void Sync(ISet<byte> hidden)
    {
        foreach (var row in Rows) row.IsVisible = !hidden.Contains(row.Label);
        Raise(nameof(State));
        foreach (var subgroup in Subgroups) subgroup.Sync(hidden);
    }

    private void Raise(params string[] names)
    {
        Updating = true;
        try
        {
            foreach (string name in names) PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
        }
        finally { Updating = false; }
    }
}

/// <summary>
/// Multi-planar + 3D workspace.
/// </summary>
public sealed partial class ViewerPage : Page
{
    private static readonly (string Name, WindowLevel Window, RenderMode Mode)[] RenderModes =
    [
        ("Volume", new WindowLevel(300, 1000), RenderMode.Composite),
        ("Bone", new WindowLevel(700, 1000), RenderMode.Composite),
        ("MIP", new WindowLevel(150, 1400), RenderMode.MaximumIntensity),
    ];

    private readonly AppServices _services = AppServices.Current;
    private readonly Dictionary<SlicePlane, SliceViewport> _views;
    private readonly Dictionary<SlicePlane, int> _index = new();
    private readonly Dictionary<SlicePlane, int> _requestVersion = new();
    private readonly HashSet<byte> _hiddenStructures = new();
    private readonly Dictionary<byte, double> _organOpacity = new(); // each organ's own opacity in 3D, 0-1 (1 when absent)
    private bool _organOpacityPending;
    private readonly Dictionary<FrameworkElement, (int Row, int Column)> _homeCells;

    private string? _seriesId;
    private Volume? _geometry;
    private WindowLevel _window = WindowLevel.Lung;
    private int _renderMode;
    private double _yaw = 25, _pitch = 12, _zoom = 1.35;
    private bool _rendering, _renderAgain, _subscribed;
    private CancellationTokenSource? _segmentCts;
    private FrameworkElement? _fullScreenView;
    private WindowLevel? _defaultWindow;
    private bool _isCt = true;

    public ViewerPage()
    {
        InitializeComponent();
        _views = new()
        {
            [SlicePlane.Axial] = AxialView,
            [SlicePlane.Coronal] = CoronalView,
            [SlicePlane.Sagittal] = SagittalView,
        };
        _homeCells = new()
        {
            [AxialView] = (0, 0),
            [CoronalView] = (0, 1),
            [SagittalView] = (1, 0),
            [VolumeView] = (1, 1),
        };
        ApplyLayout(); // the 3D view on its own until Slices is chosen
        // The server viewer's starting values (set here: the sliders' XAML values did not reach the views).
        LabelOpacitySlider.Value = 0.5;
        MeshOpacitySlider.Value = 1;

        foreach (var (plane, view) in _views)
        {
            var p = plane;
            view.SliceScrolled += (_, delta) => Scroll(p, delta);
            view.WindowDragged += (_, d) => SetWindow(_window.Adjust(d.DeltaWidth, d.DeltaCentre));
            view.FullScreenRequested += (_, _) => ToggleFullScreen(view);
        }

        VolumeView.Rotated += (_, d) =>
        {
            _yaw = (_yaw + d.Yaw) % 360;
            _pitch = Math.Clamp(_pitch - d.Pitch, -89, 89);
            Request3D();
        };
        VolumeView.RotationFinished += (_, _) => Request3D();
        VolumeView.NiiVueCrashed += (_, reason) => OnNiiVueCrashed(reason);
        VolumeView.Zoomed += (_, factor) =>
        {
            _zoom = Math.Clamp(_zoom * factor, 0.6, 4);
            Request3D();
        };
        VolumeView.FullScreenRequested += (_, _) => ToggleFullScreen(VolumeView);
        VolumeView.OrganClicked += (_, label) => SelectStructure(label);

        // NiiVue renders on the GPU and keeps rotation smooth even with dozens of organ surfaces; the built-in
        // renderer is used if it cannot start on this computer.
        _renderMode = NiiVueMode;
        RenderBox.SelectedIndex = NiiVueMode;

        ApplyTechnicalDetails();
        Loaded += OnLoaded;
    }

    private bool Technical => _services.ShowTechnicalDetails;

    protected override async void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        await OpenSeriesAsync(_services.CurrentSeriesId);
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        if (_fullScreenView is not null) ExitFullScreen();
    }

    // The page is cached while other pages are shown, so it stays subscribed and keeps following the open scan.
    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        if (_subscribed) return;
        _subscribed = true;
        _services.CurrentSeriesChanged += Services_CurrentSeriesChanged;
        _services.TechnicalDetailsChanged += Services_TechnicalDetailsChanged;
        _services.SegmentationChanged += Services_SegmentationChanged;
    }

    private void Services_CurrentSeriesChanged(object? sender, EventArgs e) =>
        DispatcherQueue.TryEnqueue(async () => await OpenSeriesAsync(_services.CurrentSeriesId));

    private void Services_TechnicalDetailsChanged(object? sender, EventArgs e) => DispatcherQueue.TryEnqueue(async () =>
    {
        ApplyTechnicalDetails();
        UpdateSubtitle();
        RefreshSegmentationUi();
        await RefreshAllAsync();
    });

    private void Services_SegmentationChanged(object? sender, string seriesId) => DispatcherQueue.TryEnqueue(async () =>
    {
        if (seriesId != _seriesId) return;
        _hiddenStructures.Clear();
        _organOpacity.Clear();
        RefreshSegmentationUi();
        await RefreshAllAsync();
    });

    private void ApplyTechnicalDetails()
    {
        foreach (var (plane, view) in _views)
        {
            var p = plane;
            view.DescribePoint = (c, r) => Describe(p, c, r);
        }
    }

    private async Task OpenSeriesAsync(string? seriesId)
    {
        bool has = seriesId is not null && _services.Daemon.LoadedSeries.Any(s => s.Id == seriesId);
        NoSeriesPanel.Visibility = has ? Visibility.Collapsed : Visibility.Visible;
        ViewportGrid.Visibility = has ? Visibility.Visible : Visibility.Collapsed;
        FindOrgansButton.IsEnabled = has && _segmentCts is null;
        if (!has)
        {
            _seriesId = null;
            SeriesTitle.Text = "Viewer";
            SeriesSubtitle.Text = "No scan open";
            RefreshSegmentationUi();
            return;
        }
        if (seriesId == _seriesId) return;

        _seriesId = seriesId;
        _geometry = _services.Daemon.GetGeometry(seriesId!);
        _hiddenStructures.Clear();
        _organOpacity.Clear();
        var metadata = _services.Daemon.LoadedSeries.First(s => s.Id == seriesId).Metadata;
        _defaultWindow = metadata.DefaultWindow;
        _isCt = metadata.Modality == "CT";
        // HU-based 3D styles only make sense for CT; other modalities start in MIP with their own window.
        RenderBox.SelectedIndex = _renderMode == NiiVueMode ? NiiVueMode : _isCt ? Math.Min(_renderMode, 1) : 2;
        UpdateSubtitle();
        ResetView();
        RefreshSegmentationUi();
        await RefreshAllAsync();
    }

    private void UpdateSubtitle()
    {
        var info = _services.Daemon.LoadedSeries.FirstOrDefault(s => s.Id == _seriesId);
        if (info is null) return;
        var m = info.Metadata;
        SeriesTitle.Text = string.IsNullOrWhiteSpace(m.SeriesDescription) ? m.StudyDescription : m.SeriesDescription;
        string date = m.StudyDate is DateTime d ? $" · {d:dd MMM yyyy}" : string.Empty;
        SeriesSubtitle.Text = Technical
            ? $"{m.PatientDisplayName} · {m.PatientId} · {m.Modality} · {info.Dimensions} · {info.SpacingText}"
            : $"{m.PatientDisplayName} · {m.PatientId} · {m.Modality}{date}";
    }

    private void ResetView()
    {
        if (_geometry is null) return;
        foreach (var plane in _views.Keys) _index[plane] = MprSlicer.MiddleSlice(_geometry, plane);
        _yaw = 25;
        _pitch = 12;
        _zoom = 1.35;
        SetWindow(_defaultWindow ?? WindowLevel.Lung);
    }

    private async Task RefreshAllAsync()
    {
        await Task.WhenAll(_views.Keys.Select(RefreshPlaneAsync));
        Request3D();
    }

    private async Task RefreshPlaneAsync(SlicePlane plane)
    {
        if (_seriesId is null || _geometry is null) return;
        int version = _requestVersion[plane] = _requestVersion.GetValueOrDefault(plane) + 1;
        var slice = await _services.Daemon.GetSliceAsync(_seriesId, plane, _index[plane]);
        if (_requestVersion[plane] != version) return; // a newer request superseded this one

        var segmentation = _services.SegmentationFor(_seriesId);
        byte[]? labels = segmentation?.Labels is { } all ? MprSlicer.ExtractLabels(_geometry, all, plane, slice.Index) : null;
        _views[plane].LabelOpacity = LabelOpacitySlider.Value;
        _views[plane].Show(slice, _window, MprSlicer.SliceCount(_geometry, plane), Technical, labels,
            label => _hiddenStructures.Contains(label) ? null : segmentation?.ColourOf(label));
    }

    private void Scroll(SlicePlane plane, int delta)
    {
        if (_geometry is null) return;
        _index[plane] = Math.Clamp(_index[plane] + delta, 0, MprSlicer.SliceCount(_geometry, plane) - 1);
        _ = RefreshPlaneAsync(plane);
    }

    private void SetWindow(WindowLevel window)
    {
        _window = window;
        foreach (var plane in _views.Keys) _ = RefreshPlaneAsync(plane);
        _ = VolumeView.SetNiiVueWindowAsync(window.Lower, window.Upper); // NiiVue's slices follow the app's window
    }

    /// <summary>
    /// The readout under the cursor on a slice, as the server's viewer shows it: the organ there, plus the position and
    /// value when technical details are on.
    /// </summary>
    private string Describe(SlicePlane plane, double col, double row)
    {
        if (_geometry is null) return string.Empty;
        var p = MprSlicer.SliceToPoint(_geometry, plane, _index[plane], col, row);
        string organ = OrganAt(p) ?? string.Empty;
        if (!Technical) return organ;
        string text = $"{p.X:0},{p.Y:0},{p.Z:0} mm  {_geometry.SampleMm(p.X, p.Y, p.Z)} HU";
        return organ.Length > 0 ? $"{text} · {organ}" : text;
    }

    /// <summary>The name of the shown organ at a point (volume millimetres), or null.</summary>
    private string? OrganAt(Point3 p)
    {
        if (_geometry is null || _services.SegmentationFor(_seriesId) is not { Labels: { } labels } result) return null;
        var (x, y, z) = _geometry.MmToVoxel(p);
        byte label = labels[_geometry.IndexOf(x, y, z)];
        if (label == 0 || _hiddenStructures.Contains(label)) return null;
        return result.Structures.FirstOrDefault(s => s.Label == label)?.Name;
    }

    // ---- Layout: the 3D view alone, or the four panes ------------------------------------------

    private bool _singleView = true;

    private void Layout_Click(object sender, RoutedEventArgs e) => SetLayout(singleView: ReferenceEquals(sender, SingleViewButton));

    private void SetLayout(bool singleView)
    {
        _singleView = singleView;
        ApplyLayout();
        if (!singleView) _ = RefreshAllAsync(); // the slice views were not drawn while hidden
        else Request3D();
    }

    /// <summary>
    /// 3D: the 3D view fills the viewer (as the server's viewer shows a result). Slices: the axial, coronal and
    /// sagittal views come back beside it. Full screen keeps its own layout until it ends.
    /// </summary>
    private void ApplyLayout()
    {
        SingleViewButton.IsChecked = _singleView;
        FourPaneButton.IsChecked = !_singleView;
        if (_fullScreenView is not null) return;
        foreach (var view in _views.Values) view.Visibility = _singleView ? Visibility.Collapsed : Visibility.Visible;
        Grid.SetRow(VolumeView, _singleView ? 0 : 1);
        Grid.SetColumn(VolumeView, _singleView ? 0 : 1);
        Grid.SetRowSpan(VolumeView, _singleView ? 2 : 1);
        Grid.SetColumnSpan(VolumeView, _singleView ? 2 : 1);
    }

    // ---- 3D ----------------------------------------------------------------------------------

    /// <summary>Index of the NiiVue (GPU) entry in the 3D style list.</summary>
    private const int NiiVueMode = 3;

    private bool _niivueBusy, _niivueAgain;
    private string? _niivueKey;
    // The scene folder this window's NiiVue view is showing; deleted when a newer scene replaces it.
    private string? _niivueFolder;

    /// <summary>
    /// Shows the series, its organ overlay and surfaces in NiiVue (on the GPU). The scene is exported once per series
    /// and segmentation; showing or hiding organs is passed to NiiVue without exporting again, and camera changes are
    /// handled by NiiVue itself. If NiiVue cannot run here, the 3D view falls back to the built-in renderer.
    /// </summary>
    private async Task UpdateNiiVueAsync()
    {
        if (_seriesId is null || _geometry is null) return;
        if (_niivueBusy)
        {
            _niivueAgain = true;
            return;
        }

        _niivueBusy = true;
        try
        {
            do
            {
                _niivueAgain = false;
                var segmentation = _services.SegmentationFor(_seriesId);
                var hidden = _hiddenStructures.ToHashSet(); // the unticked organs
                // The scene holds the scan, the label map and every organ surface; the page shows the surfaces in its
                // 3D mesh mode (skipping the scan, which NiiVue would otherwise ray-cast every frame) and the scan with
                // the labels in its Slices mode, as the server's viewer does. Hiding organs needs no new scene.
                string key = $"{_seriesId}|{segmentation?.CompletedAt.UtcTicks}";
                if (key == _niivueKey && VolumeView.IsNiiVueShown)
                {
                    await VolumeView.SetNiiVueHiddenAsync(hidden);
                    continue;
                }

                // CT opens in the bone window in 3D when no organs are shown (skin and soft tissue turn transparent),
                // and in the app's current slice window on NiiVue's slices.
                var window = _isCt ? RenderModes[1].Window : _defaultWindow ?? _window;
                var sliceWindow = _window;
                var (folder, prefix) = NiiVueHost.NewScene();
                var geometry = _geometry;
                string? error;
                try
                {
                    var scene = await Task.Run(() => NiiVueSceneWriter.Write(folder, geometry, window, segmentation, hidden, sliceWindow: sliceWindow));
                    // The style may have changed while the scene was written: then it is not shown at all.
                    if (_renderMode != NiiVueMode)
                    {
                        NiiVueHost.ReleaseScene(folder);
                        break;
                    }
                    error = await VolumeView.ShowNiiVueAsync(scene, prefix, Technical);
                }
                catch
                {
                    NiiVueHost.ReleaseScene(folder);
                    throw;
                }

                if (_renderMode != NiiVueMode)
                {
                    // Changed while NiiVue was loading: the CPU render already started, so put it back on top.
                    VolumeView.HideNiiVue();
                    _niivueKey = null;
                    NiiVueHost.ReleaseScene(folder);
                    break;
                }
                if (error is null)
                {
                    _niivueKey = key;
                    NiiVueHost.ReleaseScene(_niivueFolder);
                    _niivueFolder = folder;
                    // Settings chosen before the page was ready.
                    await VolumeView.SetNiiVueTexturedAsync(TexturesButton.IsChecked == true);
                    await VolumeView.SetNiiVueLabelOpacityAsync(LabelOpacitySlider.Value);
                    await VolumeView.SetNiiVueMeshOpacityAsync(MeshOpacitySlider.Value);
                    await VolumeView.SetNiiVueOrganOpacityAsync(_organOpacity);
                    if (_niivueReloading) { _niivueReloading = false; ViewStatusText.Text = string.Empty; }
                }
                else if (error.StartsWith("the 3D view stopped", StringComparison.Ordinal) && !TooManyNiiVueCrashes())
                {
                    // The page crashed while loading: OnNiiVueCrashed asked for the scene again on a fresh page.
                    _niivueKey = null;
                    NiiVueHost.ReleaseScene(folder);
                    continue;
                }
                else
                {
                    NiiVueHost.ReleaseScene(folder);
                    ShowNiiVueFailure(error);
                    _niivueAgain = false;
                    break;
                }
            }
            while (_niivueAgain);
        }
        catch (Exception ex)
        {
            ShowNiiVueFailure(ex.Message);
        }
        finally
        {
            _niivueBusy = false;
        }
    }

    private readonly List<DateTime> _niivueCrashes = new();
    private bool _niivueReloading; // "Reloading the 3D view…" is shown until the scene is back

    /// <summary>Two NiiVue crashes within two minutes: stop reloading it and use the built-in 3D view.</summary>
    private bool TooManyNiiVueCrashes()
    {
        _niivueCrashes.RemoveAll(t => DateTime.UtcNow - t > TimeSpan.FromMinutes(2));
        return _niivueCrashes.Count >= 2;
    }

    /// <summary>
    /// NiiVue's page or GPU process stopped (e.g. the GPU ran out of memory). Show the scene again on a fresh page;
    /// after a second crash within two minutes, use the built-in 3D view instead of leaving the view blank.
    /// </summary>
    private void OnNiiVueCrashed(string reason)
    {
        _niivueKey = null;
        _niivueCrashes.Add(DateTime.UtcNow);
        if (TooManyNiiVueCrashes())
        {
            ViewStatusText.Text = Technical
                ? $"The detailed 3D view stopped twice ({reason}), so the built-in 3D view is used. The graphics card may be short of memory."
                : "The detailed 3D view stopped working, so a simpler one is used. Closing other programs may help.";
            if (_renderMode == NiiVueMode) RenderBox.SelectedIndex = 0;
            return;
        }
        ViewStatusText.Text = Technical ? $"The detailed 3D view stopped ({reason}); reloading it." : "Reloading the 3D view…";
        _niivueReloading = true;
        if (_renderMode == NiiVueMode) Request3D();
    }

    /// <summary>Reports a NiiVue failure and falls back to the CPU 3D style, so the panel still shows the scan.</summary>
    private void ShowNiiVueFailure(string error)
    {
        _niivueKey = null;
        VolumeView.HideNiiVue();
        ViewStatusText.Text = Technical
            ? $"NiiVue could not show the scan, so the built-in 3D view is used: {error}"
            : "The detailed 3D view could not be shown on this computer, so a simpler one is used.";
        if (_renderMode == NiiVueMode) RenderBox.SelectedIndex = 0; // the built-in renderer; RenderBox_SelectionChanged redraws
    }

    private async void Request3D()
    {
        if (_seriesId is null || _geometry is null) return;
        if (_renderMode == NiiVueMode)
        {
            await UpdateNiiVueAsync();
            return;
        }
        if (VolumeView.IsNiiVueShown)
        {
            VolumeView.HideNiiVue();
            _niivueKey = null;
        }
        if (_rendering)
        {
            _renderAgain = true;
            return;
        }

        _rendering = true;
        try
        {
            do
            {
                _renderAgain = false;
                // The NiiVue style was picked while this render ran: NiiVue takes over the panel.
                if (_renderMode == NiiVueMode) break;
                var (name, window, mode) = RenderModes[_renderMode];
                if (!_isCt && _defaultWindow is WindowLevel own) window = own;
                double scale = XamlRoot?.RasterizationScale ?? 1;
                int max = _fullScreenView == VolumeView ? 720 : 480;
                int size = VolumeView.IsDragging ? 180 : Math.Clamp((int)(VolumeView.DisplaySize * scale * 0.75), 200, max);
                var request = new VolumeRenderRequest(_yaw, _pitch, size, window, mode, _zoom);
                var image = await _services.Daemon.RenderVolumeAsync(_seriesId, request);

                var segmentation = _services.SegmentationFor(_seriesId);
                // Organ surfaces are drawn on the CPU here, which takes too long to keep up with a drag on a large
                // result: they are left out while dragging and drawn once the rotation stops.
                if (segmentation is not null && !VolumeView.IsDragging)
                {
                    var layers = segmentation.Structures
                        .Where(s => s.Mesh is not null && !_hiddenStructures.Contains(s.Label))
                        .Select(s => new MeshLayer(s.Mesh!, s.Colour with
                        {
                            Opacity = s.Colour.Opacity * MeshOpacitySlider.Value * _organOpacity.GetValueOrDefault(s.Label, 1),
                        }))
                        .ToList();
                    var geometry = _geometry;
                    await Task.Run(() => MeshRenderer.Composite(geometry, request, layers, image.Bgra));
                }

                if (_renderMode == NiiVueMode || VolumeView.IsNiiVueShown) break;
                string info = Technical ? $"{name} · {image.Elapsed.TotalMilliseconds:0} ms · {size}px · CPU" : string.Empty;
                VolumeView.Show(image, info);
            }
            while (_renderAgain);
        }
        catch (Exception ex)
        {
            ViewStatusText.Text = Technical ? $"3D render failed: {ex.Message}" : "The 3D view could not be drawn.";
        }
        finally
        {
            _rendering = false;
        }
    }

    // ---- Organ segmentation ------------------------------------------------------------------

    private async void FindOrgans_Click(object sender, RoutedEventArgs e)
    {
        if (_seriesId is null || _segmentCts is not null || _choosingOrgans) return;
        _choosingOrgans = true; // a second click while the server is asked must not open a second dialog
        try
        {
            await ChooseAndFindOrgansAsync(_seriesId);
        }
        finally
        {
            _choosingOrgans = false;
        }
    }

    private bool _choosingOrgans;

    private async Task ChooseAndFindOrgansAsync(string seriesId)
    {
        // The server is still working on this scan from an earlier request: wait for that job instead of sending it again.
        if (_services.PendingJobFor(seriesId) is { } pending)
        {
            var (resumeService, resumeLease) = _services.BeginSegmentation();
            using (resumeLease)
                await RunSegmentationAsync(pending.Model, pending.Addons, resumeService, pending.JobId, pending.EstimatedSince);
            return;
        }
        var secondary = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
        bool connected = _services.IsConnected;

        // An older server knows fewer add-ons, and refuses the scan if it's asked for one it doesn't know.
        IReadOnlySet<string>? known = null;
        var (asked, askedLease) = _services.BeginServerWork();
        using (askedLease)
            if (asked is not null) known = await asked.GetAddonIdsAsync();
        if (_seriesId != seriesId || XamlRoot is null) return; // another scan or page was opened meanwhile
        bool Offered(SegmentationAddonInfo addon) => connected && known?.Contains(addon.Id) != false;

        // The model: a choice only when the server offers more than one.
        var models = SegmentationModelInfo.All;
        var choices = new RadioButtons { Header = "What should be outlined?", SelectedIndex = 0 };
        foreach (var m in models) choices.Items.Add(m.DisplayName);
        var description = new TextBlock { Text = models[0].Description, TextWrapping = TextWrapping.Wrap, Foreground = secondary };
        choices.SelectionChanged += (_, _) =>
        {
            if (choices.SelectedIndex >= 0) description.Text = models[choices.SelectedIndex].Description;
        };
        var modelPanel = new StackPanel { Spacing = 4 };
        if (models.Count > 1)
        {
            modelPanel.Children.Add(choices);
        }
        else
        {
            modelPanel.Children.Add(new TextBlock { Text = "What will be outlined", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] });
            modelPanel.Children.Add(new TextBlock { Text = models[0].DisplayName });
        }
        modelPanel.Children.Add(description);

        // Optional add-ons: only the server can run them.
        var addonPanel = new StackPanel { Spacing = 2 };
        addonPanel.Children.Add(new TextBlock { Text = "Extra detail (optional)", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] });
        var addonBoxes = new List<(CheckBox Box, SegmentationAddonInfo Addon)>();
        void AddAddon(Panel panel, SegmentationAddonInfo addon)
        {
            var box = new CheckBox { Content = addon.DisplayName, IsEnabled = Offered(addon) };
            addonBoxes.Add((box, addon));
            panel.Children.Add(box);
            panel.Children.Add(new TextBlock
            {
                Text = addon.Description,
                TextWrapping = TextWrapping.Wrap,
                Foreground = secondary,
                Margin = new Thickness(28, -6, 0, 6),
                Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            });
        }
        foreach (var addon in SegmentationAddonInfo.All.Except(SegmentationAddonInfo.HeartAndVessels).Except(SegmentationAddonInfo.OtherStructures))
            AddAddon(addonPanel, addon);

        // The other add-ons are in groups, each under one box that ticks them all; opened, it picks single ones.
        void AddAddonGroup(string name, IReadOnlyList<SegmentationAddonInfo> addons)
        {
            var panel = new StackPanel { Spacing = 2 };
            foreach (var addon in addons) AddAddon(panel, addon);
            var boxes = addonBoxes.Where(a => addons.Contains(a.Addon) && Offered(a.Addon)).Select(a => a.Box).ToList();
            var all = new CheckBox { Content = name, IsEnabled = boxes.Count > 0 };
            var count = new TextBlock
            {
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = secondary,
                Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            };
            void ShowChoice()
            {
                int ticked = boxes.Count(b => b.IsChecked == true);
                all.IsChecked = ticked == 0 ? false : ticked == boxes.Count ? true : null;
                // Out of all of them, with any this server doesn't know.
                count.Text = ticked == 0 ? "None" : ticked == addons.Count ? "All" : $"{ticked} of {addons.Count}";
            }
            foreach (var box in boxes) box.Click += (_, _) => ShowChoice();
            all.Click += (_, _) =>
            {
                bool tick = boxes.Any(b => b.IsChecked != true);
                foreach (var box in boxes) box.IsChecked = tick;
                ShowChoice();
            };
            ShowChoice();
            var header = new Grid { ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } } };
            Grid.SetColumn(count, 1);
            header.Children.Add(all);
            header.Children.Add(count);
            addonPanel.Children.Add(new Expander
            {
                Header = header,
                Content = panel,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
            });
        }
        AddAddonGroup("Heart and blood vessels", SegmentationAddonInfo.HeartAndVessels);
        AddAddonGroup("Other structures", SegmentationAddonInfo.OtherStructures);
        if (!SegmentationAddonInfo.All.All(Offered))
            addonPanel.Children.Add(new TextBlock
            {
                Text = connected
                    ? "The greyed-out options need a newer HoloRepository server. Ask whoever runs it to update it."
                    : "Extra detail needs the HoloRepository server.",
                TextWrapping = TextWrapping.Wrap,
                Foreground = secondary,
                Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            });

        var source = new InfoBar
        {
            IsOpen = true,
            IsClosable = false,
            Severity = connected ? InfoBarSeverity.Informational : InfoBarSeverity.Warning,
            Title = connected ? "HoloRepository server" : "Offline demo",
            Message = connected
                ? "The scan is sent to your hospital's HoloRepository server for analysis. Results come back to this computer."
                : "You are not connected to the HoloRepository server, so a simple offline demo will be used instead of the hospital's models. Connect on the Server page.",
        };

        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = "Find organs",
            Content = new ScrollViewer { Content = new StackPanel { Spacing = 16, MinWidth = 420, Padding = new Thickness(0, 0, 16, 0), Children = { modelPanel, addonPanel, source } } },
            PrimaryButtonText = "Start",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary || choices.SelectedIndex < 0) return;
        var addons = addonBoxes.Where(a => a.Box.IsChecked == true).Select(a => a.Addon).ToList();
        var (service, lease) = _services.BeginSegmentation();
        using (lease)
            await RunSegmentationAsync(models[choices.SelectedIndex], addons, service);
    }

    private async Task RunSegmentationAsync(SegmentationModelInfo model, IReadOnlyList<SegmentationAddonInfo> addons,
        ISegmentationService service, string? resumeJobId = null, DateTimeOffset? resumeEstimatedSince = null)
    {
        if (_seriesId is null) return;
        string seriesId = _seriesId;
        var series = _services.GetLoadedSeries(seriesId);
        var server = _services.ConnectedServer;
        _segmentCts = new CancellationTokenSource();
        FindOrgansButton.IsEnabled = false;
        OrgansPanel.Visibility = Visibility.Visible;
        SegmentProgressPanel.Visibility = Visibility.Visible;
        SegmentProgressText.Text = "Starting…";
        ShowSegmentProgress(null, null);
        SegmentNoteText.Text = string.Empty;
        // Before the server has the scan, Cancel stops everything. Once it has accepted the job, the job runs on there
        // whatever this app does, so the action only stops waiting; the job id is kept so Find organs resumes it.
        CancelSegmentButton.Content = resumeJobId is null ? "Cancel" : "Stop waiting";
        string? jobId = resumeJobId;
        var estimatedSince = resumeEstimatedSince;
        var progress = new Progress<SegmentationProgress>(p =>
        {
            SegmentProgressText.Text = p.Message;
            ShowSegmentProgress(p.Fraction, p.Detail);
            bool newJob = p.JobId is not null && p.JobId != jobId;
            bool newEstimate = p.EstimatedSince is not null && p.EstimatedSince != estimatedSince;
            if (server is null || !(newJob || newEstimate)) return;
            if (newJob)
            {
                jobId = p.JobId;
                CancelSegmentButton.Content = "Stop waiting";
            }
            estimatedSince = p.EstimatedSince ?? estimatedSince;
            if (jobId is not null)
                _services.SetPendingJob(seriesId, new AppServices.PendingJob(jobId, server, model, addons, estimatedSince));
        });
        if (resumeJobId is not null && server is not null)
            _services.SetPendingJob(seriesId, new AppServices.PendingJob(resumeJobId, server, model, addons, estimatedSince));

        try
        {
            var request = new SegmentationRequest(seriesId, series, model, addons)
            {
                ResumeJobId = resumeJobId,
                ResumeEstimatedSince = resumeEstimatedSince,
            };
            var result = await service.SegmentAsync(request, progress, _segmentCts.Token);
            _services.SetPendingJob(seriesId, null);
            _services.SetSegmentation(result);
        }
        catch (OperationCanceledException) when (_segmentCts.IsCancellationRequested)
        {
            SegmentNoteText.Text = jobId is null
                ? "Cancelled."
                : "Stopped waiting. The server is still working on this scan; press Find organs to pick up the result.";
        }
        catch (TimeoutException) when (jobId is not null)
        {
            // This app stopped waiting, but the job still runs on the server: keep it so Find organs picks it up.
            SegmentNoteText.Text = "The server is taking longer than expected. It is still working on this scan; press Find organs to check again.";
        }
        catch (OperationCanceledException)
        {
            // Not the user: the request timed out.
            SegmentNoteText.Text = "Could not find organs. The server did not respond in time.";
        }
        catch (Exception ex)
        {
            // The job failed or is unknown to the server: the next Find organs starts a new one.
            _services.SetPendingJob(seriesId, null);
            SegmentNoteText.Text = $"Could not find organs. {RemoteSegmentationService.DescribeFailure(ex)}";
        }
        finally
        {
            _segmentCts.Dispose();
            _segmentCts = null;
            CancelSegmentButton.Content = "Cancel";
            SegmentProgressPanel.Visibility = Visibility.Collapsed;
            FindOrgansButton.IsEnabled = _seriesId is not null;
        }
    }

    /// <summary>
    /// The bar fills as the server's estimate allows (the time left, the scans ahead); with no estimate (preparing,
    /// uploading, the server still starting, downloading the results) it only shows that work is going on.
    /// </summary>
    private void ShowSegmentProgress(double? fraction, string? detail)
    {
        SegmentProgressBar.IsIndeterminate = fraction is null;
        if (fraction is double f) SegmentProgressBar.Value = f;
        SegmentTimeText.Text = detail ?? string.Empty;
        SegmentTimeText.Visibility = detail is null ? Visibility.Collapsed : Visibility.Visible;
    }

    private void CancelSegmentation_Click(object sender, RoutedEventArgs e) => _segmentCts?.Cancel();

    private void RefreshSegmentationUi()
    {
        var result = _services.SegmentationFor(_seriesId);
        if (result is null)
        {
            StructureList.ItemsSource = null;
            if (_segmentCts is null)
            {
                OrgansPanel.Visibility = Visibility.Collapsed;
                SegmentNoteText.Text = string.Empty;
            }
            return;
        }

        OrgansPanel.Visibility = Visibility.Visible;
        var groups = StructureGroups.Arrange(result.Structures).Select(g => new StructureGroupRow(g, _hiddenStructures, _organOpacity)).ToList();
        if (groups.Count > 0) groups[0].IsExpanded = true; // as the server's viewer opens its list
        StructureList.ItemsSource = groups;
        UpdateShowHideAll();
        string header = $"{result.Description} · {result.Source} · {result.CompletedAt.ToLocalTime():HH:mm}";
        if (Technical)
        {
            header += $" · model {result.Model.Id}";
            if (result.Addons.Count > 0) header += $" · add-ons {string.Join(", ", result.Addons.Select(a => a.Id))}";
        }
        SegmentNoteText.Text = string.IsNullOrEmpty(result.Note) ? header : $"{header}\n{result.Note}";
    }

    /// <summary>A subgroup is drawn as a group is. Set here because a template can't refer to itself.</summary>
    private void Subgroups_Loading(FrameworkElement sender, object args) =>
        ((ItemsControl)sender).ItemTemplate = (DataTemplate)Resources["StructureGroupTemplate"];

    private async void StructureCheck_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not CheckBox { Tag: byte label } box) return;
        if (box.IsChecked == true) _hiddenStructures.Remove(label);
        else _hiddenStructures.Add(label);
        SyncStructureRows();
        await RefreshAllAsync();
    }

    /// <summary>A group's tick box: shows the whole group unless all of it is shown, which hides it.</summary>
    private async void GroupCheck_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not CheckBox { Tag: StructureGroupRow group }) return;
        bool show = group.State != true;
        foreach (var row in group.Rows)
        {
            if (show) _hiddenStructures.Remove(row.Label);
            else _hiddenStructures.Add(row.Label);
        }
        SyncStructureRows();
        await RefreshAllAsync();
    }

    // ---- Per-organ opacity and selection (as in the server's viewer) -----------------------------------

    /// <summary>An organ's opacity slider, moved by the user.</summary>
    private void OrganOpacity_ValueChanged(object sender, Microsoft.UI.Xaml.Controls.Primitives.RangeBaseValueChangedEventArgs e)
    {
        if (sender is not Slider { Tag: StructureRow row } slider || !ByUser(slider) || row.Updating || row.Opacity == e.NewValue) return;
        row.Opacity = e.NewValue;
        SetOrganOpacity(row);
        PushOrganOpacity();
    }

    /// <summary>A group's opacity slider, moved by the user: sets every organ in the group.</summary>
    private void GroupOpacity_ValueChanged(object sender, Microsoft.UI.Xaml.Controls.Primitives.RangeBaseValueChangedEventArgs e)
    {
        if (sender is not Slider { Tag: StructureGroupRow group } slider || !ByUser(slider) || group.Updating) return;
        foreach (var row in group.Rows)
        {
            row.Opacity = e.NewValue;
            SetOrganOpacity(row);
        }
        PushOrganOpacity();
    }

    /// <summary>
    /// The slider is in use (it takes focus when dragged, clicked or moved with the keys). A slider also reports a change
    /// when the list is built or its organs change, which must not set a "Mixed" group to one value.
    /// </summary>
    private static bool ByUser(Slider slider) => slider.FocusState != FocusState.Unfocused;

    private void SetOrganOpacity(StructureRow row)
    {
        if (row.Opacity >= 100) _organOpacity.Remove(row.Label);
        else _organOpacity[row.Label] = row.Opacity / 100;
    }

    /// <summary>Sends the organs' opacities to 3D once per batch of slider moves.</summary>
    private void PushOrganOpacity()
    {
        if (_organOpacityPending) return;
        _organOpacityPending = true;
        DispatcherQueue.TryEnqueue(async () =>
        {
            _organOpacityPending = false;
            if (VolumeView.IsNiiVueShown) await VolumeView.SetNiiVueOrganOpacityAsync(_organOpacity.ToDictionary());
            else Request3D();
        });
    }

    /// <summary>
    /// An organ clicked in 3D: its row is highlighted, its group (and subgroup) opened and the list scrolled to it. Clicking empty
    /// space clears the highlight.
    /// </summary>
    private void SelectStructure(byte label)
    {
        if (StructureList.ItemsSource is not IEnumerable<StructureGroupRow> groups) return;
        foreach (var group in groups)
        {
            foreach (var row in group.Rows) row.IsSelected = row.Label == label;
            foreach (var holder in group.Subgroups.Prepend(group))
                if (holder.Rows.Any(r => r.IsSelected)) holder.IsExpanded = true;
        }
        if (label == 0 || OrgansPanel.Visibility != Visibility.Visible) return;
        // Once the opened group has laid out its rows.
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            StructureList.UpdateLayout();
            if (FindRow(StructureList, label) is { } element)
                element.StartBringIntoView(new BringIntoViewOptions { VerticalAlignmentRatio = 0.4, AnimationDesired = true });
        });
    }

    /// <summary>The organ's row (its tick box) in the list, if it is shown.</summary>
    private static FrameworkElement? FindRow(DependencyObject parent, byte label)
    {
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
        {
            var child = VisualTreeHelper.GetChild(parent, i);
            if (child is CheckBox { Tag: byte tag } box && tag == label && box.ActualHeight > 0) return box;
            if (FindRow(child, label) is { } found) return found;
        }
        return null;
    }

    /// <summary>Brings the organ and group tick boxes in line with the hidden organs, keeping open groups open.</summary>
    private void SyncStructureRows()
    {
        foreach (var group in StructureList.ItemsSource as IEnumerable<StructureGroupRow> ?? []) group.Sync(_hiddenStructures);
        UpdateShowHideAll();
    }

    private void UpdateShowHideAll()
    {
        var structures = _services.SegmentationFor(_seriesId)?.Structures ?? [];
        bool several = structures.Count > 1;
        ShowAllButton.Visibility = several && _hiddenStructures.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        HideAllButton.Visibility = several && structures.Any(s => !_hiddenStructures.Contains(s.Label)) ? Visibility.Visible : Visibility.Collapsed;
        ResetOrgansButton.Visibility = several ? Visibility.Visible : Visibility.Collapsed;
        ViewControls.Visibility = structures.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        SurfaceStylePanel.Visibility = _services.SegmentationFor(_seriesId)?.TexturedSurfaces == true ? Visibility.Visible : Visibility.Collapsed;
    }

    // ---- View controls (as in the server's viewer) ---------------------------------------------

    /// <summary>Textures or Colours: how organ surfaces are drawn in 3D.</summary>
    private async void SurfaceStyle_Click(object sender, RoutedEventArgs e)
    {
        bool textured = ReferenceEquals(sender, TexturesButton);
        TexturesButton.IsChecked = textured;
        ColoursButton.IsChecked = !textured;
        await VolumeView.SetNiiVueTexturedAsync(textured);
    }

    /// <summary>Labels: how strongly organs are drawn over the scan on the slices.</summary>
    private async void LabelOpacity_ValueChanged(object sender, Microsoft.UI.Xaml.Controls.Primitives.RangeBaseValueChangedEventArgs e)
    {
        if (_views is null) return;
        foreach (var plane in _views.Keys) _ = RefreshPlaneAsync(plane); // each view takes the slider's value
        await VolumeView.SetNiiVueLabelOpacityAsync(e.NewValue);
    }

    /// <summary>Mesh: how solid the organ surfaces are in 3D.</summary>
    private async void MeshOpacity_ValueChanged(object sender, Microsoft.UI.Xaml.Controls.Primitives.RangeBaseValueChangedEventArgs e)
    {
        if (_views is null) return;
        if (VolumeView.IsNiiVueShown) await VolumeView.SetNiiVueMeshOpacityAsync(e.NewValue);
        else Request3D();
    }

    private async void ShowAllStructures_Click(object sender, RoutedEventArgs e)
    {
        _hiddenStructures.Clear();
        SyncStructureRows();
        await RefreshAllAsync();
    }

    private async void HideAllStructures_Click(object sender, RoutedEventArgs e)
    {
        foreach (var s in _services.SegmentationFor(_seriesId)?.Structures ?? []) _hiddenStructures.Add(s.Label);
        SyncStructureRows();
        await RefreshAllAsync();
    }

    /// <summary>Reset: every organ shown again, at full opacity.</summary>
    private async void ResetOrgans_Click(object sender, RoutedEventArgs e)
    {
        _hiddenStructures.Clear();
        _organOpacity.Clear();
        foreach (var group in StructureList.ItemsSource as IEnumerable<StructureGroupRow> ?? [])
        foreach (var row in group.Rows)
            row.Opacity = 100;
        SyncStructureRows();
        await RefreshAllAsync();
        PushOrganOpacity();
    }

    /// <summary>The organ list takes up to half the side panel and scrolls beyond that, leaving room for the view controls.</summary>
    private void SidePanel_SizeChanged(object sender, SizeChangedEventArgs e) =>
        StructureScroll.MaxHeight = Math.Max(160, e.NewSize.Height * 0.5);

    // ---- Full screen -------------------------------------------------------------------------

    private void ToggleFullScreen(FrameworkElement view)
    {
        if (_fullScreenView == view)
        {
            ExitFullScreen();
            return;
        }
        if (_fullScreenView is not null) ExitFullScreen();

        _fullScreenView = view;
        foreach (var child in _homeCells.Keys) child.Visibility = child == view ? Visibility.Visible : Visibility.Collapsed;
        Grid.SetRow(view, 0);
        Grid.SetColumn(view, 0);
        Grid.SetRowSpan(view, 2);
        Grid.SetColumnSpan(view, 2);
        SetFullScreenIcon(view, true);

        HeaderGrid.Visibility = Visibility.Collapsed;
        SidePanel.Visibility = Visibility.Collapsed;
        SideColumn.Width = new GridLength(0);
        BodyGrid.ColumnSpacing = 0;
        RootGrid.Padding = new Thickness(0);
        RootGrid.RowSpacing = 0;

        var window = WindowHelper.WindowFor(this);
        window?.AppWindow.SetPresenter(AppWindowPresenterKind.FullScreen);
        (window as MainWindow)?.SetImmersive(true);
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, Request3D);
    }

    private void ExitFullScreen()
    {
        if (_fullScreenView is not { } view) return;
        _fullScreenView = null;
        var (row, column) = _homeCells[view];
        Grid.SetRow(view, row);
        Grid.SetColumn(view, column);
        Grid.SetRowSpan(view, 1);
        Grid.SetColumnSpan(view, 1);
        foreach (var child in _homeCells.Keys) child.Visibility = Visibility.Visible;
        ApplyLayout(); // back to the 3D view alone, or the four panes
        SetFullScreenIcon(view, false);

        HeaderGrid.Visibility = Visibility.Visible;
        SidePanel.Visibility = Visibility.Visible;
        SideColumn.Width = new GridLength(300);
        BodyGrid.ColumnSpacing = 12;
        RootGrid.Padding = new Thickness(16, 8, 16, 16);
        RootGrid.RowSpacing = 8;

        var window = WindowHelper.WindowFor(this);
        window?.AppWindow.SetPresenter(AppWindowPresenterKind.Default);
        (window as MainWindow)?.SetImmersive(false);
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, Request3D);
    }

    private static void SetFullScreenIcon(FrameworkElement view, bool on)
    {
        if (view is SliceViewport s) s.IsFullScreen = on;
        if (view is VolumeViewport v) v.IsFullScreen = on;
    }

    private void Escape_Invoked(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        if (_fullScreenView is null) return;
        ExitFullScreen();
        args.Handled = true;
    }

    // ---- Commands ----------------------------------------------------------------------------

    private void RenderBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (RenderBox.SelectedIndex < 0) return;
        _renderMode = RenderBox.SelectedIndex;
        Request3D();
    }

    private async void LoadSample_Click(object sender, RoutedEventArgs e)
    {
        var info = await _services.Daemon.LoadSampleAsync();
        _services.CurrentSeriesId = info.Id;
        await OpenSeriesAsync(info.Id);
    }
}
