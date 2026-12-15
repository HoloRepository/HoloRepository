using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace HoloRepository.Core.Segmentation;

// DTOs mirror the HoloRepository server's API contract (src/server/API contract.md, v0.1.0).

public enum ApiFileType
{
    Dicom,
    Nifti,
    NiftiSegmented,
    /// <summary>JSON: per label id, the structure's name, parent and volume in mL (<see cref="ApiLabel"/>).</summary>
    LabelTable,
    Mz3,
    /// <summary>JSON: where each label's surface sits in the record's mesh (<see cref="ApiMeshPart"/>).</summary>
    MeshParts,
}

public enum ApiJobState
{
    InQueue,
    InProgress,
    Done,
    Error,
}

public sealed record ApiJob(string Id);

/// <param name="QueuePosition">While queued: the jobs the server runs before this one (the one running included).</param>
/// <param name="EtaSeconds">While queued or running: the server's estimate of the seconds until this job is done.</param>
public sealed record ApiJobStatus(ApiJobState Status, string? Msg = null, int? QueuePosition = null, int? EtaSeconds = null);

/// <summary>A file in a record. <see cref="MeshStyle"/> is set for mz3 files only: <see cref="TexturedMesh"/>, or another in older records.</summary>
public sealed record ApiFileRecord(string Id, ApiFileType FileType, string? MeshStyle = null)
{
    /// <summary>The style that carries each vertex's light and tissue; every new result has it.</summary>
    public const string TexturedMesh = "textured";
}

/// <summary>A record on the server: one upload's files. <see cref="Name"/> is set once someone renames it, else null.</summary>
public sealed record ApiRecord(string Id, IReadOnlyList<ApiFileRecord> Files, string? Name = null);

/// <summary>
/// One structure in a job's label table (file type <c>label_table</c>): its name, the label id of the organ it is
/// part of (a kidney cyst's kidney) or null, its volume in mL as the server measured it on the scan, and what it is made of
/// (a <see cref="ServerTissues"/> name; null in records from before the server wrote it).
/// </summary>
public sealed record ApiLabel(string Name, int? Parent = null, double? Ml = null, string? Tissue = null)
{
    /// <summary>The name as shown to clinicians: "right kidney" to "Right kidney".</summary>
    public string DisplayName => Name.Length == 0 ? Name : char.ToUpperInvariant(Name[0]) + Name[1..];
}

/// <summary>
/// Where one label's surface sits in a record's combined mesh: its vertices and its faces, as runs in mesh order. From
/// the record's <c>mesh_parts</c> file.
/// </summary>
public sealed record ApiMeshPart(int Label, int FirstVertex, int VertexCount, int FirstFace, int FaceCount);

/// <summary>The server's error codes (`ErrorCode` in the API contract) that the app acts on.</summary>
public static class ApiErrorCode
{
    public const string UploadTooLarge = "upload_too_large";
    public const string JobNotFound = "job_not_found";
    public const string RecordNotFound = "record_not_found";
    public const string FileNotFound = "file_not_found";
    public const string JobNotFinished = "job_not_finished";
}

public sealed class HoloRepositoryApiException(HttpStatusCode status, string message) : Exception(message)
{
    public HttpStatusCode Status { get; } = status;

    /// <summary>What went wrong (an <see cref="ApiErrorCode"/>, or one this app doesn't know); null from servers that send no code.</summary>
    public string? Code { get; init; }

    /// <summary>The server has no such route: it is from before the feature was added and needs updating.</summary>
    public bool Unsupported { get; init; }
}

