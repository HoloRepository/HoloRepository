using FellowOakDicom;
using FellowOakDicom.Imaging;
using FellowOakDicom.Imaging.Codec;

namespace HoloRepository.Core.Imaging;

public sealed record DicomLoadResult(LoadedSeries Series, IReadOnlyList<string> Warnings);

/// <summary>
/// Reads a folder of DICOM files into a <see cref="Volume"/>. Files are grouped by SeriesInstanceUID,
/// the largest series is chosen and slices are ordered along the slice normal.
/// All processing happens locally; no pixel data leaves the machine.
/// </summary>
public static class DicomSeriesLoader
{
    private sealed record SliceFile(string Path, DicomDataset Dataset, double Position, int InstanceNumber, int Frames);

    public static Task<DicomLoadResult> LoadDirectoryAsync(string directory, IProgress<double>? progress = null,
        CancellationToken cancellationToken = default) =>
        Task.Run(() => LoadDirectory(directory, progress, cancellationToken), cancellationToken);

    public static DicomLoadResult LoadDirectory(string directory, IProgress<double>? progress = null,
        CancellationToken cancellationToken = default)
    {
        if (!Directory.Exists(directory))
            throw new DirectoryNotFoundException($"Folder not found: {directory}");

        var warnings = new List<string>();
        var files = Directory.EnumerateFiles(directory, "*", SearchOption.AllDirectories).ToList();
        var bySeries = new Dictionary<string, List<SliceFile>>();
        int skipped = 0;

        for (int i = 0; i < files.Count; i++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            progress?.Report(0.6 * i / Math.Max(1, files.Count));

            DicomFile file;
            try
            {
                if (!DicomFile.HasValidHeader(files[i]))
                {
                    skipped++;
                    continue;
                }
                file = DicomFile.Open(files[i]);
            }
            catch (Exception)
            {
                skipped++;
                continue;
            }

            var ds = file.Dataset;
            if (!ds.Contains(DicomTag.PixelData))
            {
                skipped++;
                continue;
            }

            string uid = ds.GetSingleValueOrDefault(DicomTag.SeriesInstanceUID, "unknown-series");
            if (!bySeries.TryGetValue(uid, out var list)) bySeries[uid] = list = new List<SliceFile>();
            list.Add(new SliceFile(files[i], ds, SlicePosition(ds), ds.GetSingleValueOrDefault(DicomTag.InstanceNumber, 0),
                ds.GetSingleValueOrDefault(DicomTag.NumberOfFrames, 1)));
        }

        if (skipped > 0) warnings.Add($"Skipped {skipped} file(s) that were not DICOM images.");
        if (bySeries.Count == 0)
            throw new InvalidDataException("No DICOM image files were found in the selected folder.");
        if (bySeries.Count > 1)
            warnings.Add($"Found {bySeries.Count} series; loaded the one with the most images.");

        var slices = bySeries.Values.OrderByDescending(l => l.Count).First()
            .OrderBy(s => s.Position).ThenBy(s => s.InstanceNumber).ToList();

        var result = BuildVolume(directory, slices, warnings, progress, cancellationToken);
        progress?.Report(1);
        return new DicomLoadResult(result, warnings);
    }

