using System.Text.Json;
using System.Net;
using System.Text;
using HoloRepository.Core.Imaging;
using HoloRepository.Core.Segmentation;

namespace HoloRepository.Core.Tests;

public class PatientFrameTests
{
    [Fact]
    public void Identity_frame_round_trips_and_converts_ras()
    {
        var v = new Volume(4, 4, 4, new VoxelSpacing(1, 2, 3));
        var p = v.ToPatient(v.VoxelToMm(1, 2, 3));
        Assert.Equal(new Point3(1, 4, 9), p);
        var back = v.FromPatient(p);
        Assert.Equal(v.VoxelToMm(1, 2, 3).X, back.X, 6);
        Assert.Equal(new Point3(-1, -2, 3), PatientFrame.RasToLps(new Point3(1, 2, 3)));
        Assert.Equal(new Point3(1, 2, 3), PatientFrame.LpsToRas(PatientFrame.RasToLps(new Point3(1, 2, 3))));
    }

    [Fact]
    public void Dicom_round_trip_preserves_frame()
    {
        using var dir = new TempDir();
        var vol = new Volume(8, 8, 4, new VoxelSpacing(1, 1, 2))
        {
            Frame = new PatientFrame(new Point3(-100, -50, 20), new Point3(1, 0, 0), new Point3(0, 1, 0), new Point3(0, 0, 1)),
        };
        DicomSeriesWriter.Write(new LoadedSeries(new StudyMetadata(), vol), dir.Path);
        var loaded = DicomSeriesLoader.LoadDirectory(dir.Path).Series;
        Assert.Equal(new Point3(-100, -50, 20), loaded.Volume.Frame.Origin);
        Assert.Equal(dir.Path, loaded.Metadata.SourcePath);
    }
}

public class NiftiTests
{
    private static double[] LpsAlignedAffine(VoxelSpacing s) => [-s.X, 0, 0, 0, 0, -s.Y, 0, 0, 0, 0, s.Z, 0];

    [Fact]
    public void Writes_and_reads_header_data_and_gzip()
    {
        var data = Enumerable.Range(0, 24).Select(i => (float)i).ToArray();
        var ms = new MemoryStream();
        NiftiImage.Write(ms, 2, 3, 4, data, [2, 0, 0, 10, 0, 3, 0, 20, 0, 0, 4, 30]);
        var img = NiftiImage.Read(new MemoryStream(ms.ToArray()));
        Assert.Equal((2, 3, 4), (img.Nx, img.Ny, img.Nz));
        Assert.Equal(23, img[1, 2, 3]);
        Assert.Equal(new Point3(12, 23, 34), img.VoxelToRas(1, 1, 1));
        var (i, j, k) = img.RasToVoxel(new Point3(12, 23, 34));
        Assert.Equal(1, i, 6);
        Assert.Equal(1, j, 6);
        Assert.Equal(1, k, 6);
        Assert.Equal((2.0, 3.0, 4.0), img.PixelDimensions);

        var gz = new MemoryStream();
        using (var g = new System.IO.Compression.GZipStream(gz, System.IO.Compression.CompressionLevel.Fastest, true))
            g.Write(ms.ToArray());
        Assert.Equal(23, NiftiImage.Read(new MemoryStream(gz.ToArray()))[1, 2, 3]);
    }

    [Fact]
    public void Rejects_invalid_files()
    {
        Assert.Throws<InvalidDataException>(() => NiftiImage.Read(new MemoryStream(new byte[10])));
        Assert.Throws<InvalidDataException>(() => NiftiImage.Read(new MemoryStream(new byte[400])));
    }

    [Fact]
    public void Label_map_resamples_onto_matching_volume()
    {
        var vol = new Volume(10, 8, 6, new VoxelSpacing(2, 2, 3));
        var labels = new float[10 * 8 * 6];
        labels[(3 * 8 + 4) * 10 + 5] = 7;
        var ms = new MemoryStream();
        NiftiImage.Write(ms, 10, 8, 6, labels, LpsAlignedAffine(vol.Spacing), asLabels: true);
        var img = NiftiImage.Read(new MemoryStream(ms.ToArray()));
        var resampled = img.ResampleLabelsTo(vol);
        Assert.Equal(7, resampled[vol.IndexOf(5, 4, 3)]);
        Assert.Equal(1, resampled.Count(b => b != 0));
    }

    [Fact]
    public void ToSeries_reorients_ras_data_to_lps_display_order()
    {
        // i increases to the patient's right (RAS +x), so the viewer must flip it.
        var data = new float[3 * 2 * 2];
        data[(0 * 2 + 0) * 3 + 2] = 99; // i = 2 (most rightward), j = 0, k = 0
        var ms = new MemoryStream();
        NiftiImage.Write(ms, 3, 2, 2, data, [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0]);
        var series = NiftiImage.Read(new MemoryStream(ms.ToArray())).ToSeries(new StudyMetadata());
        var v = series.Volume;
        // RAS (2,0,0) → LPS (-2,0,0): x is most negative (patient right) → output x = 0; j = 0 is most posterior? no:
        // RAS +y is anterior, so LPS y = -j; j = 0 is the most posterior → output y = last row.
        Assert.Equal(99, v[0, 1, 0]);
        Assert.Equal(new Point3(1, 0, 0), v.Frame.XDirection);
        var back = PatientFrame.LpsToRas(v.ToPatient(v.VoxelToMm(0, 1, 0)));
        Assert.Equal(new Point3(2, 0, 0), back);
    }

    [Fact]
    public void Qform_and_fallback_affines_are_supported()
    {
        var ms = new MemoryStream();
        NiftiImage.Write(ms, 2, 2, 2, new float[8], [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0]);
        var bytes = ms.ToArray();
        // Switch to qform with identity quaternion and offset (5, 6, 7).
        BitConverter.GetBytes((short)0).CopyTo(bytes, 254);
        BitConverter.GetBytes((short)1).CopyTo(bytes, 252);
        BitConverter.GetBytes(5f).CopyTo(bytes, 268);
        BitConverter.GetBytes(6f).CopyTo(bytes, 272);
        BitConverter.GetBytes(7f).CopyTo(bytes, 276);
        Assert.Equal(new Point3(6, 7, 8), NiftiImage.Read(new MemoryStream(bytes)).VoxelToRas(1, 1, 1));

        BitConverter.GetBytes((short)0).CopyTo(bytes, 252);
        Assert.Equal(new Point3(1, 1, 1), NiftiImage.Read(new MemoryStream(bytes)).VoxelToRas(1, 1, 1));
    }
}

public class MeshTests
{
    private static SurfaceMesh Cube(float c, float h) =>
        new(
        [
            c - h, c - h, c - h, c + h, c - h, c - h, c + h, c + h, c - h, c - h, c + h, c - h,
            c - h, c - h, c + h, c + h, c - h, c + h, c + h, c + h, c + h, c - h, c + h, c + h,
        ],
        [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7, 0, 1, 5, 0, 5, 4, 3, 2, 6, 3, 6, 7, 0, 3, 7, 0, 7, 4, 1, 2, 6, 1, 6, 5]);

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void Mz3_round_trips(bool gzip)
    {
        var mesh = Cube(5, 1);
        var ms = new MemoryStream();
        Mz3.Write(ms, mesh, gzip);
        var read = Mz3.Read(new MemoryStream(ms.ToArray()));
        Assert.Equal(mesh.Vertices, read.Vertices);
        Assert.Equal(mesh.Indices, read.Indices);
        Assert.Equal(12, read.TriangleCount);
        Assert.Throws<InvalidDataException>(() => Mz3.Read(new MemoryStream(new byte[20])));
    }

    [Fact]
    public void Mesh_validates_and_transforms()
    {
        Assert.Throws<ArgumentException>(() => new SurfaceMesh(new float[4], []));
        Assert.Throws<InvalidDataException>(() => new SurfaceMesh(new float[3], [0, 1, 2]));
        var moved = Cube(0, 1).Transform(p => new Point3(p.X + 10, p.Y, p.Z));
        var (min, max) = moved.Bounds();
        Assert.Equal(9, min.X, 5);
        Assert.Equal(11, max.X, 5);
    }

    [Fact]
    public void Surface_extractor_wraps_a_labelled_sphere()
    {
        var v = new Volume(20, 20, 20, VoxelSpacing.Isotropic(1));
        var labels = new byte[8000];
        for (int z = 0; z < 20; z++)
        for (int y = 0; y < 20; y++)
        for (int x = 0; x < 20; x++)
            if ((x - 10) * (x - 10) + (y - 10) * (y - 10) + (z - 10) * (z - 10) <= 25) labels[v.IndexOf(x, y, z)] = 3;

        var mesh = SurfaceExtractor.Extract(v, labels, 3, step: 1)!;
        Assert.True(mesh.TriangleCount > 100);
        var (min, max) = mesh.Bounds();
        Assert.InRange((max.X - min.X), 8, 12);
        Assert.Null(SurfaceExtractor.Extract(v, labels, 9));
    }

    [Fact]
    public void Mesh_renderer_draws_structures_over_the_volume()
    {
        var v = new Volume(20, 20, 20, VoxelSpacing.Isotropic(1));
        Array.Fill(v.Voxels, (short)-1000);
        var request = new VolumeRenderRequest(30, 20, 40, WindowLevel.Bone);
        var image = VolumeRenderer.Render(v, request);
        int centre = (20 * 40 + 20) * 4;
        Assert.Equal(0, image.Bgra[centre + 2]);

        var layers = new[]
        {
            new MeshLayer(Cube(10, 6), new Rgba(0, 0, 255, 0.3)),
            new MeshLayer(Cube(10, 2), new Rgba(255, 0, 0, 1)),
        };
        MeshRenderer.Composite(v, request, layers, image.Bgra);
        Assert.True(image.Bgra[centre + 2] > 100, "inner opaque red structure should show through the translucent outer one");
        Assert.True(image.Bgra[centre] > 0, "outer translucent blue should tint the result");
        Assert.Equal(0, image.Bgra[2]);
        Assert.Throws<ArgumentException>(() => MeshRenderer.Composite(v, request, layers, new byte[4]));
    }

}

public class SegmentationModelTests
{
    [Fact]
    public void Models_and_addons_match_server_contract_ids()
    {
        Assert.Equal(["nv-segment-ct"], SegmentationModelInfo.All.Select(m => m.Id));
        Assert.Equal(["kidney", "heart_chambers", "coronary_arteries", "lung_vessels", "neck_vessels", "abdominal_arteries", "liver", "venous_sinuses"],
            SegmentationAddonInfo.All.Select(a => a.Id));
        Assert.DoesNotContain(SegmentationAddonInfo.Kidney, SegmentationAddonInfo.HeartAndVessels);
        Assert.Equal("Liver vessels", SegmentationAddonInfo.FromId("liver").DisplayName);
        Assert.Equal("unknown", SegmentationModelInfo.FromId("unknown").DisplayName);
    }

