namespace HoloRepository.Core.Segmentation;

/// <summary>
/// Rules for the HoloRepository server address typed on the Server page: how it is read, where scans may be sent, and
/// when the app may start the server itself.
/// </summary>
public static class ServerAddress
{
    /// <summary>
    /// The address as an absolute http(s) URL ending in "/", or null when it is not one (also with a user name,
    /// query or fragment, which the app never sends).
    /// </summary>
    public static Uri? Parse(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        string address = text.Trim();
        if (!address.EndsWith('/')) address += "/";
        if (!Uri.TryCreate(address, UriKind.Absolute, out var uri)) return null;
        if (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps) return null;
        if (uri.UserInfo.Length > 0 || uri.Query.Length > 0 || uri.Fragment.Length > 0) return null;
        return uri;
    }

    /// <summary>On this computer: a loopback IP address or "localhost".</summary>
    public static bool IsLoopback(Uri address) =>
        address.IsLoopback || string.Equals(address.Host, "localhost", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Why scans may not be sent to this address, or null when they may. Scans can carry patient identifiers, so they
    /// only leave this computer over HTTPS; plain HTTP is for a server on this computer.
    /// </summary>
    public static string? WhyNotForScans(Uri address) =>
        address.Scheme == Uri.UriSchemeHttp && !IsLoopback(address)
            ? "Scans are only sent to another computer over HTTPS. Use an https:// address, or a server on this computer."
            : null;

    /// <summary>
    /// Whether the app may start a server for this address itself: the server it starts listens on plain HTTP at the
    /// root of a port on this computer, so only an http://localhost:port/ style address with no path matches it.
    /// </summary>
    public static bool IsLocalHttpOrigin(Uri address) =>
        address.Scheme == Uri.UriSchemeHttp && IsLoopback(address) && address.AbsolutePath == "/";
}
