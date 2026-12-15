namespace HoloRepository.Core.Input;

/// <summary>What the fingers on a view did since the last change.</summary>
/// <param name="Fingers">How many fingers are followed: 1 or 2, or 0 when nothing moved yet.</param>
/// <param name="X">Sideways movement of the finger, or of the middle of the two.</param>
/// <param name="Y">Movement down.</param>
/// <param name="Zoom">How much further apart two fingers are (2 = twice as far); 1 for one finger.</param>
public readonly record struct TouchChange(int Fingers, double X, double Y, double Zoom)
{
    public static readonly TouchChange None = new(0, 0, 0, 1);
}

/// <summary>
/// Follows the fingers touching a view (a touch screen, or hand tracking that sends Windows touch points) and turns
/// their movement into one- and two-finger gestures. The first two fingers count. Putting a finger down or lifting one
/// never moves the view: the others carry on from where they are. NiiVue/holo-touch.js does the same for the 3D page.
/// </summary>
public sealed class TouchGesture
{
    private readonly List<(uint Id, double X, double Y)> _fingers = new();

    public bool Active => _fingers.Count > 0;

    public void Down(uint id, double x, double y)
    {
        Up(id);
        _fingers.Add((id, x, y));
    }

    /// <summary>A finger moved; returns what that did, or <see cref="TouchChange.None"/> for a finger that doesn't count.</summary>
    public TouchChange Move(uint id, double x, double y)
    {
        int i = _fingers.FindIndex(f => f.Id == id);
        if (i < 0) return TouchChange.None;
        var old = _fingers[i];
        _fingers[i] = (id, x, y);
        if (i > 1) return TouchChange.None;
        if (_fingers.Count == 1) return new TouchChange(1, x - old.X, y - old.Y, 1);

        var other = _fingers[1 - i];
        double before = Distance(old, other), after = Distance(_fingers[i], other);
        return new TouchChange(2, (x - old.X) / 2, (y - old.Y) / 2, before > 1 && after > 1 ? after / before : 1);
    }

    /// <summary>A finger was lifted or lost.</summary>
    public void Up(uint id) => _fingers.RemoveAll(f => f.Id == id);

    private static double Distance((uint Id, double X, double Y) a, (uint Id, double X, double Y) b) =>
        Math.Sqrt((a.X - b.X) * (a.X - b.X) + (a.Y - b.Y) * (a.Y - b.Y));
}
