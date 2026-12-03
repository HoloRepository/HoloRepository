using System.IO.Compression;
using FellowOakDicom;
using FellowOakDicom.Imaging;
using FellowOakDicom.Imaging.Codec;

namespace HoloRepository.Core.Imaging;

public sealed record DicomLoadResult(LoadedSeries Series, IReadOnlyList<string> Warnings);

/// <summary>A series found while scanning files, folders or ZIP archives.</summary>
public sealed record DicomSeriesSummary(
    string SeriesInstanceUid,
    string Description,
    string Modality,
    string PatientName,
    string PatientId,
    DateTime? StudyDate,
    int SeriesNumber,
    int ImageCount,
    int FrameCount,
    string? UnsupportedReason)
{
    public bool IsSupported => UnsupportedReason is null;

    public string Title => string.IsNullOrWhiteSpace(Description) ? $"Series {SeriesNumber}" : Description;

    public string Detail
    {
        get
        {
            string images = FrameCount > ImageCount ? $"{FrameCount} images (multi-frame)" : $"{ImageCount} images";
            string date = StudyDate is DateTime d ? $" · {d:dd MMM yyyy}" : string.Empty;
            return $"{Modality} · {images}{date}" + (UnsupportedReason is null ? string.Empty : $" · {UnsupportedReason}");
        }
    }
}

/// <summary>An image object found by a scan and the file it was read from.</summary>
internal sealed record ScannedImage(DicomDataset Dataset, string Path);

/// <summary>Result of scanning for DICOM data. Pass it to <see cref="DicomSeriesLoader.Load"/> with the chosen series.</summary>
public sealed class DicomScanResult
{
    internal DicomScanResult(IReadOnlyList<DicomSeriesSummary> series, IReadOnlyList<string> warnings,
        Dictionary<string, List<ScannedImage>> instances, string? sourcePath)
    {
        Series = series;
        Warnings = warnings;
        Instances = instances;
        SourcePath = sourcePath;
    }

    public IReadOnlyList<DicomSeriesSummary> Series { get; }
    public IReadOnlyList<string> Warnings { get; }

    /// <summary>The single folder that was scanned, if any (used when re-uploading the original files).</summary>
    public string? SourcePath { get; }

    internal Dictionary<string, List<ScannedImage>> Instances { get; }

    /// <summary>The supported series with the most images, which is the sensible default to open.</summary>
    public DicomSeriesSummary? Largest =>
        Series.Where(s => s.IsSupported).OrderByDescending(s => Math.Max(s.ImageCount, s.FrameCount)).FirstOrDefault();
}