    [Fact]
    public void Result_description_lists_addons()
    {
        var result = new SegmentationResult
        {
            SeriesId = "s", Model = SegmentationModelInfo.WholeBodyCt, Source = "test",
            Addons = [SegmentationAddonInfo.Kidney, SegmentationAddonInfo.Liver],
        };
        Assert.Equal("Organs and structures (CT) + kidney cysts, liver vessels", result.Description);
        Assert.Equal("Organs and structures (CT)", (new SegmentationResult { SeriesId = "s", Model = SegmentationModelInfo.WholeBodyCt, Source = "t" }).Description);
    }

    [Fact]
    public void Result_description_names_all_vessel_addons_as_one()
    {
        string Describe(params SegmentationAddonInfo[] addons) =>
            new SegmentationResult { SeriesId = "s", Model = SegmentationModelInfo.WholeBodyCt, Source = "t", Addons = addons }.Description;
        Assert.Equal("Organs and structures (CT) + heart and blood vessels", Describe([.. SegmentationAddonInfo.HeartAndVessels]));
        Assert.Equal("Organs and structures (CT) + kidney cysts, heart and blood vessels", Describe([.. SegmentationAddonInfo.All]));
        Assert.Equal("Organs and structures (CT) + lung vessels, neck vessels", Describe(SegmentationAddonInfo.LungVessels, SegmentationAddonInfo.NeckVessels));
    }

    [Fact]
    public void Palette_makes_lungs_translucent_and_lesions_opaque()
    {
        Assert.True(LabelPalette.ColourFor(1, "Lungs").Opacity < 0.5);
        Assert.Equal(1, LabelPalette.ColourFor(4, "Lesion candidate").Opacity);
        Assert.Equal("#FFC828", LabelPalette.ColourFor(4, "nodule").Hex);
        Assert.Equal(0.8, LabelPalette.ColourFor(13, "Structure 13").Opacity);
    }

    [Fact]
    public void Volume_text_matches_the_servers_viewer()
    {
        static string Text(double ml) => new SegmentedStructure(1, "x", default, 1, ml, null).VolumeText;
        Assert.Equal("151 mL", Text(151.25));
        Assert.Equal("1.7 mL", Text(1.728));
        Assert.Equal("0.1 mL", Text(0.1));
        Assert.Equal("< 0.1 mL", Text(0.004));
    }

    [Fact]
    public void Describe_labels_reports_volumes_and_meshes()
    {
        var v = new Volume(10, 10, 10, VoxelSpacing.Isotropic(2));
        var labels = new byte[1000];
        for (int z = 2; z < 8; z++)
        for (int y = 2; y < 8; y++)
        for (int x = 2; x < 8; x++)
            labels[v.IndexOf(x, y, z)] = 5;
        var s = Assert.Single(SegmentationResult.DescribeLabels(v, labels, meshStep: 1));
        Assert.Equal(216, s.VoxelCount);
        Assert.Equal(1.728, s.VolumeMl, 3);
        Assert.Equal("1.7 mL", s.VolumeText);
        Assert.NotNull(s.Mesh);
        Assert.Equal("Structure 5", s.Name);
    }
}

public class DemoSegmentationTests
{
    [Fact]
    public async Task Finds_lungs_bones_vessels_and_the_phantom_nodule()
    {
        var series = PhantomGenerator.CreateChestSeries();
        var progress = new List<SegmentationStage>();
        var result = await new DemoSegmentationService().SegmentAsync(
            new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt),
            new SyncProgress<SegmentationProgress>(p => progress.Add(p.Stage)));

        Assert.Equal("Offline demo", result.Source);
        Assert.Contains("not a trained model", result.Note);
        var names = result.Structures.Select(s => s.Name).ToList();
        Assert.Contains("Lungs and airways", names);
        Assert.Contains("Bones", names);
        Assert.Contains("Contrast-filled vessels", names);
        Assert.Contains("Lesion candidate", names);

        // The lesion should sit on the synthetic nodule and be roughly its size (18 mm sphere ≈ 3 ml).
        var v = series.Volume;
        var c = PhantomGenerator.NoduleCentre(v);
        var (x, y, z) = v.MmToVoxel(c);
        Assert.Equal(DemoSegmentationService.Lesion, result.Labels![v.IndexOf(x, y, z)]);
        var lesion = result.Structures.Single(s => s.Label == DemoSegmentationService.Lesion);
        Assert.InRange(lesion.VolumeMl, 1.5, 6);
        Assert.Equal(4, result.MeshLayers.Count);
        Assert.Equal(new Rgba(255, 200, 40, 1), result.ColourOf(DemoSegmentationService.Lesion));
        Assert.Contains(SegmentationStage.Done, progress);
    }

    [Fact]
    public async Task Addons_explain_they_need_the_server()
    {
        var series = PhantomGenerator.CreateChestSeries(40, 32, 30);
        var result = await new DemoSegmentationService().SegmentAsync(
            new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt, [SegmentationAddonInfo.Liver]));
        Assert.NotEmpty(result.Structures);
        Assert.Contains("Add-ons (liver vessels) need the HoloRepository server", result.Note);
    }

    [Fact]
    public async Task Unknown_models_explain_they_need_the_server()
    {
        var series = PhantomGenerator.CreateChestSeries(40, 32, 30);
        var result = await new DemoSegmentationService().SegmentAsync(
            new SegmentationRequest("s1", series, SegmentationModelInfo.FromId("future-model")));
        Assert.Empty(result.Structures);
        Assert.Contains("HoloRepository server", result.Note);
    }

    [Fact]
    public void Morphology_erodes_and_dilates()
    {
        var v = new Volume(9, 9, 9, VoxelSpacing.Isotropic(1));
        var mask = new bool[729];
        mask[v.IndexOf(4, 4, 4)] = true;
        var dilated = DemoSegmentationService.Dilate(v, mask, 1.0);
        Assert.Equal(7, dilated.Count(b => b)); // centre plus six face neighbours
        var eroded = DemoSegmentationService.Erode(v, dilated, 1.0);
        Assert.Equal(1, eroded.Count(b => b));
        Assert.Equal(27, DemoSegmentationService.Dilate(v, mask, 1.8).Count(b => b));
    }
}

/// <summary>An in-memory stand-in for the HoloRepository FastAPI server, following its API contract.</summary>
internal sealed class FakeServer : HttpMessageHandler
{
    public readonly List<string> Calls = new();
    public string? LastModel;
    public string? LastFileType;
    public string? LastFileName;
    public const string JobId = "0f3c9a6e2b7d4e1f8a5c3b2d1e0f9a8b";
    public const string OtherJobId = "a1b2c3d4e5f60718293a4b5c6d7e8f90";
    public List<string> LastAddons = new();
    public HttpStatusCode? RejectUpload;
    public string? AuthHeader;
    public int StatusPolls;
    public bool FailJob;
    /// <summary>The job-status body for each poll (1, 2, …) when set; a body with "done" finishes the job.</summary>
    public Func<int, string>? JobStatus;
    public bool NotHoloRepository;
    /// <summary>Lists the job routes but not the result routes (records, files).</summary>
    public bool NoResultRoutes;
    /// <summary>The whole openapi.json when set.</summary>
    public string? OpenApi;
    public byte[] Nifti = [];
    public byte[] Mesh = [];
    /// <summary>The textured-style mesh; null answers 404, as an older server would.</summary>
    public byte[]? TexturedMesh;

    /// <summary>The job's scan as the server stores it (its <c>nifti</c> file).</summary>
    public byte[]? Ct;

    /// <summary>The job's mesh-parts.json; null answers 404, as an older server would.</summary>
    public string? MeshParts;

    /// <summary>The job's label table (<c>label_table</c> file); null leaves it out of the record, as older servers do.</summary>
    public string? LabelTable;

    /// <summary>The job's record name, set by PATCH /records/{id}; null until renamed.</summary>
    public string? RecordName;

    /// <summary>Answers DELETE /records/{id} with this (409 while a job runs) instead of deleting.</summary>
    public HttpStatusCode? RefuseDelete;

    /// <summary>Has no PATCH or DELETE /records/{id}, as a server from before they were added (FastAPI: 404 "Not Found").</summary>
    public bool NoRecordEdits;

    private bool _done;
    private bool _deleted;

    /// <summary>Lists the job's record as finished without running it, as for a scan uploaded earlier.</summary>
    public void FinishJob() => _done = true;

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        string path = request.RequestUri!.AbsolutePath.TrimStart('/');
        Calls.Add($"{request.Method} {path}");
        if (request.Headers.Authorization is not null) AuthHeader = request.Headers.Authorization.ToString();