/// <summary>
/// Typed client for the HoloRepository server (FastAPI). Workflow: upload a zipped DICOM folder or a NIfTI file
/// with a model, poll the job, then download the record's files. The server has no accounts.
/// </summary>
public sealed class HoloRepositoryApiClient : IDisposable
{
    public static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
        PropertyNameCaseInsensitive = true,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.SnakeCaseLower) },
    };

    private readonly HttpClient _http;
    private readonly bool _ownsClient;

    public HoloRepositoryApiClient(Uri baseAddress, HttpMessageHandler? handler = null)
    {
        // The label map is sent gzipped, about 50 times smaller, to clients that ask for it.
        _http = new HttpClient(handler ?? new SocketsHttpHandler { AutomaticDecompression = DecompressionMethods.GZip });
        _http.BaseAddress = baseAddress;
        _http.Timeout = TimeSpan.FromMinutes(10);
        _ownsClient = true;
    }

    public HoloRepositoryApiClient(HttpClient http)
    {
        _http = http;
    }

    public Uri? BaseAddress => _http.BaseAddress;

    /// <summary>The routes the app uses: sending a scan, following the job, and fetching its results.</summary>
    internal static readonly string[] RequiredRoutes = ["/new-job", "/job-status", "/records", "/files/{file_id}"];

    /// <summary>
    /// Checks that a HoloRepository server answers at <see cref="BaseAddress"/>. The contract has no health route,
    /// so this asks for the API description FastAPI always serves and checks it lists every route the app uses (the
    /// job routes and the result routes). The same check decides whether a server is running before one is started,
    /// so "running" and "connectable" always agree.
    /// </summary>
    public async Task CheckConnectionAsync(CancellationToken cancellationToken = default)
    {
        using var response = await SendAsync(HttpMethod.Get, "openapi.json", null, cancellationToken).ConfigureAwait(false);
        await EnsureSuccessAsync(response, cancellationToken).ConfigureAwait(false);
        string body = await response.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            using var doc = JsonDocument.Parse(body);
            if (doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty("paths", out var paths)
                && paths.ValueKind == JsonValueKind.Object && RequiredRoutes.All(r => paths.TryGetProperty(r, out _)))
                return;
        }
        catch (JsonException)
        {
        }
        throw new HoloRepositoryApiException(response.StatusCode, "That address answered, but it is not a HoloRepository server.");
    }

    /// <summary>
    /// The add-on ids this server accepts (`SegmentationAddon` in its API description), so an older server isn't asked for
    /// one it doesn't know: it would refuse the whole scan. Null when the server doesn't say or doesn't answer in time.
    /// </summary>
    public async Task<IReadOnlySet<string>?> GetAddonIdsAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        cts.CancelAfter(timeout);
        try
        {
            using var response = await SendAsync(HttpMethod.Get, "openapi.json", null, cts.Token).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode) return null;
            using var doc = JsonDocument.Parse(await response.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false));
            var found = doc.RootElement;
            foreach (string name in (string[])["components", "schemas", "SegmentationAddon", "enum"])
                if (found.ValueKind != JsonValueKind.Object || !found.TryGetProperty(name, out found)) return null;
            return found.ValueKind != JsonValueKind.Array
                ? null
                : found.EnumerateArray().Where(v => v.ValueKind == JsonValueKind.String).Select(v => v.GetString()!).ToHashSet();
        }
        catch (Exception ex) when (ex is HttpRequestException or JsonException or HoloRepositoryApiException or TimeoutException
                                   || (ex is OperationCanceledException && !cancellationToken.IsCancellationRequested))
        {
            return null;
        }
    }

    /// <summary>
    /// One bounded check (a few seconds) that a HoloRepository server answers at <paramref name="address"/>, as
    /// <see cref="CheckConnectionAsync"/> sees it. Never throws for an unreachable or different server.
    /// </summary>
    public static async Task<bool> AnswersAsync(Uri address, TimeSpan timeout, HttpMessageHandler? handler = null,
        CancellationToken cancellationToken = default)
    {
        using var http = handler is null ? new HttpClient() : new HttpClient(handler, disposeHandler: false);
        http.BaseAddress = address;
        using var api = new HoloRepositoryApiClient(http);
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        cts.CancelAfter(timeout);
        try
        {
            await api.CheckConnectionAsync(cts.Token).ConfigureAwait(false);
            return true;
        }
        catch (Exception ex) when (ex is HttpRequestException or HoloRepositoryApiException
                                   || (ex is OperationCanceledException && !cancellationToken.IsCancellationRequested))
        {
            return false;
        }
    }

    /// <summary>
    /// Uploads a scan and starts a job. <paramref name="addons"/> are `SegmentationAddon` values ("kidney", "liver"),
    /// sent as one `addons` field each. A file the server cannot read as a CT fails with 400, a scan with more
    /// voxels than the server takes or an upload over its limits with 413; all carry the server's reason as the message.
    /// </summary>
    public async Task<ApiJob> CreateJobAsync(Stream file, string fileName, ApiFileType fileType, string model,
        IEnumerable<string>? addons = null, CancellationToken cancellationToken = default)
    {
        using var content = new MultipartFormDataContent();
        var fileContent = new StreamContent(file);
        fileContent.Headers.ContentType = new MediaTypeHeaderValue(fileType == ApiFileType.Dicom ? "application/zip" : "application/octet-stream");
        // Quote field names (name="file") as in RFC 7578; .NET leaves them unquoted by default.
        content.Add(fileContent, "\"file\"", $"\"{fileName}\"");
        content.Add(new StringContent(ToWire(fileType)), "\"file_type\"");
        content.Add(new StringContent(model), "\"model\"");
        foreach (string addon in (addons ?? []).Distinct())
            content.Add(new StringContent(addon), "\"addons\"");
        using var response = await SendAsync(HttpMethod.Post, "new-job", content, cancellationToken).ConfigureAwait(false);
        return await ReadAsync<ApiJob>(response, cancellationToken).ConfigureAwait(false);
    }

    public async Task<ApiJobStatus> GetJobStatusAsync(string jobId, CancellationToken cancellationToken = default)
    {
        using var response = await SendAsync(HttpMethod.Get, $"job-status?job_id={Uri.EscapeDataString(jobId)}", null, cancellationToken)
            .ConfigureAwait(false);
        return await ReadAsync<ApiJobStatus>(response, cancellationToken).ConfigureAwait(false);
    }

    /// <summary>
    /// The server's records. Files of a type this app does not know are left out, as the contract asks,
    /// so a server that adds one does not break the list.
    /// </summary>
    public async Task<IReadOnlyList<ApiRecord>> GetRecordsAsync(CancellationToken cancellationToken = default)
    {
        using var response = await SendAsync(HttpMethod.Get, "records", null, cancellationToken).ConfigureAwait(false);
        var records = await ReadAsync<List<WireRecord>>(response, cancellationToken).ConfigureAwait(false);
        return records.Select(r => new ApiRecord(r.Id, r.Files.Select(ReadFile).OfType<ApiFileRecord>().ToList(),
            string.IsNullOrWhiteSpace(r.Name) ? null : r.Name)).ToList();
    }

    private sealed record WireRecord(string Id, List<JsonElement> Files, string? Name = null);

    /// <summary>The longest record name the server takes.</summary>
    public const int MaxRecordName = 100;

    /// <summary>
    /// Renames a finished record (PATCH /records/{id}). The name is trimmed and must be 1 to <see cref="MaxRecordName"/>
    /// characters; 404 when the record is gone, and <see cref="HoloRepositoryApiException.Unsupported"/> on a server
    /// from before renaming.
    /// </summary>
    public async Task RenameRecordAsync(string id, string name, CancellationToken cancellationToken = default)
    {
        name = name.Trim();
        if (name.Length is 0 or > MaxRecordName)
            throw new ArgumentException($"A name must be 1 to {MaxRecordName} characters.", nameof(name));
        using var content = JsonContent.Create(new { name }, options: Json);
        using var response = await SendAsync(HttpMethod.Patch, $"records/{Uri.EscapeDataString(id)}", content, cancellationToken)
            .ConfigureAwait(false);
        await EnsureRecordChangedAsync(response, "rename", cancellationToken).ConfigureAwait(false);
    }

    /// <summary>
    /// Deletes a record and all its files (DELETE /records/{id}). 409 while its job is queued or running or one of its
    /// files is open; 404 when it is already gone, and <see cref="HoloRepositoryApiException.Unsupported"/> on a server
    /// from before deleting.
    /// </summary>
    public async Task DeleteRecordAsync(string id, CancellationToken cancellationToken = default)
    {
        using var response = await SendAsync(HttpMethod.Delete, $"records/{Uri.EscapeDataString(id)}", null, cancellationToken)
            .ConfigureAwait(false);
        await EnsureRecordChangedAsync(response, "delete", cancellationToken).ConfigureAwait(false);
    }

    /// <summary>
    /// As <see cref="EnsureSuccessAsync"/>, telling a missing record from a missing route. Both are 404, but only the
    /// server's own errors carry a code: a server with no PATCH or DELETE on /records/{id} answers without one.
    /// </summary>
    private static async Task EnsureRecordChangedAsync(HttpResponseMessage response, string action, CancellationToken cancellationToken)
    {
        try
        {
            await EnsureSuccessAsync(response, cancellationToken).ConfigureAwait(false);
        }
        catch (HoloRepositoryApiException ex) when (ex is { Status: HttpStatusCode.NotFound, Code: null })
        {
            throw new HoloRepositoryApiException(ex.Status,
                $"This HoloRepository server can't {action} scans. It needs updating to a newer version.") { Unsupported = true };
        }
    }

    private static ApiFileRecord? ReadFile(JsonElement file)
    {
        try { return file.Deserialize<ApiFileRecord>(Json); }
        catch (JsonException) { return null; }
    }

    /// <summary>A record's label table (<see cref="ApiFileType.LabelTable"/>), by label id.</summary>
    public async Task<IReadOnlyDictionary<int, ApiLabel>> GetLabelTableAsync(string fileId, CancellationToken cancellationToken = default)
    {
        var bytes = await DownloadFileAsync(fileId, cancellationToken).ConfigureAwait(false);
        var table = JsonSerializer.Deserialize<Dictionary<string, ApiLabel>>(bytes, Json)
                    ?? throw new JsonException("The label table is empty.");
        var byId = new Dictionary<int, ApiLabel>();
        foreach (var (key, label) in table)
            if (int.TryParse(key, out int id) && label is { Name: not null }) byId[id] = label;
        return byId;
    }

    /// <summary>Which part of the record's mesh is which label (<see cref="ApiFileType.MeshParts"/>).</summary>
    public async Task<IReadOnlyList<ApiMeshPart>> GetMeshPartsAsync(string fileId, CancellationToken cancellationToken = default) =>
        JsonSerializer.Deserialize<List<ApiMeshPart>>(await DownloadFileAsync(fileId, cancellationToken).ConfigureAwait(false), Json) ?? [];

    public async Task<byte[]> DownloadFileAsync(string fileId, CancellationToken cancellationToken = default)
    {
        using var response = await SendAsync(HttpMethod.Get, $"files/{Uri.EscapeDataString(fileId)}", null, cancellationToken)
            .ConfigureAwait(false);
        await EnsureSuccessAsync(response, cancellationToken).ConfigureAwait(false);
        return await response.Content.ReadAsByteArrayAsync(cancellationToken).ConfigureAwait(false);
    }

    public static string ToWire(ApiFileType type) => JsonSerializer.Serialize(type, Json).Trim('"');

    public void Dispose()
    {
        if (_ownsClient) _http.Dispose();
    }

    private async Task<HttpResponseMessage> SendAsync(HttpMethod method, string path, HttpContent? content, CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(method, path) { Content = content };
        return await _http.SendAsync(request, cancellationToken).ConfigureAwait(false);
    }

    private static async Task<T> ReadAsync<T>(HttpResponseMessage response, CancellationToken cancellationToken)
    {
        await EnsureSuccessAsync(response, cancellationToken).ConfigureAwait(false);
        var value = await response.Content.ReadFromJsonAsync<T>(Json, cancellationToken).ConfigureAwait(false);
        return value ?? throw new HoloRepositoryApiException(response.StatusCode, "The server returned an empty response.");
    }

    private static async Task EnsureSuccessAsync(HttpResponseMessage response, CancellationToken cancellationToken)
    {
        if (response.IsSuccessStatusCode) return;
        string body = await response.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);
        throw new HoloRepositoryApiException(response.StatusCode, DescribeError(response.StatusCode, body)) { Code = ReadCode(body) };
    }

    /// <summary>The `code` of an error reply, or null when it has none (older servers, FastAPI's own errors, a proxy's).</summary>
    private static string? ReadCode(string body)
    {
        try
        {
            using var doc = JsonDocument.Parse(body);
            return doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty("code", out var code)
                && code.ValueKind == JsonValueKind.String ? code.GetString() : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>Turns FastAPI error bodies ({"detail": "..."} or validation lists) into a readable sentence.</summary>
    internal static string DescribeError(HttpStatusCode status, string body)
    {
        try
        {
            // Any JSON can come back (a proxy's "Bad Gateway" string, an array, a non-string msg): read only what has
            // the expected shape.
            using var doc = JsonDocument.Parse(body);
            if (doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty("detail", out var detail))
            {
                if (detail.ValueKind == JsonValueKind.String) return detail.GetString()!;
                if (detail.ValueKind == JsonValueKind.Array)
                {
                    var messages = detail.EnumerateArray()
                        .Select(e => e.ValueKind == JsonValueKind.Object && e.TryGetProperty("msg", out var m) &&
                                     m.ValueKind == JsonValueKind.String ? m.GetString() : null)
                        .Where(m => !string.IsNullOrEmpty(m)).Distinct();
                    string joined = string.Join("; ", messages);
                    if (joined.Length > 0) return joined;
                }
            }
        }
        catch (JsonException)
        {
        }

        return status switch
        {
            HttpStatusCode.NotFound => "The server could not find that item.",
            _ => $"The server returned an error ({(int)status}).",
        };
    }
}
