using System.IO.Compression;
using System.Net;
using System.Text.Json;
using HoloRepository.Core.Imaging;

namespace HoloRepository.Core.Segmentation;

/// <summary>
/// Runs segmentation on the HoloRepository server: zips the series as DICOM, uploads it with the chosen model,
/// waits for the job, then downloads the segmented NIfTI and the MZ3 mesh and aligns them with the series.
/// </summary>
public sealed class RemoteSegmentationService : ISegmentationService
{
    private readonly HoloRepositoryApiClient _api;
    private readonly Func<TimeSpan, CancellationToken, Task> _delay;

    public RemoteSegmentationService(HoloRepositoryApiClient api, Func<TimeSpan, CancellationToken, Task>? delay = null)
    {
        _api = api;
        _delay = delay ?? Task.Delay;
    }

    public string Name => "HoloRepository server";

    public TimeSpan PollInterval { get; init; } = TimeSpan.FromSeconds(2);

    /// <summary>
    /// How long to wait for a job beyond the time the server expects it to be done (or, with no estimate, at all)
    /// before giving up.
    /// </summary>
    public TimeSpan Timeout { get; init; } = TimeSpan.FromMinutes(30);

    /// <summary>The current time; replaceable for tests.</summary>
    public Func<DateTimeOffset> Clock { get; init; } = () => DateTimeOffset.UtcNow;