        switch (path)
        {
            case "openapi.json":
                return Json(HttpStatusCode.OK, OpenApi ?? (NotHoloRepository
                    ? """{"openapi":"3.1.0","paths":{"/items":{}}}"""
                    : NoResultRoutes
                        ? """{"openapi":"3.1.0","paths":{"/new-job":{},"/job-status":{}}}"""
                        : """{"openapi":"3.1.0","paths":{"/new-job":{},"/job-status":{},"/records":{},"/files/{file_id}":{}}}"""));
            case "new-job":
            {
                if (RejectUpload is { } rejected)
                    return Json(rejected, """{"detail":"The scan has 300,000,000 voxels, over this server's limit of 200,000,000."}""");
                LastAddons.Clear();
                var multipart = (MultipartFormDataContent)request.Content!;
                foreach (var part in multipart)
                {
                    string? name = part.Headers.ContentDisposition?.Name?.Trim('"');
                    if (name == "model") LastModel = await part.ReadAsStringAsync(cancellationToken);
                    if (name == "file_type") LastFileType = await part.ReadAsStringAsync(cancellationToken);
                    if (name == "file") LastFileName = part.Headers.ContentDisposition?.FileName?.Trim('"');
                    if (name == "addons") LastAddons.Add(await part.ReadAsStringAsync(cancellationToken));
                }
                return Json(HttpStatusCode.OK, $$"""{"id":"{{JobId}}"}""");
            }
            case "job-status":
                StatusPolls++;
                if (FailJob) return Json(HttpStatusCode.OK, """{"status":"error","msg":"model crashed"}""");
                if (JobStatus is not null)
                {
                    string body = JobStatus(StatusPolls);
                    _done = body.Contains("\"done\"");
                    return Json(HttpStatusCode.OK, body);
                }
                // As the server estimates: one job ahead while queued, then the time left once this one runs.
                if (StatusPolls == 1) return Json(HttpStatusCode.OK, """{"status":"in_queue","queue_position":1,"eta_seconds":150}""");
                if (StatusPolls == 2) return Json(HttpStatusCode.OK, """{"status":"in_progress","msg":"Segmenting","queue_position":0,"eta_seconds":40}""");
                _done = true;
                return Json(HttpStatusCode.OK, """{"status":"done"}""");
            case $"records/{JobId}" when NoRecordEdits:
                return Json(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
            case $"records/{JobId}" when request.Method != HttpMethod.Get && (!_done || _deleted):
                return Json(HttpStatusCode.NotFound, $$"""{"detail":"No record {{JobId}}."}""");
            case $"records/{JobId}" when request.Method == HttpMethod.Patch && _done && !_deleted:
            {
                using var body = JsonDocument.Parse(await request.Content!.ReadAsStringAsync(cancellationToken));
                string name = body.RootElement.GetProperty("name").GetString()!.Trim();
                if (name.Length is 0 or > 100)
                    return Json(HttpStatusCode.UnprocessableEntity, """{"detail":[{"msg":"String should have at least 1 character"}]}""");
                RecordName = name;
                return new HttpResponseMessage(HttpStatusCode.NoContent);
            }
            case $"records/{JobId}" when request.Method == HttpMethod.Delete && _done && !_deleted:
                if (RefuseDelete is { } refused) return Json(refused, $$"""{"detail":"Job {{JobId}} is queued or running."}""");
                _deleted = true;
                return new HttpResponseMessage(HttpStatusCode.NoContent);
            case "records" when _deleted:
                return Json(HttpStatusCode.OK, $$"""[{"id":"{{OtherJobId}}","files":[{"id":"{{OtherJobId}}-labels","file_type":"nifti_segmented"}]}]""");
            case "records":
                // As the server does: finished jobs only, newest first, record id = job id, file ids "<job>-<kind>".
                // Another person's newer job is listed first, to check the client picks its own.
                return Json(HttpStatusCode.OK, _done
                    ? $$"""[{"id":"{{OtherJobId}}","files":[{"id":"{{OtherJobId}}-labels","file_type":"nifti_segmented"}],"name":null},{"id":"{{JobId}}"{{(RecordName is null ? "" : ",\"name\":" + JsonSerializer.Serialize(RecordName))}},"files":[{"id":"{{JobId}}-ct","file_type":"nifti"},{"id":"{{JobId}}-labels","file_type":"nifti_segmented"},{"id":"{{JobId}}-mesh-textured","file_type":"mz3","mesh_style":"textured"},{"id":"{{JobId}}-mesh-coloured","file_type":"mz3","mesh_style":"coloured"}{{(LabelTable is null ? "" : $$$""",{"id":"{{{JobId}}}-label-table","file_type":"label_table"}""")}},{"id":"{{JobId}}-future","file_type":"something_new"}]}]"""
                    : """[]""");
            case $"files/{JobId}-labels":
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(Nifti) };
            case $"files/{JobId}-ct" when Ct is not null:
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(Ct) };
            case $"files/{JobId}-mesh-coloured":
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(Mesh) };
            case $"files/{JobId}-mesh-textured" when TexturedMesh is not null:
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(TexturedMesh) };
            case $"files/{JobId}-label-table" when LabelTable is not null:
                return Json(HttpStatusCode.OK, LabelTable);
            case $"viewer/mesh-parts/{JobId}" when MeshParts is not null:
                return Json(HttpStatusCode.OK, MeshParts);
            default:
                return Json(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
        }
    }

    private static HttpResponseMessage Json(HttpStatusCode status, string body) =>
        new(status) { Content = new StringContent(body, Encoding.UTF8, "application/json") };
}

public class ApiClientTests
{
    private static HoloRepositoryApiClient Client(FakeServer server) => new(new Uri("http://server.test/"), server);

    [Fact]
    public async Task Connection_check_accepts_only_a_holorepository_server()
    {
        var server = new FakeServer();
        using var api = Client(server);
        await api.CheckConnectionAsync();
        Assert.Equal(new Uri("http://server.test/"), api.BaseAddress);
        Assert.Null(server.AuthHeader);

        server.NotHoloRepository = true;
        var ex = await Assert.ThrowsAsync<HoloRepositoryApiException>(() => api.CheckConnectionAsync());
        Assert.Contains("not a HoloRepository server", ex.Message);

        // Job routes alone are not enough: the results could never be fetched.
        server.NotHoloRepository = false;
        server.NoResultRoutes = true;
        await Assert.ThrowsAsync<HoloRepositoryApiException>(() => api.CheckConnectionAsync());
    }

    [Fact]
    public async Task Asks_the_server_which_addons_it_knows()
    {
        var server = new FakeServer { OpenApi = """{"components":{"schemas":{"SegmentationAddon":{"enum":["kidney","liver"]}}}}""" };
        using var api = Client(server);
        var service = new RemoteSegmentationService(api);
        Assert.Equal(["kidney", "liver"], (await service.GetAddonIdsAsync())!.Order());

        // Unknown, not "none": the app then offers them all.
        foreach (string? unclear in new[] { null, "[]", "oops", """{"components":{"schemas":{"SegmentationAddon":{"enum":"kidney"}}}}""" })
        {
            server.OpenApi = unclear;
            Assert.Null(await service.GetAddonIdsAsync());
        }
    }

    [Fact]
    public async Task Running_check_matches_the_connection_check()
    {
        var server = new FakeServer();
        var address = new Uri("http://server.test/");
        Assert.True(await HoloRepositoryApiClient.AnswersAsync(address, TimeSpan.FromSeconds(5), server));
        server.NoResultRoutes = true;
        Assert.False(await HoloRepositoryApiClient.AnswersAsync(address, TimeSpan.FromSeconds(5), server));
        // Nothing listening: false, not an exception.
        Assert.False(await HoloRepositoryApiClient.AnswersAsync(new Uri("http://127.0.0.1:1/"), TimeSpan.FromSeconds(5)));
    }

    [Theory]
    [InlineData("http://127.0.0.1:8000", "http://127.0.0.1:8000/", null, true)]
    [InlineData("http://localhost:8000/", "http://localhost:8000/", null, true)]
    [InlineData("https://holo.hospital.nhs.uk/api", "https://holo.hospital.nhs.uk/api/", null, false)]
    [InlineData("http://holo.hospital.nhs.uk/", "http://holo.hospital.nhs.uk/", "HTTPS", false)]
    [InlineData("https://127.0.0.1:8000/", "https://127.0.0.1:8000/", null, false)]
    [InlineData("http://127.0.0.1:8000/holo/", "http://127.0.0.1:8000/holo/", null, false)]
    public void Server_addresses_follow_the_upload_and_start_rules(string text, string parsed, string? refusal, bool appCanStart)
    {
        var uri = ServerAddress.Parse(text)!;
        Assert.Equal(new Uri(parsed), uri);
        if (refusal is null) Assert.Null(ServerAddress.WhyNotForScans(uri));
        else Assert.Contains(refusal, ServerAddress.WhyNotForScans(uri));
        Assert.Equal(appCanStart, ServerAddress.IsLocalHttpOrigin(uri));
    }

    [Theory]
    [InlineData("")]
    [InlineData("holo.hospital")]
    [InlineData("ftp://holo.hospital/")]
    [InlineData("https://user:pw@holo.hospital/")]
    [InlineData("https://holo.hospital/?next=1")]
    public void Rejects_addresses_scans_should_not_go_to(string text) => Assert.Null(ServerAddress.Parse(text));

    [Fact]
    public async Task Requests_need_no_sign_in_and_errors_use_server_detail()
    {
        var server = new FakeServer();
        using var api = Client(server);
        Assert.Empty(await api.GetRecordsAsync());
        var missing = await Assert.ThrowsAsync<HoloRepositoryApiException>(() => api.DownloadFileAsync("nope"));
        Assert.Equal(HttpStatusCode.NotFound, missing.Status);
        Assert.Equal("Not Found", missing.Message);
        Assert.Null(server.AuthHeader);
    }

    [Theory]
    [InlineData("""{"detail":[{"msg":"field required"},{"msg":"too short"}]}""", HttpStatusCode.UnprocessableEntity, "field required; too short")]
    [InlineData("""{"detail":[{"msg":"bad add-on"},{"msg":"bad add-on"}]}""", HttpStatusCode.UnprocessableEntity, "bad add-on")]
    [InlineData("not json", HttpStatusCode.BadRequest, "The server returned an error (400).")]
    [InlineData("", HttpStatusCode.NotFound, "The server could not find that item.")]
    [InlineData("{}", HttpStatusCode.InternalServerError, "The server returned an error (500).")]
    [InlineData("\"Bad Gateway\"", HttpStatusCode.BadGateway, "The server returned an error (502).")]
    [InlineData("[1,2]", HttpStatusCode.BadGateway, "The server returned an error (502).")]
    [InlineData("""{"detail":[{"msg":42},"oops",{"msg":"too short"}]}""", HttpStatusCode.UnprocessableEntity, "too short")]
    public void Describes_fastapi_errors(string body, HttpStatusCode status, string expected)
    {
        Assert.Equal(expected, HoloRepositoryApiClient.DescribeError(status, body));
    }

    [Fact]
    public void Enums_use_contract_wire_values()
    {
        var file = JsonSerializer.Deserialize<ApiFileRecord>("""{"id":"m","file_type":"mz3","mesh_style":"coloured"}""", HoloRepositoryApiClient.Json)!;
        Assert.Equal(ApiMeshStyle.Coloured, file.MeshStyle);
        Assert.Null(JsonSerializer.Deserialize<ApiFileRecord>("""{"id":"n","file_type":"nifti"}""", HoloRepositoryApiClient.Json)!.MeshStyle);
        Assert.Equal("nifti_segmented", HoloRepositoryApiClient.ToWire(ApiFileType.NiftiSegmented));
        Assert.Equal("mz3", HoloRepositoryApiClient.ToWire(ApiFileType.Mz3));
        Assert.Equal("dicom", HoloRepositoryApiClient.ToWire(ApiFileType.Dicom));
    }
}

public class RemoteSegmentationTests
{
    private static (FakeServer Server, LoadedSeries Series) Setup()
    {
        var series = PhantomGenerator.CreateChestSeries(24, 20, 16);
        var v = series.Volume;
        var labels = new float[v.Voxels.Length];
        for (int z = 4; z < 10; z++)
        for (int y = 4; y < 10; y++)
        for (int x = 4; x < 10; x++)
            labels[v.IndexOf(x, y, z)] = 2;
        var nifti = new MemoryStream();
        NiftiImage.Write(nifti, v.Width, v.Height, v.Depth, labels,
            [-v.Spacing.X, 0, 0, 0, 0, -v.Spacing.Y, 0, 0, 0, 0, v.Spacing.Z, 0], asLabels: true);

        // A small mesh in RAS millimetres around the labelled cube.
        var mesh = new SurfaceMesh([-60, -60, 40, -70, -60, 40, -60, -70, 50], [0, 1, 2]);
        var mz3 = new MemoryStream();
        Mz3.Write(mz3, mesh);

        // The scan itself, as the server keeps it: RAS, on the same grid as the labels.
        var ct = new MemoryStream();
        NiftiImage.Write(ct, v.Width, v.Height, v.Depth, v.Voxels.Select(x => (float)x).ToArray(),
            [-v.Spacing.X, 0, 0, 0, 0, -v.Spacing.Y, 0, 0, 0, 0, v.Spacing.Z, 0]);

        return (new FakeServer { Nifti = nifti.ToArray(), Mesh = mz3.ToArray(), Ct = ct.ToArray() }, series);
    }