/// <summary>
/// Reads DICOM data into a <see cref="Volume"/>: single files, folders (recursively, including DICOMDIR layouts)
/// and ZIP archives. Handles compressed transfer syntaxes via native codecs, Enhanced multi-frame CT/MR,
/// MONOCHROME1 data and series that contain scout images. All processing happens locally.
/// </summary>
public static class DicomSeriesLoader
{
    private static readonly HashSet<string> NotDicomExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".txt", ".xml", ".html", ".htm", ".pdf", ".jpg", ".jpeg", ".png", ".bmp", ".gif", ".exe", ".dll", ".ini", ".json", ".csv", ".md",
        ".nii", ".gz", ".mz3", ".log", ".db", ".lnk",
    };

    static DicomSeriesLoader() => DicomCodecs.EnsureRegistered();

    // ---- Scanning ------------------------------------------------------------------------------

    public static Task<DicomScanResult> ScanAsync(IEnumerable<string> paths, IProgress<double>? progress = null,
        CancellationToken cancellationToken = default) =>
        Task.Run(() => Scan(paths, progress, cancellationToken), cancellationToken);

    /// <summary>Finds every DICOM series in the given files, folders and ZIP archives.</summary>
    public static DicomScanResult Scan(IEnumerable<string> paths, IProgress<double>? progress = null,
        CancellationToken cancellationToken = default)
    {
        var inputs = paths.ToList();
        if (inputs.Count == 0) throw new ArgumentException("Nothing to open.", nameof(paths));
        foreach (var p in inputs)
            if (!File.Exists(p) && !Directory.Exists(p)) throw new FileNotFoundException($"Not found: {p}", p);

        var files = inputs.SelectMany(p => Directory.Exists(p)
            ? Directory.EnumerateFiles(p, "*", SearchOption.AllDirectories)
            : [p]).Distinct(StringComparer.OrdinalIgnoreCase).ToList();

        var bySeries = new Dictionary<string, List<ScannedImage>>();
        int notDicom = 0, noImage = 0;

        for (int i = 0; i < files.Count; i++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            progress?.Report((double)i / Math.Max(1, files.Count));
            string path = files[i];

            if (Path.GetExtension(path).Equals(".zip", StringComparison.OrdinalIgnoreCase))
            {
                foreach (var (ds, file) in ReadZip(path, ref notDicom, cancellationToken)) Add(ds, file);
                continue;
            }
            if (NotDicomExtensions.Contains(Path.GetExtension(path)) || Path.GetFileName(path).StartsWith('.'))
            {
                notDicom++;
                continue;
            }

            var dataset = TryOpen(path);
            if (dataset is null) notDicom++;
            else Add(dataset, path);
        }

        void Add(DicomDataset ds, string file)
        {
            if (!ds.Contains(DicomTag.PixelData))
            {
                noImage++;
                return;
            }
            string uid = ds.GetSingleValueOrDefault(DicomTag.SeriesInstanceUID, "unknown-series");
            if (!bySeries.TryGetValue(uid, out var list)) bySeries[uid] = list = new List<ScannedImage>();
            list.Add(new ScannedImage(ds, file));
        }

        var warnings = new List<string>();
        if (notDicom > 0) warnings.Add($"Skipped {notDicom} file(s) that were not DICOM.");
        if (noImage > 0) warnings.Add($"Skipped {noImage} DICOM object(s) without images (e.g. DICOMDIR or reports).");
        if (bySeries.Count == 0) throw new InvalidDataException("No DICOM images were found.");

        var summaries = bySeries.Select(kv => Summarise(kv.Key, kv.Value.Select(i => i.Dataset).ToList()))
            .OrderBy(s => s.StudyDate ?? DateTime.MaxValue).ThenBy(s => s.SeriesNumber).ToList();
        progress?.Report(1);
        string? source = inputs.Count == 1 && Directory.Exists(inputs[0]) ? inputs[0] : null;
        return new DicomScanResult(summaries, warnings, bySeries, source);
    }

    private static DicomDataset? TryOpen(string path)
    {
        try
        {
            return DicomFile.Open(path).Dataset;
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// <summary>Folder that ZIP archives are extracted to while the app runs.</summary>
    public static string ExtractRoot { get; set; } = Path.Combine(Path.GetTempPath(), "HoloRepository", "zip");

    /// <summary>
    /// Extracts an archive to a temporary folder and opens its files like any others: headers are read now and pixel
    /// data only when a series is loaded, so a large archive is not held in memory.
    /// </summary>
    private static List<(DicomDataset Dataset, string Path)> ReadZip(string zipPath, ref int notDicom, CancellationToken cancellationToken)
    {
        var found = new List<(DicomDataset, string)>();
        string folder = Path.Combine(ExtractRoot, Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        using var archive = ZipFile.OpenRead(zipPath);
        int n = 0;
        foreach (var entry in archive.Entries)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (entry.Length == 0 || entry.FullName.EndsWith('/')) continue;
            if (NotDicomExtensions.Contains(Path.GetExtension(entry.Name)))
            {
                notDicom++;
                continue;
            }
            string file = Path.Combine(folder, $"{++n:000000}.dcm");
            try
            {
                entry.ExtractToFile(file);
                if (TryOpen(file) is { } ds) found.Add((ds, file));
                else notDicom++;
            }
            catch (Exception)
            {
                notDicom++;
            }
        }
        return found;
    }

    private static DicomSeriesSummary Summarise(string uid, List<DicomDataset> items)
    {
        var first = items[0];
        int frames = items.Sum(d => d.GetSingleValueOrDefault(DicomTag.NumberOfFrames, 1));
        string? unsupported = null;
        int samples = first.GetSingleValueOrDefault<ushort>(DicomTag.SamplesPerPixel, 1);
        int bits = first.GetSingleValueOrDefault<ushort>(DicomTag.BitsAllocated, 16);
        if (samples > 1) unsupported = "colour images are not supported yet";
        else if (bits is not (8 or 16 or 32)) unsupported = $"{bits}-bit images are not supported";

        return new DicomSeriesSummary(
            uid,
            first.GetSingleValueOrDefault(DicomTag.SeriesDescription, string.Empty).Trim(),
            first.GetSingleValueOrDefault(DicomTag.Modality, "OT"),
            first.GetSingleValueOrDefault(DicomTag.PatientName, "Anonymous").Replace('^', ' ').Trim(),
            first.GetSingleValueOrDefault(DicomTag.PatientID, "UNKNOWN"),
            first.TryGetSingleValue(DicomTag.StudyDate, out DateTime date) ? date : null,
            first.GetSingleValueOrDefault(DicomTag.SeriesNumber, 0),
            items.Count,
            frames,
            unsupported);
    }

    // ---- Loading -------------------------------------------------------------------------------

    public static Task<DicomLoadResult> LoadDirectoryAsync(string directory, IProgress<double>? progress = null,
        CancellationToken cancellationToken = default) =>
        Task.Run(() => LoadDirectory(directory, progress, cancellationToken), cancellationToken);

    /// <summary>Scans a folder and loads its largest supported series.</summary>
    public static DicomLoadResult LoadDirectory(string directory, IProgress<double>? progress = null,
        CancellationToken cancellationToken = default)
    {
        if (!Directory.Exists(directory)) throw new DirectoryNotFoundException($"Folder not found: {directory}");
        var scan = Scan([directory], null, cancellationToken);
        var chosen = scan.Largest ?? throw new InvalidDataException(
            "The DICOM images found are not supported: " + scan.Series[0].UnsupportedReason + ".");
        var result = Load(scan, chosen.SeriesInstanceUid, progress, cancellationToken);
        if (scan.Series.Count > 1)
            return result with { Warnings = [.. result.Warnings, $"Found {scan.Series.Count} series; loaded the one with the most images."] };
        return result;
    }

    public static Task<DicomLoadResult> LoadAsync(DicomScanResult scan, string seriesInstanceUid, IProgress<double>? progress = null,
        CancellationToken cancellationToken = default) =>
        Task.Run(() => Load(scan, seriesInstanceUid, progress, cancellationToken), cancellationToken);

    public static DicomLoadResult Load(DicomScanResult scan, string seriesInstanceUid, IProgress<double>? progress = null,
        CancellationToken cancellationToken = default)
    {
        if (!scan.Instances.TryGetValue(seriesInstanceUid, out var items))
            throw new KeyNotFoundException("That series is not part of this scan.");
        var summary = scan.Series.First(s => s.SeriesInstanceUid == seriesInstanceUid);
        if (!summary.IsSupported) throw new NotSupportedException($"This series cannot be opened: {summary.UnsupportedReason}.");

        var warnings = scan.Warnings.ToList();
        // Every frame of every object: single-frame images, and each multi-frame object expanded into its frames.
        var all = items.SelectMany(i => i.Dataset.GetSingleValueOrDefault(DicomTag.NumberOfFrames, 1) > 1
            ? MultiFrameSlices(i, warnings)
            : [SingleFrameSlice(i, warnings)]).ToList();
        var slices = Filter(all, warnings, out bool complete);

        // Sent on unchanged only when the volume is exactly these files: single-frame images, none left out.
        // Otherwise (images left out, multi-frame objects) the loaded volume itself is exported for upload.
        IReadOnlyList<string>? sourceFiles = complete && slices.All(s => s.Frames == 1)
            ? slices.Select(s => s.Path).ToList()
            : null;
        var series = BuildVolume(slices, items[0].Dataset, scan.SourcePath, sourceFiles, warnings, progress, cancellationToken);
        progress?.Report(1);
        return new DicomLoadResult(series, warnings);
    }

    /// <summary>One image plane: which dataset/frame it comes from and where it sits in the patient.</summary>
    private sealed record Slice(DicomDataset Dataset, string Path, int Frames, int Frame, Point3? Position, Point3 Row, Point3 Column,
        double RowSpacing, double ColumnSpacing, double Slope, double Intercept, int InstanceNumber)
    {
        public (int Rows, int Columns) Size =>
            (Dataset.GetSingleValueOrDefault<ushort>(DicomTag.Rows, 0), Dataset.GetSingleValueOrDefault<ushort>(DicomTag.Columns, 0));

        public Point3 Normal => Cross(Row, Column);

        public double Distance => Position is Point3 p ? Dot(p, Normal) : InstanceNumber;
    }

    private static Slice SingleFrameSlice(ScannedImage image, List<string> warnings)
    {
        var ds = image.Dataset;
        var (row, col) = Orientation(ds) ?? (new Point3(1, 0, 0), new Point3(0, 1, 0));
        var (rs, cs) = PixelSpacing(ds, warnings);
        return new Slice(ds, image.Path, 1, 0, Position(ds), row, col, rs, cs,
            ds.GetSingleValueOrDefault(DicomTag.RescaleSlope, 1.0), ds.GetSingleValueOrDefault(DicomTag.RescaleIntercept, 0.0),
            ds.GetSingleValueOrDefault(DicomTag.InstanceNumber, 0));
    }

    /// <summary>Directions closer than this (dot product of unit vectors) count as the same orientation.</summary>
    private const double SameDirection = 0.999;

    /// <summary>
    /// Keeps one stack: the largest group of images with the same size and orientation (dropping scouts, localisers
    /// and other stacks), ordered along the normal, with one image per position (dropping other phases, echoes or
    /// time points). Orientations are compared with a tolerance, so rounding noise never splits a stack.
    /// </summary>
    private static List<Slice> Filter(List<Slice> all, List<string> warnings, out bool complete)
    {
        var groups = new List<List<Slice>>();
        foreach (var s in all)
        {
            var group = groups.FirstOrDefault(g => g[0].Size == s.Size &&
                                                   Dot(Unit(g[0].Row), Unit(s.Row)) > SameDirection &&
                                                   Dot(Unit(g[0].Column), Unit(s.Column)) > SameDirection);
            if (group is null) groups.Add([s]);
            else group.Add(s);
        }
        var kept = groups.OrderByDescending(g => g.Count).First();
        int dropped = all.Count - kept.Count;
        if (dropped > 0)
            warnings.Add($"Ignored {dropped} image(s) with a different size or orientation (for example scout images).");

        // Images in file and frame order where positions are missing; along the normal otherwise.
        var ordered = kept.All(s => s.Position is not null)
            ? kept.OrderBy(s => s.Distance).ThenBy(s => s.InstanceNumber).ThenBy(s => s.Frame).ToList()
            : kept;

        // Several images at one position (e.g. multiple phases or echoes): keep the first of each.
        var unique = new List<Slice>();
        foreach (var s in ordered)
            if (unique.Count == 0 || s.Position is null || unique[^1].Position is null || Math.Abs(unique[^1].Distance - s.Distance) > 1e-3)
                unique.Add(s);
        if (unique.Count < ordered.Count)
            warnings.Add($"The series has {ordered.Count - unique.Count} extra image(s) at positions already used (for example other phases or echoes); showing the first at each position.");
        complete = unique.Count == all.Count;
        return unique;
    }

    private static Point3 Unit(Point3 v)
    {
        double length = Math.Sqrt(Dot(v, v));
        return length > 0 ? new Point3(v.X / length, v.Y / length, v.Z / length) : v;
    }

    /// <summary>
    /// Enhanced (and legacy) multi-frame objects: one file, many frames. Position and orientation come from the
    /// functional groups; a legacy object without them uses its own position for the first frame and steps along the
    /// normal by the slice spacing for the others.
    /// </summary>
    private static List<Slice> MultiFrameSlices(ScannedImage image, List<string> warnings)
    {
        var ds = image.Dataset;
        int frames = ds.GetSingleValueOrDefault(DicomTag.NumberOfFrames, 1);
        var shared = FirstItem(ds, DicomTag.SharedFunctionalGroupsSequence);
        ds.TryGetSequence(DicomTag.PerFrameFunctionalGroupsSequence, out var perFrame);

        var slices = new List<Slice>(frames);
        for (int f = 0; f < frames; f++)
        {
            var frameGroup = perFrame is not null && f < perFrame.Items.Count ? perFrame.Items[f] : null;
            DicomDataset? Group(DicomTag tag) => (frameGroup is null ? null : FirstItem(frameGroup, tag)) ?? (shared is null ? null : FirstItem(shared, tag));

            var orientationSource = Group(DicomTag.PlaneOrientationSequence) ?? ds;
            var (row, col) = Orientation(orientationSource) ?? (new Point3(1, 0, 0), new Point3(0, 1, 0));
            var position = Group(DicomTag.PlanePositionSequence) is { } pp ? Position(pp) : null;
            var (rs, cs) = PixelSpacing(Group(DicomTag.PixelMeasuresSequence) ?? ds, f == 0 ? warnings : null);
            var transform = Group(DicomTag.PixelValueTransformationSequence) ?? ds;
            slices.Add(new Slice(ds, image.Path, frames, f, position, row, col, rs, cs,
                transform.GetSingleValueOrDefault(DicomTag.RescaleSlope, 1.0), transform.GetSingleValueOrDefault(DicomTag.RescaleIntercept, 0.0),
                ds.GetSingleValueOrDefault(DicomTag.InstanceNumber, 0)));
        }

        if (slices.All(s => s.Position is null) && Position(ds) is Point3 first)
        {
            var measures = FirstItem(ds, DicomTag.SharedFunctionalGroupsSequence) is { } sh ? FirstItem(sh, DicomTag.PixelMeasuresSequence) : null;
            double step = Spacing(measures) ?? Spacing(ds) ?? 1.0;
            var normal = Unit(slices[0].Normal);
            for (int f = 0; f < slices.Count; f++)
                slices[f] = slices[f] with { Position = new Point3(first.X + normal.X * step * f, first.Y + normal.Y * step * f, first.Z + normal.Z * step * f) };
        }
        return slices;
    }

    private static double? Spacing(DicomDataset? ds)
    {
        if (ds is null) return null;
        double spacing = ds.GetSingleValueOrDefault(DicomTag.SpacingBetweenSlices, 0.0);
        if (spacing <= 0) spacing = ds.GetSingleValueOrDefault(DicomTag.SliceThickness, 0.0);
        return spacing > 0 ? spacing : null;
    }

    private static LoadedSeries BuildVolume(List<Slice> slices, DicomDataset first, string? sourcePath, IReadOnlyList<string>? sourceFiles,
        List<string> warnings, IProgress<double>? progress, CancellationToken cancellationToken)
    {
        var head = slices[0];
        int rows = head.Dataset.GetSingleValue<ushort>(DicomTag.Rows);
        int cols = head.Dataset.GetSingleValue<ushort>(DicomTag.Columns);
        double sliceSpacing = EstimateSliceSpacing(slices, head.Dataset);

        PatientFrame frame;
        if (head.Position is Point3 origin)
        {
            frame = new PatientFrame(origin, head.Row, head.Column, head.Normal);
        }
        else
        {
            frame = PatientFrame.Identity;
            warnings.Add("The scan has no patient position, so it is placed at the origin; organs found on a server may not line up.");
        }
        var volume = new Volume(cols, rows, slices.Count, new VoxelSpacing(head.ColumnSpacing, head.RowSpacing, sliceSpacing)) { Frame = frame };

        int perSlice = rows * cols;
        // Each object is decoded once and kept until its last frame has been read.
        var decoded = new Dictionary<DicomDataset, DicomPixelData>(ReferenceEqualityComparer.Instance);
        var lastUse = new Dictionary<DicomDataset, int>(ReferenceEqualityComparer.Instance);
        for (int z = 0; z < slices.Count; z++) lastUse[slices[z].Dataset] = z;
        bool monochrome1 = first.GetSingleValueOrDefault(DicomTag.PhotometricInterpretation, "MONOCHROME2").Trim() == "MONOCHROME1";

        for (int z = 0; z < slices.Count; z++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            progress?.Report((double)z / slices.Count);
            var s = slices[z];
            if (!decoded.TryGetValue(s.Dataset, out var pixelData))
            {
                pixelData = DicomPixelData.Create(Decompress(s.Dataset));
                decoded[s.Dataset] = pixelData;
            }
            ReadFrame(pixelData, s.Frame, volume.Voxels.AsSpan(z * perSlice, perSlice), s.Slope, s.Intercept, monochrome1);
            if (lastUse[s.Dataset] == z) decoded.Remove(s.Dataset);
        }

        var metadata = new StudyMetadata
        {
            PatientName = first.GetSingleValueOrDefault(DicomTag.PatientName, "Anonymous").Replace('^', ' ').Trim(),
            PatientId = first.GetSingleValueOrDefault(DicomTag.PatientID, "UNKNOWN"),
            Modality = first.GetSingleValueOrDefault(DicomTag.Modality, "OT"),
            StudyDescription = first.GetSingleValueOrDefault(DicomTag.StudyDescription, string.Empty),
            SeriesDescription = first.GetSingleValueOrDefault(DicomTag.SeriesDescription, string.Empty),
            StudyInstanceUid = first.GetSingleValueOrDefault(DicomTag.StudyInstanceUID, string.Empty),
            SeriesInstanceUid = first.GetSingleValueOrDefault(DicomTag.SeriesInstanceUID, string.Empty),
            StudyDate = first.TryGetSingleValue(DicomTag.StudyDate, out DateTime date) ? date : null,
            Source = "DICOM",
            SourcePath = sourcePath,
            SourceFiles = sourceFiles,
            DefaultWindow = DefaultWindow(first, volume, monochrome1),
        };
        return new LoadedSeries(metadata, volume);
    }

    /// <summary>Converts compressed pixel data to explicit little endian using the registered codecs.</summary>
    private static DicomDataset Decompress(DicomDataset ds)
    {
        if (!ds.InternalTransferSyntax.IsEncapsulated) return ds;
        try
        {
            return new DicomTranscoder(ds.InternalTransferSyntax, DicomTransferSyntax.ExplicitVRLittleEndian).Transcode(ds);
        }
        catch (Exception ex)
        {
            throw new NotSupportedException(
                $"The images use a compression ({ds.InternalTransferSyntax.UID.Name}) that could not be decoded on this computer.", ex);
        }
    }

    /// <summary>Decodes one frame into <paramref name="target"/>, honouring BitsStored, sign, rescale and MONOCHROME1.</summary>
    internal static void ReadFrame(DicomPixelData pixelData, int frame, Span<short> target, double slope, double intercept, bool monochrome1)
    {
        byte[] bytes = pixelData.GetFrame(frame).Data;
        int bitsAllocated = pixelData.BitsAllocated;
        int bitsStored = Math.Clamp((int)pixelData.BitsStored, 1, bitsAllocated);
        int highBit = Math.Clamp((int)pixelData.HighBit, bitsStored - 1, bitsAllocated - 1);
        int shift = highBit + 1 - bitsStored;
        long mask = (1L << bitsStored) - 1;
        long signBit = 1L << (bitsStored - 1);
        bool signed = pixelData.PixelRepresentation == PixelRepresentation.Signed;
        int bytesPer = bitsAllocated / 8;

        for (int i = 0; i < target.Length; i++)
        {
            int o = i * bytesPer;
            if (o + bytesPer > bytes.Length) break;
            long raw = bytesPer switch
            {
                1 => bytes[o],
                2 => bytes[o] | (bytes[o + 1] << 8),
                _ => (uint)(bytes[o] | (bytes[o + 1] << 8) | (bytes[o + 2] << 16) | (bytes[o + 3] << 24)),
            };
            raw = (raw >> shift) & mask;
            if (signed && (raw & signBit) != 0) raw -= 1L << bitsStored;
            if (monochrome1) raw = signed ? -raw : mask - raw;
            target[i] = (short)Math.Clamp(raw * slope + intercept, short.MinValue, short.MaxValue);
        }
    }

    /// <summary>
    /// The window the series should open with: the one stored in the DICOM header when present, a CT preset
    /// otherwise for CT, and a percentile-based window for MR, X-ray and other modalities.
    /// </summary>
    internal static WindowLevel? DefaultWindow(DicomDataset ds, Volume volume, bool monochrome1)
    {
        if (!monochrome1 && ds.TryGetValues<double>(DicomTag.WindowCenter, out var c) && c.Length > 0 &&
            ds.TryGetValues<double>(DicomTag.WindowWidth, out var w) && w.Length > 0 && w[0] > 1)
            return new WindowLevel(c[0], w[0]);

        if (ds.GetSingleValueOrDefault(DicomTag.Modality, "OT") == "CT") return null;

        var voxels = volume.Voxels;
        int step = Math.Max(1, voxels.Length / 200_000);
        var sample = new List<short>(voxels.Length / step + 1);
        for (int i = 0; i < voxels.Length; i += step) sample.Add(voxels[i]);
        sample.Sort();
        double lo = sample[(int)(sample.Count * 0.01)], hi = sample[(int)(sample.Count * 0.99)];
        return hi - lo < 1 ? null : new WindowLevel((lo + hi) / 2, hi - lo);
    }

    private static double EstimateSliceSpacing(List<Slice> slices, DicomDataset first)
    {
        if (slices.Count > 1 && slices.All(s => s.Position is not null))
        {
            var gaps = new List<double>();
            for (int i = 1; i < slices.Count; i++) gaps.Add(Math.Abs(slices[i].Distance - slices[i - 1].Distance));
            gaps.Sort();
            double median = gaps[gaps.Count / 2];
            if (median > 1e-3) return median;
        }

        var measures = FirstItem(first, DicomTag.SharedFunctionalGroupsSequence) is { } shared ? FirstItem(shared, DicomTag.PixelMeasuresSequence) : null;
        foreach (var source in new[] { measures, first })
        {
            if (source is null) continue;
            double spacing = source.GetSingleValueOrDefault(DicomTag.SpacingBetweenSlices, 0.0);
            if (spacing <= 0) spacing = source.GetSingleValueOrDefault(DicomTag.SliceThickness, 0.0);
            if (spacing > 0) return spacing;
        }
        return 1.0;
    }

    private static (double Row, double Column) PixelSpacing(DicomDataset ds, List<string>? warnings)
    {
        if (ds.TryGetValues<double>(DicomTag.PixelSpacing, out var ps) && ps.Length >= 2 && ps[0] > 0 && ps[1] > 0) return (ps[0], ps[1]);
        if (ds.TryGetValues<double>(DicomTag.ImagerPixelSpacing, out var ips) && ips.Length >= 2 && ips[0] > 0 && ips[1] > 0) return (ips[0], ips[1]);
        if (warnings is not null && !warnings.Contains(MissingSpacing)) warnings.Add(MissingSpacing);
        return (1, 1);
    }

    private const string MissingSpacing = "Pixel spacing is missing; measurements assume 1 mm pixels.";

    private static Point3? Position(DicomDataset ds) =>
        ds.TryGetValues<double>(DicomTag.ImagePositionPatient, out var p) && p.Length >= 3 ? new Point3(p[0], p[1], p[2]) : null;

    private static (Point3 Row, Point3 Column)? Orientation(DicomDataset ds) =>
        ds.TryGetValues<double>(DicomTag.ImageOrientationPatient, out var o) && o.Length >= 6
            ? (new Point3(o[0], o[1], o[2]), new Point3(o[3], o[4], o[5]))
            : null;

    private static DicomDataset? FirstItem(DicomDataset ds, DicomTag sequence) =>
        ds.TryGetSequence(sequence, out var seq) && seq.Items.Count > 0 ? seq.Items[0] : null;

    private static Point3 Cross(Point3 a, Point3 b) => new(a.Y * b.Z - a.Z * b.Y, a.Z * b.X - a.X * b.Z, a.X * b.Y - a.Y * b.X);

    private static double Dot(Point3 a, Point3 b) => a.X * b.X + a.Y * b.Y + a.Z * b.Z;
}
