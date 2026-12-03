using FellowOakDicom;
using HoloRepository.Core.Imaging;

namespace HoloRepository.Core.Tests;

public sealed class TempDir : IDisposable
{
    public TempDir() => Directory.CreateDirectory(Path);

    public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "holo-tests-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        try { Directory.Delete(Path, true); } catch (IOException) { }
    }
}

public class DicomRoundTripTests
{
    [Fact]
    public void Written_series_loads_back_with_same_geometry_and_values()
    {
        using var dir = new TempDir();
        var series = PhantomGenerator.CreateChestSeries(32, 24, 12);
        var files = DicomSeriesWriter.Write(series, dir.Path);
        Assert.Equal(12, files.Count);

        // A stray non-DICOM file should be skipped with a warning.
        File.WriteAllText(System.IO.Path.Combine(dir.Path, "readme.txt"), "not dicom");

        var result = DicomSeriesLoader.LoadDirectory(dir.Path);
        var v = result.Series.Volume;
        Assert.Equal(series.Volume.Width, v.Width);
        Assert.Equal(series.Volume.Height, v.Height);
        Assert.Equal(series.Volume.Depth, v.Depth);
        Assert.Equal(series.Volume.Spacing.X, v.Spacing.X, 4);
        Assert.Equal(series.Volume.Spacing.Y, v.Spacing.Y, 4);
        Assert.Equal(series.Volume.Spacing.Z, v.Spacing.Z, 4);
        Assert.Equal(series.Volume.Voxels, v.Voxels);
        Assert.Equal("PHANTOM CHEST", result.Series.Metadata.PatientName);
        Assert.Equal("CT", result.Series.Metadata.Modality);
        Assert.Contains(result.Warnings, w => w.Contains("Skipped 1"));
    }

    [Fact]
    public async Task Loader_orders_slices_by_position_not_file_name()
    {
        using var dir = new TempDir();
        var series = PhantomGenerator.CreateChestSeries(16, 16, 6);
        var files = await DicomSeriesWriter.WriteAsync(series, dir.Path);
        // Reverse the file names so alphabetical order disagrees with anatomical order.
        for (int i = 0; i < files.Count; i++) File.Move(files[i], System.IO.Path.Combine(dir.Path, $"tmp{i}.dcm"));
        for (int i = 0; i < files.Count; i++)
            File.Move(System.IO.Path.Combine(dir.Path, $"tmp{i}.dcm"), System.IO.Path.Combine(dir.Path, $"z{files.Count - i:00}.dcm"));

        double lastProgress = 0;
        var progress = new SynchronousProgress(p => lastProgress = p);
        var result = await DicomSeriesLoader.LoadDirectoryAsync(dir.Path, progress);
        Assert.Equal(series.Volume.Voxels, result.Series.Volume.Voxels);
        Assert.Equal(1, lastProgress);
    }

    [Fact]
    public void Loader_applies_rescale_and_picks_largest_series()
    {
        using var dir = new TempDir();
        var big = new LoadedSeries(new StudyMetadata { SeriesInstanceUid = "1.2.3.1" }, Filled(8, 8, 4, 100));
        var small = new LoadedSeries(new StudyMetadata { SeriesInstanceUid = "1.2.3.2" }, Filled(8, 8, 2, 5));
        DicomSeriesWriter.Write(big, System.IO.Path.Combine(dir.Path, "a"));
        DicomSeriesWriter.Write(small, System.IO.Path.Combine(dir.Path, "b"));

        // Rewrite one slice of the big series with slope 2 / intercept -10.
        var first = System.IO.Path.Combine(dir.Path, "a", "IM0001.dcm");
        var f = DicomFile.Open(first);
        f.Dataset.AddOrUpdate(DicomTag.RescaleSlope, "2");
        f.Dataset.AddOrUpdate(DicomTag.RescaleIntercept, "-10");
        f.Save(first);

        var result = DicomSeriesLoader.LoadDirectory(dir.Path);
        Assert.Equal(4, result.Series.Volume.Depth);
        Assert.Equal(190, result.Series.Volume[0, 0, 0]);
        Assert.Equal(100, result.Series.Volume[0, 0, 1]);
        Assert.Contains(result.Warnings, w => w.Contains("2 series"));
    }

    [Fact]
    public void Loader_reports_missing_folder_and_empty_folder()
    {
        Assert.Throws<DirectoryNotFoundException>(() => DicomSeriesLoader.LoadDirectory("Z:\\definitely\\missing\\folder"));
        using var dir = new TempDir();
        Assert.Throws<InvalidDataException>(() => DicomSeriesLoader.LoadDirectory(dir.Path));
    }

    [Fact]
    public void Loader_honours_cancellation()
    {
        using var dir = new TempDir();
        DicomSeriesWriter.Write(new LoadedSeries(new StudyMetadata(), Filled(4, 4, 2, 1)), dir.Path);
        using var cts = new CancellationTokenSource();
        cts.Cancel();
        Assert.ThrowsAny<OperationCanceledException>(() => DicomSeriesLoader.LoadDirectory(dir.Path, null, cts.Token));
    }