    [Fact]
    public async Task Lists_and_opens_scans_on_the_server()
    {
        var (server, series) = Setup();
        server.FinishJob();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);

        var scan = Assert.Single(await service.GetScansAsync()); // the other person's record holds no scan
        Assert.Equal(FakeServer.JobId, scan.Id);
        Assert.Equal("Scan 0f3c9a6e", RemoteSegmentationService.ScanTitle(scan));

        LoadedSeries? registered = null;
        var (opened, result) = await service.OpenScanAsync(scan, s => { registered = s; return "s9"; });

        Assert.Same(opened, registered);
        Assert.Equal((series.Volume.Width, series.Volume.Height, series.Volume.Depth), (opened.Volume.Width, opened.Volume.Height, opened.Volume.Depth));
        Assert.Equal(SeriesFormat.Nifti, opened.Metadata.SourceFormat);
        Assert.Equal(FakeServer.JobId, opened.Metadata.SeriesInstanceUid);
        Assert.Equal("s9", result!.SeriesId);
        var structure = Assert.Single(result.Structures);
        Assert.Equal("Kidney", structure.Name);
        Assert.Equal(216, structure.VoxelCount);
        Assert.DoesNotContain("POST new-job", server.Calls); // opening a scan never sends one
    }

    [Fact]
    public async Task Renames_and_deletes_scans_on_the_server()
    {
        var (server, _) = Setup();
        server.FinishJob();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);
        var scan = Assert.Single(await service.GetScansAsync());
        Assert.Null(scan.Name);

        await service.RenameScanAsync(scan, "  Chest follow-up  ");
        Assert.Contains($"PATCH records/{FakeServer.JobId}", server.Calls);
        scan = Assert.Single(await service.GetScansAsync());
        Assert.Equal("Chest follow-up", scan.Name); // trimmed
        Assert.Equal("Chest follow-up", RemoteSegmentationService.ScanTitle(scan));

        await service.DeleteScanAsync(scan);
        Assert.Contains($"DELETE records/{FakeServer.JobId}", server.Calls);
        Assert.Empty(await service.GetScansAsync());
        var gone = await Assert.ThrowsAsync<HoloRepositoryApiException>(() => service.DeleteScanAsync(scan));
        Assert.Equal(HttpStatusCode.NotFound, gone.Status);
        Assert.False(gone.Unsupported); // the record is gone, not the route
        Assert.Equal($"No record {FakeServer.JobId}.", gone.Message);
    }

    [Fact]
    public async Task Checks_a_new_name_before_sending_it()
    {
        var (server, _) = Setup();
        server.FinishJob();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);

        await Assert.ThrowsAsync<ArgumentException>(() => api.RenameRecordAsync(FakeServer.JobId, "   "));
        await Assert.ThrowsAsync<ArgumentException>(() => api.RenameRecordAsync(FakeServer.JobId, new string('a', 101)));
        await api.RenameRecordAsync(FakeServer.JobId, new string('a', 100));
        Assert.Single(server.Calls, c => c.StartsWith("PATCH"));
    }

    [Fact]
    public async Task Explains_why_a_scan_cannot_be_renamed_or_deleted()
    {
        var (server, _) = Setup();
        server.FinishJob();
        server.RefuseDelete = HttpStatusCode.Conflict;
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);

        var busy = await Assert.ThrowsAsync<HoloRepositoryApiException>(() => api.DeleteRecordAsync(FakeServer.JobId));
        Assert.Equal(HttpStatusCode.Conflict, busy.Status);
        Assert.Contains("queued or running", busy.Message);

        server.NoRecordEdits = true; // a server from before rename and delete: FastAPI answers 404 "Not Found"
        var old = await Assert.ThrowsAsync<HoloRepositoryApiException>(() => api.RenameRecordAsync(FakeServer.JobId, "Chest"));
        Assert.True(old.Unsupported);
        Assert.Contains("can't rename scans", old.Message);
        old = await Assert.ThrowsAsync<HoloRepositoryApiException>(() => api.DeleteRecordAsync(FakeServer.JobId));
        Assert.True(old.Unsupported);
        Assert.Contains("can't delete scans", old.Message);
    }

    [Fact]
    public async Task Refuses_to_open_a_record_without_a_scan()
    {
        var (server, _) = Setup();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);

        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            service.OpenScanAsync(new ApiRecord("r1", [new ApiFileRecord("r1-labels", ApiFileType.NiftiSegmented)]), _ => "s1"));
    }

    [Fact]
    public async Task Uploads_polls_and_aligns_results_with_the_series()
    {
        var (server, series) = Setup();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);
        var stages = new List<SegmentationStage>();

        var result = await service.SegmentAsync(
            new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt, [SegmentationAddonInfo.Kidney, SegmentationAddonInfo.Liver]),
            new SyncProgress<SegmentationProgress>(p => stages.Add(p.Stage)));

        Assert.Equal("nv-segment-ct", server.LastModel);
        Assert.Equal(["kidney", "liver"], server.LastAddons);
        // The record is looked up only once the job is done (the server can't list records before then).
        var recordCalls = server.Calls.Select((c, i) => (c, i)).Where(x => x.c == "GET records").Select(x => x.i).ToList();
        Assert.Single(recordCalls);
        Assert.True(recordCalls[0] > server.Calls.LastIndexOf("GET job-status"));
        Assert.Equal([SegmentationAddonInfo.Kidney, SegmentationAddonInfo.Liver], result.Addons);
        Assert.Equal("dicom", server.LastFileType);
        Assert.Equal(3, server.StatusPolls);
        Assert.Null(server.AuthHeader);
        Assert.Equal("HoloRepository server", result.Source);
        var v = series.Volume;
        Assert.Equal(2, result.Labels![v.IndexOf(6, 6, 6)]);
        var structure = Assert.Single(result.Structures);
        Assert.Equal(216, structure.VoxelCount);
        Assert.Equal("Kidney", structure.Name); // label 2 in the server's table
        Assert.Contains($"GET files/{FakeServer.JobId}-mesh-coloured", server.Calls);
        // The textured mesh is asked for; when it is missing the organs keep their plain colours.
        Assert.Contains($"GET files/{FakeServer.JobId}-mesh-textured", server.Calls);
        Assert.False(result.TexturedSurfaces);
        Assert.DoesNotContain($"GET files/{FakeServer.OtherJobId}-labels", server.Calls);
        // Single structure: the server's own mesh is used, converted from RAS to volume space.
        Assert.Equal(1, structure.Mesh!.TriangleCount);
        var p = structure.Mesh.Vertex(0);
        var expected = v.FromPatient(new Point3(60, 60, 40));
        Assert.Equal(expected.X, p.X, 3);
        Assert.Equal(expected.Y, p.Y, 3);
        Assert.Equal(expected.Z, p.Z, 3);
        Assert.Equal([SegmentationStage.Preparing, SegmentationStage.Uploading, SegmentationStage.Queued, SegmentationStage.Queued,
                      SegmentationStage.Processing, SegmentationStage.Downloading, SegmentationStage.Building, SegmentationStage.Done], stages);
    }

    [Fact]
    public async Task Reports_the_servers_estimate_while_the_job_waits_and_runs()
    {
        var (server, series) = Setup();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);
        var reports = new List<SegmentationProgress>();

        await service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt),
            new SyncProgress<SegmentationProgress>(reports.Add));

        var queued = reports.Last(r => r.Stage == SegmentationStage.Queued);
        Assert.Equal("About 3 min left · 1 scan ahead of yours", queued.Detail);
        var running = reports.Single(r => r.Stage == SegmentationStage.Processing);
        Assert.Equal("Less than a minute left", running.Detail);
        Assert.InRange(running.Fraction!.Value, queued.Fraction!.Value, JobProgress.MaxBeforeDone);
        // Before the server has the scan, and after it is done, there is no estimate: the bar only shows activity.
        Assert.All(reports.Where(r => r.Stage is SegmentationStage.Preparing or SegmentationStage.Uploading or SegmentationStage.Downloading),
            r => Assert.Null(r.Fraction));
    }

    [Fact]
    public async Task Keeps_waiting_while_the_servers_estimate_runs_past_the_timeout()
    {
        var (server, series) = Setup();
        // An hour's queue, counting down 5 minutes a poll: done at the 13th poll, an hour in.
        server.JobStatus = poll => poll > 12
            ? """{"status":"done"}"""
            : $$"""{"status":"in_queue","queue_position":3,"eta_seconds":{{3600 - 300 * (poll - 1)}}}""";
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var clock = new FakeClock();
        var service = new RemoteSegmentationService(api, clock.Delay)
        {
            PollInterval = TimeSpan.FromMinutes(5), Timeout = TimeSpan.FromMinutes(10), Clock = clock.Now,
        };

        var result = await service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt));

        Assert.Single(result.Structures);
        Assert.Equal(13, server.StatusPolls);
    }

    [Fact]
    public async Task Gives_up_on_a_running_job_that_hangs()
    {
        var (server, series) = Setup();
        // Queued for 10 min, then running with 5 min left, then stuck: the server's estimate bottoms out at 1 s.
        server.JobStatus = poll => poll switch
        {
            1 => """{"status":"in_queue","queue_position":1,"eta_seconds":900}""",
            2 => """{"status":"in_queue","queue_position":1,"eta_seconds":600}""",
            3 => """{"status":"in_progress","eta_seconds":300}""",
            _ => """{"status":"in_progress","eta_seconds":1}""",
        };
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var clock = new FakeClock();
        var service = new RemoteSegmentationService(api, clock.Delay)
        {
            PollInterval = TimeSpan.FromMinutes(5), Timeout = TimeSpan.FromMinutes(10), Clock = clock.Now,
        };

        await Assert.ThrowsAsync<TimeoutException>(() =>
            service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt)));
        // Running at 10 min with 5 min left: expected done at 15 min, so it gives up after 25 min (the poll at 30).
        Assert.Equal(7, server.StatusPolls);
    }

    [Fact]
    public async Task Gives_up_after_the_timeout_without_an_estimate()
    {
        var (server, series) = Setup();
        server.JobStatus = _ => """{"status":"in_progress","msg":"Loading the model"}""";
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var clock = new FakeClock();
        var service = new RemoteSegmentationService(api, clock.Delay)
        {
            PollInterval = TimeSpan.FromMinutes(5), Timeout = TimeSpan.FromMinutes(10), Clock = clock.Now,
        };

        await Assert.ThrowsAsync<TimeoutException>(() =>
            service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt)));
        Assert.Equal(4, server.StatusPolls); // at 0, 5, 10 and 15 min: only the last is past 10
    }

    [Fact]
    public async Task Carries_the_bar_on_when_picking_up_a_job_again()
    {
        var (server, series) = Setup();
        server.JobStatus = poll => poll == 1 ? """{"status":"in_progress","eta_seconds":60}""" : """{"status":"done"}""";
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var clock = new FakeClock();
        var service = new RemoteSegmentationService(api, clock.Delay) { Clock = clock.Now };
        var reports = new List<SegmentationProgress>();

        // The server first estimated 4 minutes ago and now says 1 minute is left: 80% done, not 0%.
        await service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt)
        {
            ResumeJobId = FakeServer.JobId, ResumeEstimatedSince = clock.Now() - TimeSpan.FromMinutes(4),
        }, new SyncProgress<SegmentationProgress>(reports.Add));

        var running = reports.Single(r => r.Stage == SegmentationStage.Processing);
        Assert.Equal(0.8, running.Fraction!.Value, 6);
        Assert.Equal(clock.Start - TimeSpan.FromMinutes(4), running.EstimatedSince);
    }

    [Fact]
    public async Task Reports_the_job_id_once_sent_and_can_resume_that_job()
    {
        var (server, series) = Setup();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);
        var ids = new List<string?>();

        // The user stops waiting once the server has the scan.
        using var cts = new CancellationTokenSource();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => service.SegmentAsync(
            new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt),
            new SyncProgress<SegmentationProgress>(p =>
            {
                ids.Add(p.JobId);
                if (p.JobId is not null) cts.Cancel();
            }), cts.Token));
        Assert.Null(ids[0]); // preparing: not on the server yet
        Assert.Equal(FakeServer.JobId, ids[^1]);
        Assert.Single(server.Calls, c => c == "POST new-job");

        // Find organs again picks up the same job: the scan is not sent a second time.
        var result = await service.SegmentAsync(
            new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt) { ResumeJobId = FakeServer.JobId });
        Assert.Single(server.Calls, c => c == "POST new-job");
        Assert.Contains($"GET files/{FakeServer.JobId}-labels", server.Calls);
        Assert.Single(result.Structures);
    }

    [Fact]
    public async Task Uses_the_textured_mesh_when_the_server_has_one()
    {
        var (server, series) = Setup();
        // Same triangle as the coloured mesh; per vertex: light (R) and tissue (G).
        var textured = new SurfaceMesh([-60, -60, 40, -70, -60, 40, -60, -70, 50], [0, 1, 2],
            [200, 3, 0, 255, 180, 3, 0, 255, 160, 3, 0, 255]);
        var mz3 = new MemoryStream();
        Mz3.Write(mz3, textured);
        server.TexturedMesh = mz3.ToArray();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);

        var result = await service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt));

        Assert.True(result.TexturedSurfaces);
        var structure = Assert.Single(result.Structures);
        Assert.Equal((byte)3, structure.Mesh!.Colours![1]);
    }

    [Fact]
    public async Task Splits_the_mesh_by_the_servers_table_of_parts()
    {
        var (server, series) = Setup();
        // One triangle for label 2, as the server's mesh-parts.json says.
        server.MeshParts = """[{"label":2,"first_vertex":0,"vertex_count":3,"first_face":0,"face_count":1}]""";
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);

        var result = await service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt));

        Assert.Contains($"GET viewer/mesh-parts/{FakeServer.JobId}", server.Calls);
        var structure = Assert.Single(result.Structures);
        Assert.Equal(1, structure.Mesh!.TriangleCount);
    }

    [Fact]
    public async Task Ignores_file_types_it_does_not_know()
    {
        var server = new FakeServer();
        server.FinishJob();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);

        var record = (await api.GetRecordsAsync()).Single(r => r.Id == FakeServer.JobId);

        Assert.DoesNotContain(record.Files, f => f.Id.EndsWith("-future", StringComparison.Ordinal));
        Assert.Equal(4, record.Files.Count);
    }

    [Fact]
    public async Task Uses_the_servers_names_and_volumes()
    {
        var (server, series) = Setup();
        server.LabelTable = """{"2": {"name": "left kidney", "parent": null, "ml": 151.25}, "9": {"name": "unused", "parent": 2, "ml": 1.0}}""";
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);

        var result = await service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt));

        Assert.Contains($"GET files/{FakeServer.JobId}-label-table", server.Calls);
        var structure = Assert.Single(result.Structures);
        Assert.Equal("Left kidney", structure.Name);
        Assert.Equal(151.25, structure.VolumeMl);
        Assert.True(structure.VolumeFromServer);
        Assert.Equal("151 mL", structure.VolumeText);
    }

    [Fact]
    public async Task Counts_volumes_itself_when_the_label_table_cannot_be_read()
    {
        var (server, series) = Setup();
        server.LabelTable = "not json";
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);

        var result = await service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt));

        var structure = Assert.Single(result.Structures);
        Assert.False(structure.VolumeFromServer);
        Assert.Equal(ServerLabels.DisplayName(2), structure.Name);
        Assert.True(structure.VolumeMl > 0);
    }

    [Fact]
    public async Task Reads_no_parts_from_an_older_server()
    {
        var server = new FakeServer();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        Assert.Null(await api.GetMeshPartsAsync(FakeServer.JobId));
        server.MeshParts = """[{"label":5,"first_vertex":3,"vertex_count":4,"first_face":1,"face_count":2}]""";
        Assert.Equal(new ApiMeshPart(5, 3, 4, 1, 2), Assert.Single((await api.GetMeshPartsAsync(FakeServer.JobId))!));
    }

    [Fact]
    public void Mz3_keeps_vertex_colours()
    {
        var mesh = new SurfaceMesh([0, 0, 0, 1, 0, 0, 0, 1, 0], [0, 1, 2], [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
        foreach (bool gzip in new[] { false, true })
        {
            var ms = new MemoryStream();
            Mz3.Write(ms, mesh, gzip);
            var read = Mz3.Read(new MemoryStream(ms.ToArray()));
            Assert.Equal(mesh.Colours, read.Colours);
            Assert.Equal(mesh.Vertices, read.Vertices);
        }
    }

    [Fact]
    public async Task Reports_server_job_errors()
    {
        var (server, series) = Setup();
        server.FailJob = true;
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);
        var ex = await Assert.ThrowsAsync<InvalidOperationException>(() =>
            service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt)));
        Assert.Contains("model crashed", ex.Message);
    }

    [Fact]
    public void Server_label_table_names_organs()
    {
        Assert.Equal(192, ServerLabels.Count);
        Assert.Equal("Venous sinuses", ServerLabels.DisplayName(144));
        Assert.Equal("liver", ServerLabels.NameOf(1));
        Assert.Equal("Right kidney", ServerLabels.DisplayName(5));
        Assert.Equal("Hepatic vessel", ServerLabels.DisplayName(25));
        Assert.Equal("Left kidney cyst", ServerLabels.DisplayName(116));
        Assert.Equal("Structure 200", ServerLabels.DisplayName(200));
    }

    [Fact]
    public void Finds_the_record_that_belongs_to_the_job()
    {
        ApiRecord Rec(string id, string filePrefix) => new(id, [new ApiFileRecord($"{filePrefix}-labels", ApiFileType.NiftiSegmented)]);
        var records = new[] { Rec("newer", "newer"), Rec("mine", "mine"), Rec("older", "older") };
        Assert.Equal("mine", RemoteSegmentationService.FindResultRecord(records, "mine")!.Id);
        // A record with its own id still matches when its files are named after the job.
        Assert.Equal("r7", RemoteSegmentationService.FindResultRecord([Rec("newer", "newer"), Rec("r7", "mine")], "mine")!.Id);
        Assert.Null(RemoteSegmentationService.FindResultRecord(records, "someone-else"));
        Assert.Null(RemoteSegmentationService.FindResultRecord([new ApiRecord("empty", [])], "mine"));
    }

    [Fact]
    public async Task Sends_no_addons_field_when_none_are_chosen()
    {
        var (server, series) = Setup();
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);
        var result = await service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt));
        Assert.Empty(server.LastAddons);
        Assert.Empty(result.Addons);
    }

    [Theory]
    [InlineData(HttpStatusCode.RequestEntityTooLarge, "This scan is too large for the server. The scan has 300,000,000 voxels")]
    [InlineData(HttpStatusCode.BadRequest, "The server could not read this scan. The scan has")]
    public async Task Rejected_uploads_explain_why(HttpStatusCode status, string expectedStart)
    {
        var (server, series) = Setup();
        server.RejectUpload = status;
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);
        var ex = await Assert.ThrowsAsync<HoloRepositoryApiException>(() =>
            service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt)));
        Assert.Equal(status, ex.Status);
        Assert.StartsWith(expectedStart, RemoteSegmentationService.DescribeFailure(ex));
        Assert.Equal(0, server.StatusPolls);
    }

    [Fact]
    public void Describes_connection_failures_for_clinicians()
    {
        Assert.StartsWith("Could not reach the HoloRepository server",
            RemoteSegmentationService.DescribeFailure(new HttpRequestException("No connection could be made")));
        Assert.StartsWith("The server did not accept the request",
            RemoteSegmentationService.DescribeFailure(new HoloRepositoryApiException(HttpStatusCode.UnprocessableEntity, "bad addon")));
        Assert.Equal("boom", RemoteSegmentationService.DescribeFailure(new InvalidOperationException("boom")));
    }

    [Fact]
    public void Builds_structures_from_mesh_only_results()
    {
        var v = new Volume(4, 4, 4, VoxelSpacing.Isotropic(1));
        var mesh = new SurfaceMesh([0, 0, 0, 1, 0, 0, 0, 1, 0], [0, 1, 2]);
        var only = Assert.Single(RemoteSegmentationService.BuildStructures(v, null, mesh));
        Assert.Same(mesh, only.Mesh);
        Assert.Empty(RemoteSegmentationService.BuildStructures(v, null, null));
    }

    [Fact]
    public void Zips_only_the_loaded_series_or_writes_it_out()
    {
        using var work = new TempDir();
        var series = PhantomGenerator.CreateChestSeries(8, 8, 3);
        string zip = RemoteSegmentationService.PrepareZip(series, work.Path, CancellationToken.None);
        using (var archive = System.IO.Compression.ZipFile.OpenRead(zip))
            Assert.Equal(3, archive.Entries.Count);

        // A folder with the chosen 3-slice series, a larger 5-slice series and an unrelated file: only the 3 slices go.
        using var source = new TempDir();
        DicomSeriesWriter.Write(PhantomGenerator.CreateChestSeries(8, 8, 3), System.IO.Path.Combine(source.Path, "chosen"));
        DicomSeriesWriter.Write(PhantomGenerator.CreateChestSeries(8, 8, 5), System.IO.Path.Combine(source.Path, "other"));
        File.WriteAllText(System.IO.Path.Combine(source.Path, "notes.txt"), "another patient");
        var chosen = DicomSeriesLoader.LoadDirectory(System.IO.Path.Combine(source.Path, "chosen")).Series;
        Assert.Equal(3, chosen.Metadata.SourceFiles!.Count);
        using var work2 = new TempDir();
        string zip2 = RemoteSegmentationService.PrepareZip(chosen, work2.Path, CancellationToken.None);
        using (var archive2 = System.IO.Compression.ZipFile.OpenRead(zip2))
        {
            Assert.Equal(3, archive2.Entries.Count);
            Assert.All(archive2.Entries, e => Assert.EndsWith(".dcm", e.Name));
        }

        // Opening the parent folder loads the larger series; its upload holds its 5 files and nothing else.
        var largest = DicomSeriesLoader.LoadDirectory(source.Path).Series;
        using var work3 = new TempDir();
        using var archive3 = System.IO.Compression.ZipFile.OpenRead(RemoteSegmentationService.PrepareZip(largest, work3.Path, CancellationToken.None));
        Assert.Equal(5, archive3.Entries.Count);
    }

    /// <summary>Writes a small phantom CT as an uncompressed NIfTI file (LPS volume → RAS affine).</summary>
    private static string WriteNifti(string folder, string name)
    {
        var v = PhantomGenerator.CreateChestSeries(24, 20, 16).Volume;
        string path = System.IO.Path.Combine(folder, name);
        using var file = File.Create(path);
        NiftiImage.Write(file, v.Width, v.Height, v.Depth, v.Voxels.Select(x => (float)x).ToArray(),
            [-v.Spacing.X, 0, 0, 0, 0, -v.Spacing.Y, 0, 0, 0, 0, v.Spacing.Z, 0]);
        return path;
    }

    [Theory]
    [InlineData("scan.nii", true)]
    [InlineData("SCAN.NII.GZ", true)]
    [InlineData("scan.gz", false)]
    [InlineData("series.zip", false)]
    [InlineData("IM0001", false)]
    public void Recognises_nifti_files_by_extension(string path, bool nifti) => Assert.Equal(nifti, NiftiImage.IsNiftiPath(path));

    [Fact]
    public async Task Opens_a_nifti_scan()
    {
        using var dir = new TempDir();
        string path = WriteNifti(dir.Path, "chest.nii");
        var daemon = new HoloRepository.Core.Daemon.InProcessDaemonClient();

        var info = await daemon.LoadNiftiAsync(path);

        Assert.Equal((24, 20, 16), (info.Width, info.Height, info.Depth));
        Assert.Equal("chest", info.Metadata.SeriesDescription);
        Assert.Equal(SeriesFormat.Nifti, info.Metadata.SourceFormat);
        Assert.Equal([path], info.Metadata.SourceFiles!);
    }

    [Fact]
    public async Task Sends_a_nifti_scan_as_it_is()
    {
        var (server, _) = Setup();
        using var dir = new TempDir();
        var series = NiftiImage.LoadSeries(WriteNifti(dir.Path, "chest.nii"));
        using var api = new HoloRepositoryApiClient(new Uri("http://server.test/"), server);
        var service = new RemoteSegmentationService(api, (_, _) => Task.CompletedTask);

        await service.SegmentAsync(new SegmentationRequest("s1", series, SegmentationModelInfo.WholeBodyCt));

        Assert.Equal("nifti", server.LastFileType);
        Assert.Equal("chest.nii", server.LastFileName);
    }

    [Fact]
    public void Sends_dicom_when_the_nifti_file_is_gone()
    {
        using var dir = new TempDir();
        string path = WriteNifti(dir.Path, "chest.nii");
        var series = NiftiImage.LoadSeries(path);
        using var work = new TempDir();
        Assert.Equal((path, "chest.nii", ApiFileType.Nifti), RemoteSegmentationService.PrepareUpload(series, work.Path, CancellationToken.None));

        File.Delete(path);
        var upload = RemoteSegmentationService.PrepareUpload(series, work.Path, CancellationToken.None);

        Assert.Equal(("series.zip", ApiFileType.Dicom), (upload.Name, upload.Type));
        using var archive = System.IO.Compression.ZipFile.OpenRead(upload.Path);
        Assert.Equal(16, archive.Entries.Count); // the volume written out as DICOM, one file per slice
    }
}

