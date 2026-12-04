using System.IO.Compression;
using System.Net;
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
                string zip = await Task.Run(() => PrepareZip(request.Series, work, cancellationToken), cancellationToken).ConfigureAwait(false);

                progress?.Report(new SegmentationProgress(SegmentationStage.Uploading,
                    _api.BaseAddress?.Scheme == Uri.UriSchemeHttps ? "Uploading the scan securely…" : "Uploading the scan…"));
                ApiJob job;
                await using (var file = File.OpenRead(zip))
                    job = await _api.CreateJobAsync(file, "series.zip", ApiFileType.Dicom, request.Model.Id,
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

            byte[]? labels = null;
            SurfaceMesh? serverMesh = null, texturedMesh = null;
            foreach (var f in record.Files)
            {
                if (f.FileType == ApiFileType.NiftiSegmented)
                {
                    var bytes = await _api.DownloadFileAsync(f.Id, cancellationToken).ConfigureAwait(false);
                    var nifti = NiftiImage.Read(new MemoryStream(bytes));
                    labels = await Task.Run(() => nifti.ResampleLabelsTo(volume), cancellationToken).ConfigureAwait(false);
                }
                else if (f.FileType == ApiFileType.Mz3 && f.MeshStyle == ApiMeshStyle.Textured && texturedMesh is null)
                {
                    // Same geometry as the coloured style; per vertex it carries light (R) and tissue (G) for the
                    // textured shading in the 3D view.
                    // Optional: without it the organs are shown in their plain colours.
                    try { texturedMesh = await DownloadMeshAsync(f.Id, volume, cancellationToken).ConfigureAwait(false); }
                    catch (Exception ex) when (ex is HoloRepositoryApiException or InvalidDataException or HttpRequestException) { }
                }
                else if (f.FileType == ApiFileType.Mz3 && f.MeshStyle != ApiMeshStyle.Textured && serverMesh is null)
                {
                    serverMesh = await DownloadMeshAsync(f.Id, volume, cancellationToken).ConfigureAwait(false);
                }
            }

            progress?.Report(new SegmentationProgress(SegmentationStage.Building, "Building 3D surfaces…"));
            var structures = await Task.Run(() => BuildStructures(volume, labels, serverMesh, texturedMesh), cancellationToken)
                .ConfigureAwait(false);
            progress?.Report(new SegmentationProgress(SegmentationStage.Done, "Done"));

            return new SegmentationResult
            {
                SeriesId = request.SeriesId,
                Model = request.Model,
                Addons = request.AddonList,
                Labels = labels,
                Structures = structures,
                TexturedSurfaces = texturedMesh is not null && structures.Any(s => s.Mesh?.Colours is not null),
                Source = Name,
                Note = structures.Count == 0 ? "The model did not find any structures in this scan." : null,
            };
        }
        finally
        {
            try { Directory.Delete(work, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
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

    /// <summary>A sentence for clinicians explaining why finding organs on the server failed.</summary>
    public static string DescribeFailure(Exception error) => error switch
    {
        HoloRepositoryApiException { Status: HttpStatusCode.BadRequest } e => $"The server could not read this scan. {e.Message}",
        HoloRepositoryApiException { Status: HttpStatusCode.RequestEntityTooLarge } e => $"This scan is too large for the server. {e.Message}",
        HoloRepositoryApiException { Status: HttpStatusCode.UnprocessableEntity } e =>
            $"The server did not accept the request, so this app may need updating. {e.Message}",
        HoloRepositoryApiException e => e.Message,
        HttpRequestException =>
            "Could not reach the HoloRepository server. Start it under Settings (Start server), check that it is running, or switch to the offline demo there.",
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
    /// Zips exactly the series on screen: its original files when it can be sent unchanged, otherwise the loaded volume
    /// written out as DICOM. Never the rest of the folder it came from (other series, other patients, other files), so
    /// the server segments this scan and nothing else is sent.
    /// </summary>
    internal static string PrepareZip(LoadedSeries series, string work, CancellationToken cancellationToken)
    {
        string zip = Path.Combine(work, "series.zip");
        if (series.Metadata.SourceFiles is { Count: > 0 } files && files.All(File.Exists))
        {
            using var archive = ZipFile.Open(zip, ZipArchiveMode.Create);
            for (int i = 0; i < files.Count; i++)
            {
                cancellationToken.ThrowIfCancellationRequested();
                archive.CreateEntryFromFile(files[i], $"{i + 1:00000}-{Path.GetFileName(files[i])}", CompressionLevel.Fastest);
            }
            return zip;
        }

        string folder = Path.Combine(work, "dicom");
        DicomSeriesWriter.Write(series, folder, cancellationToken);
        ZipFile.CreateFromDirectory(folder, zip, CompressionLevel.Fastest, includeBaseDirectory: false);
        return zip;
    }

    /// <summary>
    /// Uses the label map for per-structure colours and volumes. The server's mesh merges every label, so it is
    /// used directly only when there is a single structure or no label map.
    /// </summary>
    internal static IReadOnlyList<SegmentedStructure> BuildStructures(Volume volume, byte[]? labels, SurfaceMesh? serverMesh,
        SurfaceMesh? texturedMesh = null)
    {
        if (labels is not null)
        {
            // Use the server's surfaces, split per label, instead of meshing every label again here (slow on a
            // full-size scan). Labels the server mesh has no surface for are meshed locally.
            var serverMeshes = serverMesh is null ? null : ServerMeshSplitter.SplitByLabel(serverMesh, volume, labels);
            // The textured style's surfaces (same geometry, per-vertex light and tissue) are what 3D shows when the
            // server sent them; the coloured style gives each organ its colour.
            var texturedMeshes = texturedMesh is null ? null : ServerMeshSplitter.SplitByLabel(texturedMesh, volume, labels);
            // Each organ takes the server's tissue colour from its surface, as the server's own viewer shows it,
            // so the list, the slices and 3D all match; organs without a coloured surface use the app's palette.
            return SegmentationResult.DescribeLabels(volume, labels, label => ServerLabels.DisplayName(label),
                colourOf: (label, name) => ServerColour(serverMeshes?.GetValueOrDefault(label)) ?? LabelPalette.ColourFor(label, name),
                meshOf: serverMeshes is null && texturedMeshes is null
                    ? null
                    : label => texturedMeshes?.GetValueOrDefault(label) ?? serverMeshes?.GetValueOrDefault(label));
        }

        if (serverMesh is not null)
            return [new SegmentedStructure(1, "Segmented structures", LabelPalette.ColourFor(1, "structures"), 0, 0, serverMesh)];

        return Array.Empty<SegmentedStructure>();
    }

    /// <summary>A server mesh, converted from RAS millimetres (NiiVue's convention) into this volume's space.</summary>
    private async Task<SurfaceMesh> DownloadMeshAsync(string fileId, Volume volume, CancellationToken cancellationToken)
    {
        var bytes = await _api.DownloadFileAsync(fileId, cancellationToken).ConfigureAwait(false);
        return Mz3.Read(new MemoryStream(bytes)).Transform(ras => volume.FromPatient(PatientFrame.RasToLps(ras)));
    }

    /// <summary>The server's colour for a surface (its first vertex, opaque), or null when it has none.</summary>
    internal static Rgba? ServerColour(SurfaceMesh? mesh) =>
        mesh is { VertexCount: > 0 } && mesh.VertexColour(0) is Rgba c ? c with { Opacity = 1 } : null;
}
