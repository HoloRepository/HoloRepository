using HoloRepository.App.Services;
using HoloRepository.Core.Imaging;
using HoloRepository.Core.Input;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media.Imaging;

namespace HoloRepository.App.Controls;

/// <summary>
/// Displays one MPR plane. Mouse wheel scrolls slices, right-drag adjusts window/level, and hovering shows a readout
/// for the point under the cursor. By touch, dragging one finger up or down scrolls slices and dragging two fingers
/// adjusts window/level.
/// </summary>
public sealed partial class SliceViewport : UserControl
{
    private WriteableBitmap? _bitmap;
    private byte[] _buffer = Array.Empty<byte>();
    private SliceImage? _slice;
    private Windows.Foundation.Point? _rightDragOrigin;

    private const double TouchPixelsPerSlice = 6;
    private readonly TouchGesture _touch = new();
    private double _touchScroll; // movement not yet worth a whole slice

    public SliceViewport()
    {
        InitializeComponent();
    }

    public event EventHandler<int>? SliceScrolled;
    public event EventHandler<(double DeltaWidth, double DeltaCentre)>? WindowDragged;

    public string Title
    {
        get => TitleText.Text;
        set => TitleText.Text = value;
    }

    public SliceImage? Slice => _slice;

    /// <summary>Optional function that formats a value readout for a hovered pixel.</summary>
    public Func<double, double, string>? DescribePoint { get; set; }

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

    /// <summary>
    /// Shows a slice with the given window. When <paramref name="labels"/> is supplied, segmented structures are
    /// tinted with their colours.
    /// </summary>
    public void Show(SliceImage slice, WindowLevel window, int sliceCount, bool technical,
        byte[]? labels = null, Func<byte, Rgba?>? colourOf = null)
    {
        _slice = slice;
        int needed = slice.Width * slice.Height * 4;
        if (_buffer.Length != needed) _buffer = new byte[needed];
        window.ApplyToBgra(slice.Pixels, _buffer);
        if (labels is not null && colourOf is not null && labels.Length == slice.Pixels.Length) Tint(labels, colourOf);
        _bitmap = BitmapHelper.Write(slice.Width, slice.Height, _buffer, _bitmap);
        SliceImage.Source = _bitmap;
        EmptyText.Visibility = Visibility.Collapsed;
        InfoText.Text = technical
            ? $"{slice.Index + 1}/{sliceCount}  {window.Describe()}"
            : $"Slice {slice.Index + 1} of {sliceCount}";
        if (!technical) CursorBadge.Visibility = Visibility.Collapsed;
        Layout();
    }

    /// <summary>How strongly organ labels are drawn over the scan, 0 (not at all) to 1 (solid). The View panel's Labels slider.</summary>
    public double LabelOpacity { get; set; } = 0.5;

    private void Tint(byte[] labels, Func<byte, Rgba?> colourOf)
    {
        var cache = new Rgba?[256];
        var known = new bool[256];
        double a = Math.Clamp(LabelOpacity, 0, 1);
        if (a <= 0) return;
        for (int i = 0; i < labels.Length; i++)
        {
            byte l = labels[i];
            if (l == 0) continue;
            if (!known[l]) { cache[l] = colourOf(l); known[l] = true; }
            if (cache[l] is not Rgba c) continue;
            int o = i * 4;
            _buffer[o] = (byte)(_buffer[o] * (1 - a) + c.B * a);
            _buffer[o + 1] = (byte)(_buffer[o + 1] * (1 - a) + c.G * a);
            _buffer[o + 2] = (byte)(_buffer[o + 2] * (1 - a) + c.R * a);
        }
    }

    private void FullScreen_Click(object sender, RoutedEventArgs e) => FullScreenRequested?.Invoke(this, EventArgs.Empty);

    public void Clear()
    {
        _slice = null;
        SliceImage.Source = null;
        InfoText.Text = string.Empty;
        CursorText.Text = string.Empty;
        CursorBadge.Visibility = Visibility.Collapsed;
        EmptyText.Visibility = Visibility.Visible;
    }