    [Fact]
    public void Exported_series_gets_its_own_series_uid_and_does_not_merge_with_its_source()
    {
        using var dir = new TempDir();
        DicomSeriesWriter.Write(PhantomGenerator.CreateChestSeries(8, 8, 4), dir.Path);
        var loaded = DicomSeriesLoader.LoadDirectory(dir.Path).Series;

        // Export into a child folder, then open the parent again.
        DicomSeriesWriter.Write(loaded, System.IO.Path.Combine(dir.Path, "export"));
        var exported = DicomSeriesLoader.LoadDirectory(System.IO.Path.Combine(dir.Path, "export")).Series;
        Assert.NotEqual(loaded.Metadata.SeriesInstanceUid, exported.Metadata.SeriesInstanceUid);
        Assert.Equal(loaded.Metadata.StudyInstanceUid, exported.Metadata.StudyInstanceUid);

        var reopened = DicomSeriesLoader.LoadDirectory(dir.Path);
        Assert.Equal(4, reopened.Series.Volume.Depth);
        Assert.Contains(reopened.Warnings, w => w.Contains("2 series"));
    }

    [Fact]
    public void Images_of_another_size_in_the_series_are_left_out()
    {
        using var dir = new TempDir();
        var files = DicomSeriesWriter.Write(new LoadedSeries(new StudyMetadata(), Filled(8, 8, 4, 100)), dir.Path).ToList();
        var other = DicomSeriesWriter.Write(new LoadedSeries(new StudyMetadata(), Filled(4, 4, 2, 7)), System.IO.Path.Combine(dir.Path, "small"));
        // Same series UID as the 8 x 8 images.
        string uid = DicomFile.Open(files[0]).Dataset.GetString(DicomTag.SeriesInstanceUID);
        foreach (var path in other)
        {
            var f = DicomFile.Open(path);
            f.Dataset.AddOrUpdate(DicomTag.SeriesInstanceUID, uid);
            f.Dataset.AddOrUpdate(DicomTag.ImagePositionPatient, "0", "0", "0.5");
            f.Save(path);
        }

        var result = DicomSeriesLoader.LoadDirectory(dir.Path);
        Assert.Equal((8, 8, 4), (result.Series.Volume.Width, result.Series.Volume.Height, result.Series.Volume.Depth));
        Assert.All(result.Series.Volume.Voxels, v => Assert.Equal(100, v));
        Assert.Contains(result.Warnings, w => w.Contains("Ignored 2 image(s) with a different size"));
    }

    [Fact]
    public void Every_frame_of_a_series_split_over_multi_frame_files_is_read()
    {
        using var dir = new TempDir();
        string uid = DicomUIDGenerator.GenerateDerivedFromUUID().UID;
        for (int file = 0; file < 2; file++)
        {
            var ds = new DicomDataset(DicomTransferSyntax.ExplicitVRLittleEndian)
            {
                { DicomTag.SOPClassUID, DicomUID.EnhancedCTImageStorage },
                { DicomTag.SOPInstanceUID, DicomUIDGenerator.GenerateDerivedFromUUID() },
                { DicomTag.SeriesInstanceUID, uid },
                { DicomTag.InstanceNumber, file + 1 },
                { DicomTag.Rows, (ushort)2 },
                { DicomTag.Columns, (ushort)2 },
                { DicomTag.SamplesPerPixel, (ushort)1 },
                { DicomTag.PhotometricInterpretation, "MONOCHROME2" },
                { DicomTag.BitsAllocated, (ushort)16 },
                { DicomTag.BitsStored, (ushort)16 },
                { DicomTag.HighBit, (ushort)15 },
                { DicomTag.PixelRepresentation, (ushort)1 },
                { DicomTag.NumberOfFrames, 3 },
                { DicomTag.SliceThickness, "2" },
                { DicomTag.ImagePositionPatient, new[] { "0", "0", (file * 6).ToString() } },
            };
            var pixels = FellowOakDicom.Imaging.DicomPixelData.Create(ds, true);
            for (int frame = 0; frame < 3; frame++)
            {
                short value = (short)(file * 10 + frame);
                var bytes = new byte[8];
                for (int i = 0; i < 4; i++) BitConverter.GetBytes(value).CopyTo(bytes, i * 2);
                pixels.AddFrame(new FellowOakDicom.IO.Buffer.MemoryByteBuffer(bytes));
            }
            new DicomFile(ds).Save(System.IO.Path.Combine(dir.Path, $"mf{file}.dcm"));
        }

        var result = DicomSeriesLoader.LoadDirectory(dir.Path);
        var v = result.Series.Volume;
        Assert.Equal(6, v.Depth);
        Assert.Equal(new short[] { 0, 1, 2, 10, 11, 12 }, Enumerable.Range(0, 6).Select(z => v[0, 0, z]).ToArray());
        // Legacy multi-frame objects without functional groups step along the normal from their own position.
        Assert.Equal(new Point3(0, 0, 0), v.Frame.Origin);
        Assert.Equal(2, v.Spacing.Z, 3);
    }

    private static Volume Filled(int w, int h, int d, short value)
    {
        var v = new Volume(w, h, d, new VoxelSpacing(0.5, 0.5, 2));
        Array.Fill(v.Voxels, value);
        return v;
    }

    private sealed class SynchronousProgress(Action<double> report) : IProgress<double>
    {
        public void Report(double value) => report(value);
    }
}