    private static LoadedSeries BuildVolume(string sourceDirectory, List<SliceFile> slices, List<string> warnings, IProgress<double>? progress,
        CancellationToken cancellationToken)
    {
        // Every slice must have the same size: keep the most common one (a reconstruction or localizer of another
        // size sharing the series UID would otherwise be read with the wrong row length).
        var bySize = slices.GroupBy(s => (Rows: s.Dataset.GetSingleValueOrDefault<ushort>(DicomTag.Rows, 0),
                                          Cols: s.Dataset.GetSingleValueOrDefault<ushort>(DicomTag.Columns, 0)))
                           .OrderByDescending(g => g.Count()).ToList();
        bool complete = true;
        if (bySize.Count > 1)
        {
            complete = false;
            int dropped = slices.Count - bySize[0].Count();
            warnings.Add($"Left out {dropped} image(s) of a different size from the rest of the series.");
            slices = bySize[0].ToList();
        }

        var first = slices[0].Dataset;
        int rows = first.GetSingleValue<ushort>(DicomTag.Rows);
        int cols = first.GetSingleValue<ushort>(DicomTag.Columns);

        double rowSpacing = 1, colSpacing = 1;
        if (first.TryGetValues<double>(DicomTag.PixelSpacing, out var ps) && ps.Length >= 2)
        {
            rowSpacing = ps[0];
            colSpacing = ps[1];
        }
        else
        {
            warnings.Add("PixelSpacing missing; assuming 1 mm pixels.");
        }

        // Multi-frame objects store slices as frames. Every frame of every file is read: a series split over several
        // multi-frame files keeps its files in order and their frames in order within each file.
        bool multiFrame = slices.Any(s => s.Frames > 1);
        var frames = slices.SelectMany(s => Enumerable.Range(0, Math.Max(1, s.Frames)).Select(f => (s.Dataset, Frame: f))).ToList();
        if (multiFrame && slices.Count > 1)
            warnings.Add($"The series is split over {slices.Count} multi-frame files; their frames were stacked in file order.");
        int depth = frames.Count;
        double sliceSpacing = EstimateSliceSpacing(slices, first, multiFrame);

        var volume = new Volume(cols, rows, depth, new VoxelSpacing(colSpacing, rowSpacing, sliceSpacing))
        {
            Frame = FrameOf(first, warnings),
        };
        int perSlice = rows * cols;

        // Compressed files are decompressed once, not once per frame.
        var decoded = new Dictionary<DicomDataset, DicomDataset>(ReferenceEqualityComparer.Instance);
        for (int z = 0; z < depth; z++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            progress?.Report(0.6 + 0.4 * z / depth);

            var (source, frame) = frames[z];
            if (!decoded.TryGetValue(source, out var ds)) decoded[source] = ds = Decode(source);
            var pixels = ReadFrame(ds, frame, perSlice);
            Array.Copy(pixels, 0, volume.Voxels, (long)z * perSlice, perSlice);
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
            Source = "DICOM folder",
            SourcePath = sourceDirectory,
            // The exact files of this series, for sending it on unchanged. Not set when the volume differs from them
            // (images left out) or is stored as multi-frame objects: then the volume itself is exported instead.
            SourceFiles = complete && !multiFrame ? slices.Select(s => s.Path).ToList() : null,
        };
        return new LoadedSeries(metadata, volume);
    }

    /// <summary>The dataset with uncompressed pixel data (itself when it is not compressed).</summary>
    private static DicomDataset Decode(DicomDataset ds)
    {
        if (!ds.InternalTransferSyntax.IsEncapsulated) return ds;
        try
        {
            return ds.Clone(DicomTransferSyntax.ExplicitVRLittleEndian);
        }
        catch (Exception ex)
        {
            throw new NotSupportedException(
                $"Compressed transfer syntax '{ds.InternalTransferSyntax.UID.Name}' is not supported by this prototype.", ex);
        }
    }

    private static short[] ReadFrame(DicomDataset ds, int frame, int expected)
    {
        var pixelData = DicomPixelData.Create(ds);
        byte[] bytes = pixelData.GetFrame(frame).Data;
        double slope = ds.GetSingleValueOrDefault(DicomTag.RescaleSlope, 1.0);
        double intercept = ds.GetSingleValueOrDefault(DicomTag.RescaleIntercept, 0.0);
        bool signed = pixelData.PixelRepresentation == PixelRepresentation.Signed;
        int bitsAllocated = pixelData.BitsAllocated;

        var result = new short[expected];
        for (int i = 0; i < expected; i++)
        {
            double raw;
            if (bitsAllocated == 16)
            {
                int o = i * 2;
                if (o + 1 >= bytes.Length) break;
                ushort u = (ushort)(bytes[o] | (bytes[o + 1] << 8));
                raw = signed ? (short)u : u;
            }
            else if (bitsAllocated == 8)
            {
                if (i >= bytes.Length) break;
                raw = signed ? (sbyte)bytes[i] : bytes[i];
            }
            else
            {
                throw new NotSupportedException($"BitsAllocated={bitsAllocated} is not supported.");
            }

            result[i] = (short)Math.Clamp(raw * slope + intercept, short.MinValue, short.MaxValue);
        }
        return result;
    }