public class ReviewRegressionTests
{
    [Theory]
    [InlineData(1)]
    [InlineData(2)]
    public void Meshing_inside_a_labels_box_matches_meshing_the_whole_volume(int step)
    {
        var v = new Volume(20, 18, 16, new VoxelSpacing(0.8, 0.9, 1.5));
        var labels = new byte[v.Voxels.Length];
        for (int z = 3; z < 11; z++)
        for (int y = 5; y < 14; y++)
        for (int x = 7; x < 17; x++)
            labels[v.IndexOf(x, y, z)] = (byte)(x < 12 ? 1 : 2);

        var all = LabelBounds.All(v, labels);
        Assert.Equal(new LabelBounds(7, 5, 3, 11, 13, 10, 5 * 9 * 8), all[1]);
        foreach (byte label in new byte[] { 1, 2 })
        {
            var whole = SurfaceExtractor.Extract(v, labels, label, LabelBounds.Of(v, labels, label), step);
            var boxed = SurfaceExtractor.Extract(v, labels, label, all[label], step);
            Assert.Equal(whole!.Vertices, boxed!.Vertices);
            Assert.Equal(whole.Indices, boxed.Indices);
        }
        Assert.Null(SurfaceExtractor.Extract(v, labels, 3, all[3], step));
        Assert.Equal([1, 2], SegmentationResult.DescribeLabels(v, labels).Select(s => (int)s.Label));
    }

