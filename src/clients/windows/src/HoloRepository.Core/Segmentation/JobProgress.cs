namespace HoloRepository.Core.Segmentation;

/// <summary>
/// How far along a job on the server is, for a progress bar: the time waited so far against the server's estimate of
/// the time left (<c>eta_seconds</c>, which already counts the jobs ahead of it). The server refines its estimate as
/// the job runs, so the bar is held from going backwards when the estimate grows.
/// </summary>
public sealed class JobProgress
{
    /// <summary>The most the bar shows before the server says the job is done.</summary>
    public const double MaxBeforeDone = 0.99;

    private double _fraction;

    /// <summary>
    /// The fraction done, from 0 to <see cref="MaxBeforeDone"/>, after waiting <paramref name="waited"/> with
    /// <paramref name="etaSeconds"/> left; null while the server has no estimate (the bar then shows activity only).
    /// </summary>
    public double? Update(TimeSpan waited, int? etaSeconds)
    {
        if (etaSeconds is not int eta) return null;
        double spent = Math.Max(waited.TotalSeconds, 0);
        double total = spent + Math.Max(eta, 0);
        double fraction = total > 0 ? spent / total : 0;
        _fraction = Math.Min(Math.Max(_fraction, fraction), MaxBeforeDone);
        return _fraction;
    }

    /// <summary>The time left in words, rounded up to whole minutes ("About 3 min left").</summary>
    public static string DescribeTimeLeft(int seconds)
    {
        if (seconds < 60) return "Less than a minute left";
        int minutes = (seconds + 59) / 60;
        if (minutes < 60) return $"About {minutes} min left";
        return minutes % 60 == 0 ? $"About {minutes / 60} h left" : $"About {minutes / 60} h {minutes % 60} min left";
    }

    /// <summary>The jobs the server runs before this one, in words; null when there are none.</summary>
    public static string? DescribeQueue(int? ahead) => ahead switch
    {
        null or <= 0 => null,
        1 => "1 scan ahead of yours",
        _ => $"{ahead} scans ahead of yours",
    };
}