    public async Task<SegmentationResult> SegmentAsync(SegmentationRequest request, IProgress<SegmentationProgress>? progress = null,
        CancellationToken cancellationToken = default)
    {
        var volume = request.Series.Volume;
        string work = Path.Combine(Path.GetTempPath(), "HoloRepository", "upload-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(work);
        try
        {
            string jobId;
            if (request.ResumeJobId is { } resume)
            {
                // Already on the server: the scan is not sent again.
                jobId = resume;
                progress?.Report(new SegmentationProgress(SegmentationStage.Queued, "Checking on the scan already sent…", jobId));
            }
            else
            {
                progress?.Report(new SegmentationProgress(SegmentationStage.Preparing, "Preparing the scan for upload…"));
                var upload = await Task.Run(() => PrepareUpload(request.Series, work, cancellationToken), cancellationToken)
                    .ConfigureAwait(false);

                progress?.Report(new SegmentationProgress(SegmentationStage.Uploading,
                    _api.BaseAddress?.Scheme == Uri.UriSchemeHttps ? "Uploading the scan securely…" : "Uploading the scan…"));
                ApiJob job;
                await using (var file = File.OpenRead(upload.Path))
                    job = await _api.CreateJobAsync(file, upload.Name, upload.Type, request.Model.Id,
                        request.AddonList.Select(a => a.Id), cancellationToken).ConfigureAwait(false);
                jobId = job.Id;
                // From here the server works on the scan even if this app stops waiting; the id lets it pick the job up again.
                progress?.Report(new SegmentationProgress(SegmentationStage.Queued, "Sent. Waiting for the server…", jobId));
            }

            await WaitForJobAsync(jobId, request.ResumeEstimatedSince, progress, cancellationToken).ConfigureAwait(false);

            progress?.Report(new SegmentationProgress(SegmentationStage.Downloading, "Downloading the results…"));
            var records = await _api.GetRecordsAsync(cancellationToken).ConfigureAwait(false);
            var record = FindResultRecord(records, jobId)
                         ?? throw new InvalidOperationException("The server finished but no results were found for this scan.");

            return await ReadResultAsync(record, request.SeriesId, volume, request.Model, request.AddonList, progress, cancellationToken)
                .ConfigureAwait(false);
        }
        finally
        {
            try { Directory.Delete(work, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>The scans on the server, newest first: the records that hold a scan (a <c>nifti</c> file) to open.</summary>
    public async Task<IReadOnlyList<ApiRecord>> GetScansAsync(CancellationToken cancellationToken = default) =>
        (await _api.GetRecordsAsync(cancellationToken).ConfigureAwait(false))
        .Where(r => r.Files.Any(f => f.FileType == ApiFileType.Nifti)).ToList();

    /// <summary>A scan's name on the server: the one it was given, else one from its record id, e.g. "Scan 77e7605e".</summary>
    public static string ScanTitle(ApiRecord record) => record.Name ?? $"Scan {record.Id[..Math.Min(8, record.Id.Length)]}";

    /// <summary>Renames a scan on the server, for everyone who uses it.</summary>
    public Task RenameScanAsync(ApiRecord record, string name, CancellationToken cancellationToken = default) =>
        _api.RenameRecordAsync(record.Id, name, cancellationToken);

    /// <summary>Deletes a scan and everything found on it from the server, for everyone who uses it.</summary>
    public Task DeleteScanAsync(ApiRecord record, CancellationToken cancellationToken = default) =>
        _api.DeleteRecordAsync(record.Id, cancellationToken);

    /// <summary>
    /// Opens a scan on the server with what was found on it: downloads the scan (its <c>nifti</c> file), hands it to
    /// <paramref name="register"/> for the id it is opened under, then reads its labels and meshes as Find organs
    /// does. The result is null when the record has no labels or meshes.
    /// </summary>
    public async Task<(LoadedSeries Series, SegmentationResult? Result)> OpenScanAsync(ApiRecord record, Func<LoadedSeries, string> register,
        IProgress<SegmentationProgress>? progress = null, CancellationToken cancellationToken = default)
    {
        var scan = record.Files.FirstOrDefault(f => f.FileType == ApiFileType.Nifti)
                   ?? throw new InvalidOperationException("This result on the server has no scan to open.");
        progress?.Report(new SegmentationProgress(SegmentationStage.Downloading, "Downloading the scan…"));
        var bytes = await _api.DownloadFileAsync(scan.Id, cancellationToken).ConfigureAwait(false);
        var series = await Task.Run(() => NiftiImage.Read(new MemoryStream(bytes)).ToSeries(new StudyMetadata
        {
            SeriesDescription = ScanTitle(record),
            SeriesInstanceUid = record.Id, // which record it came from, so it is not downloaded twice
            Source = Name,
            SourceFormat = SeriesFormat.Nifti,
        }), cancellationToken).ConfigureAwait(false);
        string seriesId = register(series);

        if (!record.Files.Any(f => f.FileType is ApiFileType.NiftiSegmented or ApiFileType.Mz3)) return (series, null);
        progress?.Report(new SegmentationProgress(SegmentationStage.Downloading, "Downloading the organs…"));
        var result = await ReadResultAsync(record, seriesId, series.Volume, SegmentationModelInfo.WholeBodyCt, [], progress, cancellationToken)
            .ConfigureAwait(false);
        return (series, result);
    }

    /// <summary>Downloads a finished record's labels and meshes and aligns them with <paramref name="volume"/>.</summary>
    private async Task<SegmentationResult> ReadResultAsync(ApiRecord record, string seriesId, Volume volume, SegmentationModelInfo model,
        IReadOnlyList<SegmentationAddonInfo> addons, IProgress<SegmentationProgress>? progress, CancellationToken cancellationToken)
    {
        byte[]? labels = null;
        SurfaceMesh? mesh = null;
        IReadOnlyList<ApiMeshPart>? parts = null;
        IReadOnlyDictionary<int, ApiLabel>? labelTable = null;
        foreach (var f in record.Files)
        {
            switch (f.FileType)
            {
                case ApiFileType.NiftiSegmented:
                    var bytes = await _api.DownloadFileAsync(f.Id, cancellationToken).ConfigureAwait(false);
                    var nifti = NiftiImage.Read(new MemoryStream(bytes));
                    labels = await Task.Run(() => nifti.ResampleLabelsTo(volume), cancellationToken).ConfigureAwait(false);
                    break;
                case ApiFileType.LabelTable:
                    // The names, volumes (mL) and tissues for this scan. A table that can't be read leaves the structures
                    // numbered and their volumes counted here.
                    try { labelTable = await _api.GetLabelTableAsync(f.Id, cancellationToken).ConfigureAwait(false); }
                    catch (JsonException) { }
                    break;
                // Optional, both: without them each organ's surface is built here, in its plain colour.
                case ApiFileType.Mz3 when f.MeshStyle == ApiFileRecord.TexturedMesh:
                    try { mesh = await DownloadMeshAsync(f.Id, volume, cancellationToken).ConfigureAwait(false); }
                    catch (Exception ex) when (ex is HoloRepositoryApiException or InvalidDataException or HttpRequestException) { }
                    break;
                case ApiFileType.MeshParts:
                    try { parts = await _api.GetMeshPartsAsync(f.Id, cancellationToken).ConfigureAwait(false); }
                    catch (Exception ex) when (ex is HoloRepositoryApiException or HttpRequestException or JsonException) { }
                    break;
            }
        }

        progress?.Report(new SegmentationProgress(SegmentationStage.Building, "Building 3D surfaces…"));
        var structures = await Task.Run(() => BuildStructures(volume, labels, mesh, parts, labelTable), cancellationToken)
            .ConfigureAwait(false);
        progress?.Report(new SegmentationProgress(SegmentationStage.Done, "Done"));

        return new SegmentationResult
        {
            SeriesId = seriesId,
            Model = model,
            Addons = addons,
            Labels = labels,
            Structures = structures,
            TexturedSurfaces = structures.Any(s => s.Mesh?.Colours is not null),
            Source = Name,
            Note = structures.Count == 0 ? "The model did not find any structures in this scan." : null,
        };
    }

    /// <summary>
    /// The record holding this job's results, looked up once the job is done. The contract does not link a job to
    /// its record, but the server names both after the job: the record id is the job id, and file ids are
    /// "&lt;job id&gt;-&lt;kind&gt;". Matching on that is safe when several people upload at once, unlike taking the
    /// newest record. Returns null when no record belongs to the job.
    /// </summary>
    internal static ApiRecord? FindResultRecord(IReadOnlyList<ApiRecord> records, string jobId) =>
        records.FirstOrDefault(r => r.Id == jobId)
        ?? records.FirstOrDefault(r => r.Files.Count > 0 && r.Files.All(f => f.Id.StartsWith(jobId + "-", StringComparison.Ordinal)));

    /// <summary>The add-on ids the server accepts, or null when it doesn't say (then all may be offered).</summary>
    public Task<IReadOnlySet<string>?> GetAddonIdsAsync(CancellationToken cancellationToken = default) =>
        _api.GetAddonIdsAsync(TimeSpan.FromSeconds(3), cancellationToken);

    /// <summary>A sentence for clinicians explaining why finding organs on the server failed.</summary>
    public static string DescribeFailure(Exception error) => error switch
    {
        HoloRepositoryApiException { Status: HttpStatusCode.BadRequest } e => $"The server could not read this scan. {e.Message}",
        HoloRepositoryApiException { Code: ApiErrorCode.UploadTooLarge } e => $"This scan is over the server's upload limit. {e.Message}",
        HoloRepositoryApiException { Code: ApiErrorCode.JobNotFound } =>
            "The server no longer has this scan's results. Press Find organs to send the scan again.",
        HoloRepositoryApiException { Code: ApiErrorCode.FileNotFound } => "This scan is no longer on the server. Someone may have deleted it.",
        HoloRepositoryApiException { Status: HttpStatusCode.RequestEntityTooLarge } e => $"This scan is too large for the server. {e.Message}",
        HoloRepositoryApiException { Status: HttpStatusCode.UnprocessableEntity } e =>
            $"The server did not accept the request. The app and the server may be different versions, so check that both are up to date. {e.Message}",
        HoloRepositoryApiException e => e.Message,
        HttpRequestException =>
            "Could not reach the HoloRepository server. Start it on the Server page (Start server), check that it is running, or switch to the offline demo there.",
        TimeoutException or TaskCanceledException => "The HoloRepository server did not respond in time. Please try again later.",
        _ => error.Message,
    };

    /// <summary>
    /// Polls the job until it is done. Gives up (<see cref="TimeoutException"/>) <see cref="Timeout"/> after the time
    /// the server expects the job to be done. While queued that time follows the server's latest estimate, since the
    /// queue really can grow; once the job runs it is fixed by the first running estimate, because a running job's
    /// estimate only counts down (to 1 s, never 0) and would otherwise keep a job that has hung waiting for ever.
    /// The job still runs on the server after a timeout.
    /// </summary>
    private async Task WaitForJobAsync(string jobId, DateTimeOffset? estimatedSince, IProgress<SegmentationProgress>? progress,
        CancellationToken cancellationToken)
    {
        var deadline = Clock() + Timeout;
        bool runningDeadline = false;
        var bar = new JobProgress(estimatedSince);
        while (true)
        {
            var status = await _api.GetJobStatusAsync(jobId, cancellationToken).ConfigureAwait(false);
            var now = Clock();
            double? fraction = bar.Update(now, status.EtaSeconds);
            string? detail = DescribeWait(status);
            switch (status.Status)
            {
                case ApiJobState.Done:
                    return;
                case ApiJobState.Error:
                    throw new InvalidOperationException(string.IsNullOrWhiteSpace(status.Msg)
                        ? "The server could not process this scan."
                        : $"The server could not process this scan: {status.Msg}");
                case ApiJobState.InQueue:
                    progress?.Report(new SegmentationProgress(SegmentationStage.Queued, "Waiting for the server…", jobId, fraction, detail,
                        bar.EstimatedSince));
                    break;
                default:
                    progress?.Report(new SegmentationProgress(SegmentationStage.Processing, status.Msg ?? "Analysing the scan…", jobId,
                        fraction, detail, bar.EstimatedSince));
                    break;
            }

            if (status.EtaSeconds is int eta)
            {
                var expected = now + TimeSpan.FromSeconds(eta) + Timeout;
                if (status.Status == ApiJobState.InQueue)
                {
                    if (expected > deadline) deadline = expected;
                }
                else if (!runningDeadline)
                {
                    deadline = expected;
                    runningDeadline = true;
                }
            }
            if (now > deadline)
                throw new TimeoutException("The server is taking longer than expected.");
            await _delay(PollInterval, cancellationToken).ConfigureAwait(false);
        }
    }

    /// <summary>The time left and the scans ahead, as far as the server can tell; null when it can't tell either.</summary>
    internal static string? DescribeWait(ApiJobStatus status)
    {
        string? left = status.EtaSeconds is int eta ? JobProgress.DescribeTimeLeft(eta) : null;
        string? queue = status.Status == ApiJobState.InQueue ? JobProgress.DescribeQueue(status.QueuePosition) : null;
        return left is null && queue is null ? null : string.Join(" · ", new[] { left, queue }.OfType<string>());
    }

    /// <summary>
    /// What to send for the series on screen: a NIfTI scan's own file (<c>file_type</c> <c>nifti</c>) while it is still
    /// on disk, otherwise a ZIP of DICOM (<see cref="PrepareZip"/>).
    /// </summary>
    internal static (string Path, string Name, ApiFileType Type) PrepareUpload(LoadedSeries series, string work,
        CancellationToken cancellationToken)
    {
        if (series.Metadata is { SourceFormat: SeriesFormat.Nifti, SourceFiles: [var nifti] } && File.Exists(nifti))
        {
            CheckUploadSize(new FileInfo(nifti).Length);
            return (nifti, Path.GetFileName(nifti), ApiFileType.Nifti);
        }
        return (PrepareZip(series, work, cancellationToken), "series.zip", ApiFileType.Dicom);
    }

    // The server's usual upload limits (src/server/src/holo/settings.py), checked here so that a scan over one isn't zipped
    // and sent in full only to be refused. The API doesn't say what a server's limits are: one set lower still refuses the
    // upload itself, with its own reason.
    internal const int MaxUploadFiles = 50_000;
    internal const long MaxUploadBytes = 8L << 30, MaxUnpackedBytes = 16L << 30;

    /// <summary>Refuses a series with more files, or more in them, than the server takes.</summary>
    private static void CheckSeriesSize(IReadOnlyList<string> files)
    {
        if (files.Count > MaxUploadFiles)
            throw new InvalidOperationException($"This scan has {files.Count:N0} files, and the server takes up to {MaxUploadFiles:N0}. Try a series with fewer images.");
        long bytes = files.Sum(f => new FileInfo(f).Length);
        if (bytes > MaxUnpackedBytes)
            throw new InvalidOperationException(
                $"This scan's files come to {Gigabytes(bytes)}, and the server takes up to {Gigabytes(MaxUnpackedBytes)}. Try a series with fewer images.");
    }

    /// <summary>Refuses a file larger than the server takes in one upload.</summary>
    internal static void CheckUploadSize(long bytes)
    {
        if (bytes > MaxUploadBytes)
            throw new InvalidOperationException(
                $"This scan is {Gigabytes(bytes)} to send, and the server takes up to {Gigabytes(MaxUploadBytes)}. Try a series with fewer images.");
    }

    /// <summary>Rounded up to a tenth, so a size just over a limit doesn't read as the limit.</summary>
    private static string Gigabytes(long bytes) => $"{Math.Ceiling(bytes / (double)(1L << 30) * 10) / 10:0.#} GB";

    /// <summary>
    /// Zips exactly the series on screen: its original files when it can be sent unchanged, otherwise the loaded volume
    /// written out as DICOM. Never the rest of the folder it came from (other series, other patients, other files), so
    /// the server segments this scan and nothing else is sent.
    /// </summary>
    internal static string PrepareZip(LoadedSeries series, string work, CancellationToken cancellationToken)
    {
        string zip = Path.Combine(work, "series.zip");
        if (series.Metadata is { SourceFormat: SeriesFormat.Dicom, SourceFiles: { Count: > 0 } files } && files.All(File.Exists))
        {
            CheckSeriesSize(files);
            using (var archive = ZipFile.Open(zip, ZipArchiveMode.Create))
                for (int i = 0; i < files.Count; i++)
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    archive.CreateEntryFromFile(files[i], $"{i + 1:00000}-{Path.GetFileName(files[i])}", CompressionLevel.Fastest);
                }
            CheckUploadSize(new FileInfo(zip).Length);
            return zip;
        }

        string folder = Path.Combine(work, "dicom");
        DicomSeriesWriter.Write(series, folder, cancellationToken);
        ZipFile.CreateFromDirectory(folder, zip, CompressionLevel.Fastest, includeBaseDirectory: false);
        return zip;
    }

    /// <summary>
    /// The structures in the label map, with the server's names, volumes and tissues from the record's label table
    /// (<paramref name="labelTable"/>): its volumes are measured on the scan as the server holds it, not on the label map
    /// resampled onto this series. Surfaces are the server's, split per label by its table of parts; a label it sent none
    /// for is meshed here.
    /// </summary>
    internal static IReadOnlyList<SegmentedStructure> BuildStructures(Volume volume, byte[]? labels, SurfaceMesh? mesh = null,
        IReadOnlyList<ApiMeshPart>? parts = null, IReadOnlyDictionary<int, ApiLabel>? labelTable = null)
    {
        if (labels is null) return [];
        var meshes = mesh is null || parts is null ? null : ServerMeshSplitter.SplitByParts(mesh, parts);
        string? TissueOf(byte label) => labelTable?.GetValueOrDefault(label)?.Tissue ?? ServerTissues.Of(meshes?.GetValueOrDefault(label));

        var structures = SegmentationResult.DescribeLabels(volume, labels,
            nameOf: label => labelTable?.GetValueOrDefault(label) is { Name.Length: > 0 } entry ? entry.DisplayName : $"Structure {label}",
            // The tissue's colour, as the server's viewer shows it, so the list, the slices and 3D match. Old records may not
            // say the tissue: then the app's own colours, which at least tell the organs apart.
            colourOf: (label, name) => TissueOf(label) is { } tissue ? ServerTissues.ColourOf(tissue) : LabelPalette.ColourFor(label, name),
            meshOf: label => meshes?.GetValueOrDefault(label),
            tissueOf: TissueOf);
        return structures.Select(s =>
        {
            if (labelTable?.GetValueOrDefault(s.Label) is { Ml: { } ml }) s = s with { VolumeMl = ml, VolumeFromServer = true };
            // The textured 3D view reads every surface's vertex colours as light and tissue, so one built here gets its own.
            return meshes is not null && s.Mesh is { Colours: null } built ? s with { Mesh = ServerTissues.WithTissue(built, s.Tissue) } : s;
        }).ToList();
    }

    /// <summary>A server mesh, converted from RAS millimetres (NiiVue's convention) into this volume's space.</summary>
    private async Task<SurfaceMesh> DownloadMeshAsync(string fileId, Volume volume, CancellationToken cancellationToken)
    {
        var bytes = await _api.DownloadFileAsync(fileId, cancellationToken).ConfigureAwait(false);
        return Mz3.Read(new MemoryStream(bytes)).Transform(ras => volume.FromPatient(PatientFrame.RasToLps(ras)));
    }
}