    [Fact]
    public void Enhanced_multi_frame_position_comes_from_its_functional_groups()
    {
        using var dir = new TempDir();
        var ds = new FellowOakDicom.DicomDataset(FellowOakDicom.DicomTransferSyntax.ExplicitVRLittleEndian)
        {
            { FellowOakDicom.DicomTag.SOPClassUID, FellowOakDicom.DicomUID.EnhancedCTImageStorage },
            { FellowOakDicom.DicomTag.SOPInstanceUID, FellowOakDicom.DicomUIDGenerator.GenerateDerivedFromUUID() },
            { FellowOakDicom.DicomTag.SeriesInstanceUID, "1.2.3" },
            { FellowOakDicom.DicomTag.Rows, (ushort)2 },
            { FellowOakDicom.DicomTag.Columns, (ushort)2 },
            { FellowOakDicom.DicomTag.SamplesPerPixel, (ushort)1 },
            { FellowOakDicom.DicomTag.PhotometricInterpretation, "MONOCHROME2" },
            { FellowOakDicom.DicomTag.BitsAllocated, (ushort)16 },
            { FellowOakDicom.DicomTag.BitsStored, (ushort)16 },
            { FellowOakDicom.DicomTag.HighBit, (ushort)15 },
            { FellowOakDicom.DicomTag.PixelRepresentation, (ushort)1 },
            { FellowOakDicom.DicomTag.NumberOfFrames, 2 },
        };
        var position = new FellowOakDicom.DicomDataset { { FellowOakDicom.DicomTag.ImagePositionPatient, new[] { "-120", "-100", "-600" } } };
        var orientation = new FellowOakDicom.DicomDataset { { FellowOakDicom.DicomTag.ImageOrientationPatient, new[] { "1", "0", "0", "0", "1", "0" } } };
        ds.Add(new FellowOakDicom.DicomSequence(FellowOakDicom.DicomTag.PerFrameFunctionalGroupsSequence,
            new FellowOakDicom.DicomDataset { new FellowOakDicom.DicomSequence(FellowOakDicom.DicomTag.PlanePositionSequence, position) }));
        ds.Add(new FellowOakDicom.DicomSequence(FellowOakDicom.DicomTag.SharedFunctionalGroupsSequence,
            new FellowOakDicom.DicomDataset { new FellowOakDicom.DicomSequence(FellowOakDicom.DicomTag.PlaneOrientationSequence, orientation) }));
        var pixels = FellowOakDicom.Imaging.DicomPixelData.Create(ds, true);
        for (int f = 0; f < 2; f++) pixels.AddFrame(new FellowOakDicom.IO.Buffer.MemoryByteBuffer(new byte[8]));
        new FellowOakDicom.DicomFile(ds).Save(System.IO.Path.Combine(dir.Path, "enhanced.dcm"));

        var result = DicomSeriesLoader.LoadDirectory(dir.Path);
        Assert.Equal(new Point3(-120, -100, -600), result.Series.Volume.Frame.Origin);
        Assert.DoesNotContain(result.Warnings, w => w.Contains("no patient position"));
        // Multi-frame objects are exported as the volume, not sent as they are.
        Assert.Null(result.Series.Metadata.SourceFiles);
    }
}

internal sealed class SyncProgress<T>(Action<T> report) : IProgress<T>
{
    public void Report(T value) => report(value);
}

/// <summary>A clock that moves only when the code under test waits.</summary>
internal sealed class FakeClock
{
    public readonly DateTimeOffset Start = new(2026, 12, 4, 9, 0, 0, TimeSpan.Zero);
    private TimeSpan _elapsed;

    public DateTimeOffset Now() => Start + _elapsed;

    public Task Delay(TimeSpan wait, CancellationToken cancellationToken)
    {
        _elapsed += wait;
        return Task.CompletedTask;
    }
}

public class ServerMeshSplitterTests
{
    private static (Volume Volume, byte[] Labels) Phantom()
    {
        var v = new Volume(40, 40, 40, new VoxelSpacing(0.8, 0.8, 2.0));
        var labels = new byte[v.Voxels.Length];
        void Box(byte label, int x0, int x1, int y0, int y1, int z0, int z1)
        {
            for (int z = z0; z < z1; z++)
            for (int y = y0; y < y1; y++)
            for (int x = x0; x < x1; x++)
                labels[v.IndexOf(x, y, z)] = label;
        }
        Box(3, 4, 20, 4, 20, 4, 20);     // a "kidney"...
        Box(9, 9, 15, 9, 15, 9, 15);     // ...with a "cyst" inside it (higher id, as on the server)
        Box(5, 26, 34, 4, 12, 4, 12);    // a separate organ
        Box(7, 26, 32, 20, 26, 20, 26);  // an organ in two pieces
        Box(7, 26, 32, 30, 36, 30, 36);
        return (v, labels);
    }