    private (double Scale, double Width, double Height) DisplayRect()
    {
        if (_slice is null || Surface.ActualWidth <= 0 || Surface.ActualHeight <= 0) return (0, 0, 0);
        double scale = Math.Min(Surface.ActualWidth / _slice.PhysicalWidth, Surface.ActualHeight / _slice.PhysicalHeight);
        return (scale, _slice.PhysicalWidth * scale, _slice.PhysicalHeight * scale);
    }

    private void Layout()
    {
        var (_, w, h) = DisplayRect();
        if (w <= 0) return;
        var margin = new Thickness((Surface.ActualWidth - w) / 2, (Surface.ActualHeight - h) / 2, 0, 0);
        SliceImage.Width = w;
        SliceImage.Height = h;
        SliceImage.Margin = margin;
    }

    private bool TryToSlice(PointerRoutedEventArgs e, out double col, out double row)
    {
        col = row = 0;
        if (_slice is null) return false;
        var (_, w, h) = DisplayRect();
        if (w <= 0) return false;
        var p = e.GetCurrentPoint(SliceImage).Position;
        col = p.X / w * _slice.Width;
        row = p.Y / h * _slice.Height;
        return col >= 0 && row >= 0 && col < _slice.Width && row < _slice.Height;
    }

    private void Surface_SizeChanged(object sender, SizeChangedEventArgs e) => Layout();

    private void Surface_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(Surface);
        if (e.Pointer.PointerDeviceType == PointerDeviceType.Touch)
        {
            _touch.Down(point.PointerId, point.Position.X, point.Position.Y);
            _touchScroll = 0;
            Surface.CapturePointer(e.Pointer);
            e.Handled = true;
            return;
        }
        if (!point.Properties.IsRightButtonPressed) return;
        Surface.CapturePointer(e.Pointer);
        _rightDragOrigin = point.Position;
        e.Handled = true;
    }

    private void Surface_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(Surface);
        bool inside = TryToSlice(e, out double c, out double r);
        if (inside && DescribePoint is not null)
        {
            CursorText.Text = DescribePoint(c, r);
            CursorBadge.Visibility = CursorText.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        }
        else if (!inside)
        {
            CursorBadge.Visibility = Visibility.Collapsed;
        }

        if (e.Pointer.PointerDeviceType == PointerDeviceType.Touch)
        {
            TouchMoved(_touch.Move(point.PointerId, point.Position.X, point.Position.Y));
            return;
        }

        if (_rightDragOrigin is Windows.Foundation.Point origin)
        {
            double dx = point.Position.X - origin.X, dy = point.Position.Y - origin.Y;
            _rightDragOrigin = point.Position;
            WindowDragged?.Invoke(this, (dx * 4, -dy * 4));
        }
    }

    private void TouchMoved(TouchChange change)
    {
        if (change.Fingers == 2)
        {
            if (change.X != 0 || change.Y != 0) WindowDragged?.Invoke(this, (change.X * 4, -change.Y * 4));
        }
        else if (change.Fingers == 1)
        {
            _touchScroll -= change.Y / TouchPixelsPerSlice; // up for the next slice, as the mouse wheel
            int slices = (int)_touchScroll;
            if (slices == 0) return;
            _touchScroll -= slices;
            SliceScrolled?.Invoke(this, slices);
        }
    }

    private void Surface_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        _touch.Up(e.Pointer.PointerId);
        EndDrag();
        Surface.ReleasePointerCapture(e.Pointer);
    }

    private void Surface_PointerCaptureLost(object sender, PointerRoutedEventArgs e)
    {
        _touch.Up(e.Pointer.PointerId);
        EndDrag();
    }

    private void EndDrag()
    {
        _rightDragOrigin = null;
    }

    private void Surface_PointerWheelChanged(object sender, PointerRoutedEventArgs e)
    {
        int delta = e.GetCurrentPoint(Surface).Properties.MouseWheelDelta;
        SliceScrolled?.Invoke(this, delta > 0 ? 1 : -1);
        e.Handled = true;
    }
}
