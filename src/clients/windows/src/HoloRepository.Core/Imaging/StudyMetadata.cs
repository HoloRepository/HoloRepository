namespace HoloRepository.Core.Imaging;

/// <summary>Descriptive, non-pixel information about a loaded series.</summary>
public sealed record StudyMetadata
{
    public string PatientName { get; init; } = "Anonymous";
    public string PatientId { get; init; } = "UNKNOWN";
    public string Modality { get; init; } = "CT";
    public string StudyDescription { get; init; } = string.Empty;
    public string SeriesDescription { get; init; } = string.Empty;
    public string StudyInstanceUid { get; init; } = string.Empty;
    public string SeriesInstanceUid { get; init; } = string.Empty;
    public DateTime? StudyDate { get; init; }
    public string Source { get; init; } = string.Empty;

    /// <summary>Folder or file the series was read from, when it came from disk.</summary>
    public string? SourcePath { get; init; }

    /// <summary>
    /// The files holding exactly this series, when it can be sent on unchanged; null when the volume differs from its
    /// files (images left out, multi-frame objects) or did not come from files.
    /// </summary>
    public IReadOnlyList<string>? SourceFiles { get; init; }

    /// <summary>The format of <see cref="SourceFiles"/>: DICOM images, or one NIfTI file.</summary>
    public SeriesFormat SourceFormat { get; init; } = SeriesFormat.Dicom;
    public bool IsSynthetic { get; init; }

    /// <summary>Window to open the series with (from the DICOM header or the image statistics); null means use a CT preset.</summary>
    public WindowLevel? DefaultWindow { get; init; }

    /// <summary>Patient name with DICOM person-name separators replaced for display.</summary>
    public string PatientDisplayName => PatientName.Replace('^', ' ').Trim();
}

/// <summary>The file format a series was read from.</summary>
public enum SeriesFormat
{
    Dicom,
    Nifti,
}

/// <summary>A volume together with its metadata.</summary>
public sealed record LoadedSeries(StudyMetadata Metadata, Volume Volume);