    /// <summary>The server's layout: one mesh per label, appended in increasing label order.</summary>
    private static (SurfaceMesh Combined, Dictionary<byte, SurfaceMesh> Parts) ServerStyleMesh(Volume v, byte[] labels)
    {
        var parts = new Dictionary<byte, SurfaceMesh>();
        foreach (byte label in new byte[] { 3, 5, 7, 9 })
            parts[label] = SurfaceExtractor.Extract(v, labels, label, step: 1)!;
        var vertices = new List<float>();
        var indices = new List<int>();
        foreach (var mesh in parts.Values)
        {
            int offset = vertices.Count / 3;
            vertices.AddRange(mesh.Vertices);
            indices.AddRange(mesh.Indices.Select(i => i + offset));
        }
        return (new SurfaceMesh(vertices.ToArray(), indices.ToArray()), parts);
    }

    [Fact]
    public void Splits_the_combined_mesh_back_into_each_label()
    {
        var (v, labels) = Phantom();
        var (combined, parts) = ServerStyleMesh(v, labels);

        var split = ServerMeshSplitter.SplitByLabel(combined, v, labels);

        Assert.Equal(new byte[] { 3, 5, 7, 9 }, split.Keys.Order());
        foreach (var (label, mesh) in parts)
        {
            Assert.Equal(mesh.VertexCount, split[label].VertexCount);
            Assert.Equal(mesh.TriangleCount, split[label].TriangleCount);
            Assert.Equal(mesh.Vertices, split[label].Vertices);
        }
    }

    [Fact]
    public void Keeps_the_server_tissue_colours_per_organ()
    {
        var (v, labels) = Phantom();
        var (combined, parts) = ServerStyleMesh(v, labels);
        // Colour each label's vertices as the server does (one tissue colour per label).
        var colours = new byte[combined.VertexCount * 4];
        int at = 0;
        foreach (var (label, mesh) in parts)
            for (int i = 0; i < mesh.VertexCount; i++, at++)
            {
                colours[at * 4] = (byte)(label * 20); colours[at * 4 + 1] = 100; colours[at * 4 + 2] = 50; colours[at * 4 + 3] = 255;
            }
        var coloured = new SurfaceMesh(combined.Vertices, combined.Indices, colours);

        // Through MZ3, as the app receives it.
        var stream = new MemoryStream();
        Mz3WithColours(stream, coloured);
        stream.Position = 0;
        var read = Mz3.Read(stream);
        Assert.Equal(colours, read.Colours);

        var split = ServerMeshSplitter.SplitByLabel(read, v, labels);
        Assert.Equal(new Rgba(140, 100, 50, 1), RemoteSegmentationService.ServerColour(split[7]));
        Assert.Null(RemoteSegmentationService.ServerColour(parts[7]));
        var structures = SegmentationResult.DescribeLabels(v, labels, colourOf: (l, n) => RemoteSegmentationService.ServerColour(split[l]) ?? LabelPalette.ColourFor(l, n),
            meshOf: l => split[l]);
        Assert.Equal(new Rgba(60, 100, 50, 1), structures.Single(s => s.Label == 3).Colour);
    }

    /// <summary>An MZ3 with per-vertex RGBA, laid out as the server's export.py writes it.</summary>
    private static void Mz3WithColours(Stream stream, SurfaceMesh mesh)
    {
        var w = new BinaryWriter(stream);
        w.Write((ushort)0x5A4D); w.Write((ushort)(1 | 2 | 4)); w.Write((uint)mesh.TriangleCount); w.Write((uint)mesh.VertexCount); w.Write(0u);
        foreach (int i in mesh.Indices) w.Write(i);
        foreach (float f in mesh.Vertices) w.Write(f);
        w.Write(mesh.Colours!);
        w.Flush();
    }

    [Fact]
    public void Finds_blocks_no_triangle_crosses()
    {
        var mesh = new SurfaceMesh(new float[18], [0, 1, 2, 2, 1, 0, 3, 5, 4]);
        var blocks = ServerMeshSplitter.FindBlocks(mesh);
        Assert.Equal([(0, 2), (3, 5)], blocks.Select(b => (b.First, b.Last)));
        Assert.Equal([0, 1], blocks[0].Triangles);
    }

    [Fact]
    public void Keeps_labels_in_increasing_order_along_the_blocks()
    {
        // Block 1 looks more like label 0 than label 1, but it comes after a block of label 1, so it must be 1 or 2.
        int[][] votes = [[0, 10, 0], [6, 5, 0], [0, 0, 9], [0, 0, 0]];
        Assert.Equal([1, 1, 2, -1], ServerMeshSplitter.AssignInOrder(votes, 3));
    }

    [Fact]
    public void A_block_forced_under_another_label_is_not_trusted()
    {
        // As in review: the order puts both blocks under label 0, though the second looks partly like label 1.
        int[][] votes = [[10, 0], [7, 4]];
        var assigned = ServerMeshSplitter.AssignInOrder(votes, 2);
        Assert.Equal([0, 0], assigned);
        Assert.Equal([0, 1], ServerMeshSplitter.UnsureLabels(votes, assigned, 2).Order());
        // Every label has its own block: nothing to doubt.
        Assert.Empty(ServerMeshSplitter.UnsureLabels([[10, 2], [3, 9]], [0, 1], 2));
    }

    private static (Volume Volume, byte[] Labels) AdjacentOrgans()
    {
        var v = new Volume(30, 20, 20, VoxelSpacing.Isotropic(1));
        var labels = new byte[v.Voxels.Length];
        for (int z = 4; z < 16; z++)
        for (int y = 4; y < 16; y++)
        for (int x = 3; x < 27; x++)
            labels[v.IndexOf(x, y, z)] = x < 15 ? (byte)4 : (byte)6; // two organs sharing a face at x = 15
        return (v, labels);
    }

    private static SurfaceMesh Append(params SurfaceMesh[] meshes)
    {
        var vertices = new List<float>();
        var indices = new List<int>();
        foreach (var mesh in meshes)
        {
            int offset = vertices.Count / 3;
            vertices.AddRange(mesh.Vertices);
            indices.AddRange(mesh.Indices.Select(i => i + offset));
        }
        return new SurfaceMesh(vertices.ToArray(), indices.ToArray());
    }

    [Fact]
    public void Adjacent_organs_split_at_their_shared_boundary()
    {
        var (v, labels) = AdjacentOrgans();
        var four = SurfaceExtractor.Extract(v, labels, 4, step: 1)!;
        var six = SurfaceExtractor.Extract(v, labels, 6, step: 1)!;

        var split = ServerMeshSplitter.SplitByLabel(Append(four, six), v, labels);
        Assert.Equal(four.Vertices, split[4].Vertices);
        Assert.Equal(six.Vertices, split[6].Vertices);
    }

    [Fact]
    public void Adjacent_organs_out_of_order_fall_back_to_the_label_map()
    {
        var (v, labels) = AdjacentOrgans();
        var four = SurfaceExtractor.Extract(v, labels, 4, step: 1)!;
        var six = SurfaceExtractor.Extract(v, labels, 6, step: 1)!;

        // Not in increasing label order, so the order rule would put both organs' surfaces under one label.
        var split = ServerMeshSplitter.SplitByLabel(Append(six, four), v, labels);
        Assert.Empty(split);
        // Each organ then gets its own surface from the label map.
        var structures = SegmentationResult.DescribeLabels(v, labels, meshOf: l => split.GetValueOrDefault(l));
        Assert.Equal(2, structures.Count);
        Assert.All(structures, s => Assert.NotNull(s.Mesh));
    }

    [Fact]
    public async Task Remote_results_use_the_server_mesh_per_structure()
    {
        var series = PhantomGenerator.CreateChestSeries(40, 40, 40);
        var v = series.Volume;
        // The phantom label map, copied voxel for voxel onto the series' grid.
        var labels = new byte[v.Voxels.Length];
        var (pv, plabels) = Phantom();
        for (int z = 0; z < 40; z++) for (int y = 0; y < 40; y++) for (int x = 0; x < 40; x++)
            labels[v.IndexOf(x, y, z)] = plabels[pv.IndexOf(x, y, z)];
        var mesh = ServerStyleMesh(v, labels).Combined;

        var structures = RemoteSegmentationService.BuildStructures(v, labels, mesh);

        Assert.Equal([3, 5, 7, 9], structures.Select(s => (int)s.Label));
        Assert.Equal(mesh.TriangleCount, structures.Sum(s => s.Mesh!.TriangleCount));
        Assert.Equal("Right kidney", structures.Single(s => s.Label == 5).Name);
    }

    [Fact]
    public void Splits_by_the_servers_parts_exactly()
    {
        var (v, labels) = Phantom();
        var (combined, parts) = ServerStyleMesh(v, labels);
        var table = new List<ApiMeshPart>();
        int vertex = 0, face = 0;
        foreach (var (label, mesh) in parts)
        {
            table.Add(new ApiMeshPart(label, vertex, mesh.VertexCount, face, mesh.TriangleCount));
            vertex += mesh.VertexCount;
            face += mesh.TriangleCount;
        }

        var split = ServerMeshSplitter.SplitByParts(combined, table)!;

        Assert.Equal(parts.Keys.Order(), split.Keys.Order());
        foreach (var (label, mesh) in parts)
        {
            Assert.Equal(mesh.Vertices, split[label].Vertices);
            Assert.Equal(mesh.Indices, split[label].Indices);
        }
        // Labelled even where the label map alone would leave it out: the server says which surface is which.
        var structures = RemoteSegmentationService.BuildStructures(v, labels, combined, null, table);
        Assert.Equal(combined.TriangleCount, structures.Sum(s => s.Mesh!.TriangleCount));
    }

    [Fact]
    public void Ignores_a_table_of_parts_that_does_not_fit_the_mesh()
    {
        var (v, labels) = Phantom();
        var (combined, parts) = ServerStyleMesh(v, labels);
        var first = parts[3];

        Assert.Null(ServerMeshSplitter.SplitByParts(combined, [])); // empty
        Assert.Null(ServerMeshSplitter.SplitByParts(combined, [new ApiMeshPart(3, 0, first.VertexCount, 0, first.TriangleCount)])); // not all of it
        Assert.Null(ServerMeshSplitter.SplitByParts(combined, [new ApiMeshPart(3, 0, combined.VertexCount + 1, 0, 1)])); // past the end
        Assert.Null(ServerMeshSplitter.SplitByParts(combined, [new ApiMeshPart(0, 0, combined.VertexCount, 0, combined.TriangleCount)])); // no label
        // Faces that reach outside their part's vertices: the table belongs to another mesh.
        Assert.Null(ServerMeshSplitter.SplitByParts(combined,
        [
            new ApiMeshPart(3, 0, 1, 0, combined.TriangleCount),
            new ApiMeshPart(5, 1, combined.VertexCount - 1, 0, 0),
        ]));
        // Falls back to matching pieces to the label map.
        var structures = RemoteSegmentationService.BuildStructures(v, labels, combined, null, [new ApiMeshPart(3, 0, 1, 0, 1)]);
        Assert.Equal([3, 5, 7, 9], structures.Select(s => (int)s.Label));
    }