    /// <summary>
    /// Patient frame from the first (most inferior along the normal) slice's position and orientation. Enhanced
    /// multi-frame objects keep these in their functional groups (the first frame's, or the shared ones).
    /// </summary>
    private static PatientFrame FrameOf(DicomDataset first, List<string> warnings)
    {
        double[]? pos = Values(first, DicomTag.ImagePositionPatient, DicomTag.PlanePositionSequence, 3);
        double[]? o = Values(first, DicomTag.ImageOrientationPatient, DicomTag.PlaneOrientationSequence, 6);
        if (pos is null)
        {
            warnings.Add("The scan has no patient position, so it is placed at the origin; organs found on a server may not line up.");
            return PatientFrame.Identity;
        }
        var origin = new Point3(pos[0], pos[1], pos[2]);
        if (o is null)
        {
            warnings.Add("The scan has no orientation, so axial orientation is assumed.");
            return PatientFrame.Identity with { Origin = origin };
        }

        var row = new Point3(o[0], o[1], o[2]);
        var col = new Point3(o[3], o[4], o[5]);
        var normal = new Point3(row.Y * col.Z - row.Z * col.Y, row.Z * col.X - row.X * col.Z, row.X * col.Y - row.Y * col.X);
        return new PatientFrame(origin, row, col, normal);
    }

    /// <summary>
    /// A tag's values from the dataset itself, else from the first frame's or the shared functional groups (enhanced
    /// multi-frame objects), e.g. ImagePositionPatient inside PerFrameFunctionalGroupsSequence / PlanePositionSequence.
    /// </summary>
    private static double[]? Values(DicomDataset ds, DicomTag tag, DicomTag macro, int count)
    {
        if (ds.TryGetValues<double>(tag, out var direct) && direct.Length >= count) return direct;
        foreach (var groups in new[] { DicomTag.PerFrameFunctionalGroupsSequence, DicomTag.SharedFunctionalGroupsSequence })
        {
            if (!ds.TryGetSequence(groups, out var seq) || seq.Items.Count == 0) continue;
            if (seq.Items[0].TryGetSequence(macro, out var m) && m.Items.Count > 0 &&
                m.Items[0].TryGetValues<double>(tag, out var v) && v.Length >= count)
                return v;
        }
        return null;
    }

    /// <summary>Distance of the slice along its normal, so slices sort correctly for any acquisition plane.</summary>
    private static double SlicePosition(DicomDataset ds)
    {
        if (ds.TryGetValues<double>(DicomTag.ImagePositionPatient, out var pos) && pos.Length >= 3)
        {
            if (ds.TryGetValues<double>(DicomTag.ImageOrientationPatient, out var o) && o.Length >= 6)
            {
                double nx = o[1] * o[5] - o[2] * o[4];
                double ny = o[2] * o[3] - o[0] * o[5];
                double nz = o[0] * o[4] - o[1] * o[3];
                return pos[0] * nx + pos[1] * ny + pos[2] * nz;
            }
            return pos[2];
        }
        return ds.GetSingleValueOrDefault(DicomTag.InstanceNumber, 0);
    }

    private static double EstimateSliceSpacing(List<SliceFile> slices, DicomDataset first, bool multiFrame)
    {
        if (!multiFrame && slices.Count > 1)
        {
            var gaps = new List<double>();
            for (int i = 1; i < slices.Count; i++)
                gaps.Add(Math.Abs(slices[i].Position - slices[i - 1].Position));
            gaps.Sort();
            double median = gaps[gaps.Count / 2];
            if (median > 1e-3) return median;
        }

        double spacing = first.GetSingleValueOrDefault(DicomTag.SpacingBetweenSlices, 0.0);
        if (spacing <= 0) spacing = first.GetSingleValueOrDefault(DicomTag.SliceThickness, 1.0);
        return spacing > 0 ? spacing : 1.0;
    }
}
