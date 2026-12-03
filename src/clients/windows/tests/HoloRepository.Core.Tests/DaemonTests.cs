using System.Runtime.InteropServices;
using HoloRepository.Core.Daemon;
using HoloRepository.Core.Imaging;

namespace HoloRepository.Core.Tests;

public class HardwareProbeTests
{
    [Fact]
    public void Detects_vendor_runtimes_from_system_directory()
    {
        var present = new HashSet<string> { Path.Combine("C:\\sys", "nvcuda.dll") };
        var probe = new HardwareProbe(present.Contains, Architecture.X64, "C:\\sys");
        var caps = probe.Probe(ComputeBackend.Cpu);

        Assert.True(caps.Single(c => c.Backend == ComputeBackend.Cpu).Active);
        Assert.Equal("NVIDIA CUDA", caps.Single(c => c.Backend == ComputeBackend.NvidiaCuda).Name);
        Assert.All(Enum.GetValues<ComputeBackend>(), b => Assert.False(string.IsNullOrEmpty(b.DisplayName())));
        Assert.True(caps.Single(c => c.Backend == ComputeBackend.NvidiaCuda).Detected);
        Assert.False(caps.Single(c => c.Backend == ComputeBackend.IntelArc).Detected);
        Assert.False(caps.Single(c => c.Backend == ComputeBackend.RtxSparkArm).Detected);
    }

    [Fact]
    public void Arm64_and_intel_runtime_are_reported()
    {
        var probe = new HardwareProbe(p => p.EndsWith("ze_loader.dll"), Architecture.Arm64, "C:\\sys");
        var caps = probe.Probe(ComputeBackend.Cpu);
        Assert.True(caps.Single(c => c.Backend == ComputeBackend.IntelArc).Detected);
        Assert.True(caps.Single(c => c.Backend == ComputeBackend.RtxSparkArm).Detected);
        Assert.NotNull(new HardwareProbe().Probe(ComputeBackend.Cpu));
    }
}

public class InProcessDaemonTests
{
    [Fact]
    public async Task Loads_sample_serves_slices_and_renders()
    {
        var daemon = new InProcessDaemonClient(new HardwareProbe(_ => false, Architecture.X64, "C:\\sys"));
        var info = await daemon.LoadSampleAsync();

        Assert.Single(daemon.LoadedSeries);
        Assert.True(info.Metadata.IsSynthetic);
        Assert.Contains("×", info.Dimensions);
        Assert.Contains("mm", info.SpacingText);

        var status = await daemon.GetStatusAsync();
        Assert.True(status.Online);
        Assert.True(status.CloudEgressDisabled);
        Assert.Equal(1, status.LoadedSeriesCount);
        Assert.Equal(4, status.Backends.Count);

        var slice = await daemon.GetSliceAsync(info.Id, SlicePlane.Coronal, 10);
        Assert.Equal(info.Width, slice.Width);
        Assert.Equal(info.Depth, slice.Height);

        var img = await daemon.RenderVolumeAsync(info.Id, new VolumeRenderRequest(10, 5, 24, WindowLevel.Bone));
        Assert.Equal(24, img.Width);
        Assert.Same(daemon.GetGeometry(info.Id), daemon.GetGeometry(info.Id));
        Assert.Equal("CT", daemon.GetMetadata(info.Id).Modality);
        Assert.Equal(ComputeBackend.Cpu, daemon.PreferredBackend);
    }

    [Fact]
    public async Task Exports_and_reimports_dicom()
    {
        using var dir = new TempDir();
        var daemon = new InProcessDaemonClient();
        var sample = await daemon.LoadSampleAsync();
        await daemon.ExportSeriesAsDicomAsync(sample.Id, dir.Path);
        var loaded = await daemon.LoadDicomDirectoryAsync(dir.Path);
        Assert.Equal(sample.Depth, loaded.Depth);
        Assert.Equal(2, daemon.LoadedSeries.Count);
        Assert.Equal("DICOM", loaded.Metadata.Source);

        var scan = await daemon.ScanDicomAsync([dir.Path]);
        var again = await daemon.LoadDicomSeriesAsync(scan, scan.Largest!.SeriesInstanceUid);
        Assert.Equal(sample.Depth, again.Depth);
        Assert.Equal(3, daemon.LoadedSeries.Count);
    }

    [Fact]
    public async Task Unknown_series_throws()
    {
        var daemon = new InProcessDaemonClient();
        await Assert.ThrowsAsync<KeyNotFoundException>(() => daemon.GetSliceAsync("nope", SlicePlane.Axial, 0));
    }
}