    [Fact]
    public void An_organ_the_server_sent_no_surface_for_is_drawn_as_its_own_tissue()
    {
        var (v, labels) = Phantom();
        var (_, parts) = ServerStyleMesh(v, labels);
        // The server's surfaces for every label but 7, carrying light (R) and the tissue of label 3 (G), in label order.
        var vertices = new List<float>();
        var indices = new List<int>();
        var colours = new List<byte>();
        foreach (var (label, mesh) in parts.Where(p => p.Key != 7).OrderBy(p => p.Key))
        {
            int offset = vertices.Count / 3;
            vertices.AddRange(mesh.Vertices);
            indices.AddRange(mesh.Indices.Select(i => i + offset));
            for (int i = 0; i < mesh.VertexCount; i++) colours.AddRange([200, 2, 0, 255]);
        }
        var textured = new SurfaceMesh(vertices.ToArray(), indices.ToArray(), colours.ToArray());

        var structures = RemoteSegmentationService.BuildStructures(v, labels, null, textured);

        var built = structures.Single(s => s.Label == 7);
        int tissue = ServerTissues.IndexOf(built.Name);
        Assert.Equal(ServerTissues.ColourOf(built.Name), built.Colour);
        Assert.All(Enumerable.Range(0, built.Mesh!.VertexCount), i => Assert.Equal(new Rgba(255, (byte)tissue, 0, 1), built.Mesh.VertexColour(i)));
        Assert.Equal((byte)2, structures.Single(s => s.Label == 5).Mesh!.Colours![1]); // the server's own data is kept
    }
}

public class ServerTissuesTests
{
    [Theory]
    [InlineData("Right lung middle lobe", "lung")]
    [InlineData("Lung tumor", "other")]
    [InlineData("Portal vein and splenic vein", "vein")]
    [InlineData("Left rib 4", "bone")]
    [InlineData("Gallbladder", "gallbladder")]
    [InlineData("Urinary bladder", "bladder")]
    [InlineData("Spinal cord", "nerve")]
    [InlineData("Lung arteries", "artery")]
    [InlineData("Lung veins", "vein")]
    [InlineData("Coronary arteries", "artery")]
    [InlineData("Celiac trunk", "artery")]
    [InlineData("Renal arteries", "artery")]
    [InlineData("Venous sinuses", "vein")]
    [InlineData("Left ventricle", "heart")]
    [InlineData("Brain ventricles", "brain")]
    [InlineData("Left optic nerve", "nerve")]
    [InlineData("Left parotid gland", "thyroid")]
    [InlineData("Hard palate", "bone")]
    [InlineData("Something new", "other")]
    public void Matches_the_server_tissue_of_a_name(string name, string tissue) =>
        Assert.Equal(tissue, ServerTissues.All[ServerTissues.IndexOf(name)].Name);

    [Fact]
    public void Keeps_the_server_order()
    {
        // The shader indexes its texture layers by the server's Tissue enum order.
        Assert.Equal(11, ServerTissues.IndexOf("lung"));
        Assert.Equal(18, ServerTissues.IndexOf("unknown"));
        Assert.Equal(19, ServerTissues.All.Count);
    }
}

public class StructureGroupsTests
{
    private static SegmentedStructure S(byte label, string name) => new(label, name, new Rgba(1, 2, 3), 1, 1, null);

    private static IReadOnlyList<StructureGroup> Arrange(params string[] names) =>
        StructureGroups.Arrange(names.Select((name, i) => S((byte)(i + 1), name)));

    private static string[] Names(StructureGroup group) => group.Structures.Select(s => s.Name).ToArray();

    [Theory]
    [InlineData("Liver", StructureGroups.Organs)]
    [InlineData("Heart", StructureGroups.Organs)]
    [InlineData("Gallbladder", StructureGroups.Organs)]
    [InlineData("Left adrenal gland", StructureGroups.Organs)]
    [InlineData("Right lung middle lobe", StructureGroups.Organs)]
    [InlineData("Portal vein and splenic vein", StructureGroups.Vessels)]
    [InlineData("Hepatic vessel", StructureGroups.Vessels)]
    [InlineData("Coronary arteries", StructureGroups.Vessels)]
    [InlineData("Venous sinuses", StructureGroups.Vessels)]
    [InlineData("Left rib 7", StructureGroups.Bones)]
    [InlineData("Left hip", StructureGroups.Bones)]
    [InlineData("Skull", StructureGroups.Bones)]
    [InlineData("Left iliopsoas", StructureGroups.Muscles)]
    [InlineData("Brain", StructureGroups.Nerves)]
    [InlineData("Spinal cord", StructureGroups.Nerves)]
    [InlineData("Left kidney cyst", StructureGroups.Other)]
    [InlineData("Liver tumor", StructureGroups.Other)]
    [InlineData("Trachea", StructureGroups.Other)]
    [InlineData("Structure 250", StructureGroups.Other)]
    public void Groups_by_tissue(string name, string group) => Assert.Equal(group, StructureGroups.GroupOf(name));

    [Fact]
    public void Lists_groups_in_the_server_viewers_order()
    {
        var groups = Arrange("Trachea", "Brain", "Left gluteus maximus", "Sternum", "Aorta", "Liver");
        Assert.Equal(["Internal Organs", "Blood Vessels", "Bones", "Muscles", "Nervous System", "Other Structures"], groups.Select(g => g.Name));
        Assert.All(groups, g => Assert.Empty(g.Subgroups));
    }

    [Fact]
    public void Puts_vertebrae_then_ribs_in_their_own_groups_within_the_bones()
    {
        var bones = Assert.Single(Arrange("Left rib 10", "Sacrum", "Vertebrae S1", "Vertebrae L1", "Right rib 1", "Vertebrae T10", "Left rib 2", "Vertebrae T2", "Vertebrae C7"));
        Assert.Equal(["Vertebrae", "Ribs"], bones.Subgroups.Select(g => g.Name));
        Assert.Equal(["Vertebrae C7", "Vertebrae T2", "Vertebrae T10", "Vertebrae L1", "Vertebrae S1"], Names(bones.Subgroups[0]));
        Assert.Equal(["Left rib 2", "Left rib 10", "Right rib 1"], Names(bones.Subgroups[1]));
        Assert.Equal([.. Names(bones.Subgroups[0]), .. Names(bones.Subgroups[1]), "Sacrum"], Names(bones));
    }

    [Fact]
    public void Groups_the_heart_only_once_it_is_split_into_chambers()
    {
        var whole = Assert.Single(Arrange("Heart", "Left lung upper lobe", "Liver"));
        Assert.Equal(["Lung Lobes"], whole.Subgroups.Select(g => g.Name));
        Assert.Equal(["Left lung upper lobe", "Heart", "Liver"], Names(whole));

        var split = Assert.Single(Arrange("Myocardium", "Left atrium", "Right ventricle", "Liver"));
        Assert.Equal(["Left atrium", "Myocardium", "Right ventricle"], Names(Assert.Single(split.Subgroups)));
    }

    [Fact]
    public void Lists_every_server_label_once()
    {
        var all = Enumerable.Range(1, ServerLabels.Count).Select(i => S((byte)i, ServerLabels.DisplayName(i))).ToList();
        var groups = StructureGroups.Arrange(all);
        Assert.Equal(all.Select(s => s.Label), groups.SelectMany(g => g.Structures).Select(s => s.Label).Order());
        Assert.All(groups, g => Assert.Subset(g.Structures.ToHashSet(), g.Subgroups.SelectMany(x => x.Structures).ToHashSet()));
    }
}

public class JobProgressTests
{
    private static readonly DateTimeOffset T0 = new(2026, 12, 4, 9, 0, 0, TimeSpan.Zero);

    private static DateTimeOffset At(double seconds) => T0.AddSeconds(seconds);

    [Fact]
    public void Fills_with_the_time_waited_against_the_time_left()
    {
        var bar = new JobProgress();
        Assert.Equal(0, bar.Update(At(0), 100));
        Assert.Equal(0.25, bar.Update(At(25), 75)!.Value, 6);
        Assert.Equal(0.5, bar.Update(At(50), 50)!.Value, 6);
    }

    [Fact]
    public void Never_goes_back_when_the_estimate_grows_and_stops_short_of_done()
    {
        var bar = new JobProgress();
        Assert.Equal(0, bar.Update(At(0), 100));
        Assert.Equal(0.5, bar.Update(At(50), 50)!.Value, 6);
        Assert.Equal(0.5, bar.Update(At(60), 140)!.Value, 6); // the job turned out slower
        Assert.Equal(JobProgress.MaxBeforeDone, bar.Update(At(500), 0));
    }

    [Fact]
    public void Has_no_fraction_before_the_first_estimate()
    {
        var bar = new JobProgress();
        Assert.Null(bar.Update(At(10), null));
        Assert.Null(bar.EstimatedSince);
    }

    [Fact]
    public void Holds_its_place_when_the_estimate_drops_out()
    {
        var bar = new JobProgress();
        Assert.Equal(0, bar.Update(At(0), 80));
        Assert.Equal(0.2, bar.Update(At(20), 80)!.Value, 6);
        Assert.Equal(0.2, bar.Update(At(30), null)!.Value, 6); // e.g. the engine loading
        Assert.Equal(0.5, bar.Update(At(50), 50)!.Value, 6);
    }

    [Fact]
    public void Counts_the_time_waited_from_the_first_estimate()
    {
        var bar = new JobProgress();
        Assert.Null(bar.Update(At(300), null)); // five minutes with no estimate do not fill the bar
        Assert.Equal(0, bar.Update(At(300), 60));
        Assert.Equal(At(300), bar.EstimatedSince);
        Assert.Equal(0.5, bar.Update(At(330), 30)!.Value, 6);
    }

    [Fact]
    public void Carries_on_from_an_earlier_first_estimate()
    {
        var bar = new JobProgress(At(0));
        Assert.Equal(0.8, bar.Update(At(240), 60)!.Value, 6);
    }

    [Theory]
    [InlineData(0, "Less than a minute left")]
    [InlineData(59, "Less than a minute left")]
    [InlineData(60, "About 1 min left")]
    [InlineData(61, "About 2 min left")]
    [InlineData(3540, "About 59 min left")]
    [InlineData(3541, "About 1 h left")]
    [InlineData(5400, "About 1 h 30 min left")]
    public void Describes_the_time_left_in_whole_minutes(int seconds, string expected) =>
        Assert.Equal(expected, JobProgress.DescribeTimeLeft(seconds));

    [Theory]
    [InlineData(null, null)]
    [InlineData(0, null)]
    [InlineData(1, "1 scan ahead of yours")]
    [InlineData(3, "3 scans ahead of yours")]
    public void Describes_the_scans_ahead(int? ahead, string? expected) =>
        Assert.Equal(expected, JobProgress.DescribeQueue(ahead));
}
