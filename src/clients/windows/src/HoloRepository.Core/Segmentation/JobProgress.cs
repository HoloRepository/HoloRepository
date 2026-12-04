namespace HoloRepository.Core.Segmentation;

/// <summary>
/// How far along a job on the server is, for a progress bar: the time waited since the server first gave an estimate,
/// against its estimate of the time left (<c>eta_seconds</c>, which already counts the jobs ahead of it). The server
/// refines its estimate as the job runs, so the bar is held from going backwards when the estimate grows, and holds
/// its place while the server has no estimate for a moment.
/// </summary>
/// <param name="estimatedSince">
/// When the server first gave an estimate for this job, to carry on from when picking up a job again (null for a
/// new job).
/// </param>
public sealed class JobProgress(DateTimeOffset? estimatedSince = null)
{
    /// <summary>The most the bar shows before the server says the job is done.</summary>
    public const double MaxBeforeDone = 0.99;

    private double? _fraction;

    /// <summary>
    /// When the server first gave an estimate for this job; the time waited is counted from then, so time spent before
    /// there was an estimate (the engine loading) does not fill the bar.
    /// </summary>
    public DateTimeOffset? EstimatedSince { get; private set; } = estimatedSince;

    /// <summary>
    /// The fraction done, from 0 to <see cref="MaxBeforeDone"/>, at <paramref name="now"/> with
    /// <paramref name="etaSeconds"/> left. Without an estimate it stays where it was; null until the first estimate
    /// (the bar then shows activity only).
    /// </summary>
    public double? Update(DateTimeOffset now, int? etaSeconds)
    {
        if (etaSeconds is not int eta) return _fraction;
        EstimatedSince ??= now;
        double spent = Math.Max((now - EstimatedSince.Value).TotalSeconds, 0);
        double total = spent + Math.Max(eta, 0);
        double fraction = total > 0 ? spent / total : 0;
        _fraction = Math.Min(Math.Max(_fraction ?? 0, fraction), MaxBeforeDone);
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
