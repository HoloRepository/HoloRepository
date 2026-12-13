import Foundation

/// What the importer found in the files or folders the user picked.
nonisolated struct ImportResult: Sendable {
    var scans: [Scan] = []
    /// Human-readable problems worth telling the user about (empty or unreadable files).
    var warnings: [String] = []
}

/// Turns user-picked files/folders into `Scan`s.
///
/// - `.nii` / `.nii.gz` files become one scan each.
/// - DICOM files are grouped into series by their SeriesInstanceUID.
/// - DICOM-SEG (segmentation) series are skipped without a word: they come with many datasets, and the app opens CT images only.
/// - DICOM files without images (DICOMDIR indexes, reports, saved display settings) are skipped.
nonisolated enum ScanImporter {
    static func importItems(at urls: [URL]) -> ImportResult {
        var niftiFiles: [URL] = []
        var dicomFiles: [(url: URL, header: DicomHeader)] = []
        var emptyFiles = 0
        var unreadable = 0

        for file in allFiles(in: urls) {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size == 0 { emptyFiles += 1; continue }

            if file.isNIfTI {
                niftiFiles.append(file)
            } else if file.lastPathComponent.uppercased() == "DICOMDIR" {
                continue // an index of the other files, not an image
            } else if file.pathExtension.lowercased() == "dcm" || DicomHeaderReader.hasDicomMagic(file) {
                // Many systems don't use ".dcm": files are named by their ID ("1.2.840….971", where
                // macOS sees "971" as the extension) or end in ".IMA". The file's own marker decides.
                if let header = DicomHeaderReader.read(file) {
                    if header.mediaStorageSOPClassUID != dicomDirClassUID { dicomFiles.append((file, header)) }
                } else {
                    unreadable += 1
                }
            }
        }

        var result = ImportResult()
        result.scans += niftiFiles.sorted { $0.path < $1.path }.map { file in
            Scan(name: file.scanBaseName, format: .nifti, modality: "", summary: "NIfTI volume", imageFiles: [file])
            // No fingerprint here: it reads the file, and a picked folder may hold many. It is worked out for
            // the scan that is opened (`AppModel`), or in the background for scans only added to the list.
        }
        let (dicomScans, _, nonImage) = groupDicom(dicomFiles)
        result.scans += dicomScans

        if result.scans.isEmpty && nonImage > 0 {
            result.warnings.append(nonImage == 1
                ? "1 DICOM item has no images (for example a report) and wasn't opened."
                : "\(nonImage) DICOM items have no images (for example reports) and weren't opened.")
        }

        if emptyFiles > 0 {
            result.warnings.append(emptyFiles == 1
                ? "1 file is empty (0 bytes) and was skipped. The download may be incomplete."
                : "\(emptyFiles) files are empty (0 bytes) and were skipped. The download may be incomplete.")
        }
        if unreadable > 0 {
            result.warnings.append("\(unreadable) DICOM file\(unreadable == 1 ? "" : "s") couldn't be read (unsupported encoding).")
        }
        return result
    }

    // MARK: - Files

    private static func allFiles(in urls: [URL]) -> [URL] {
        var files: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if !isDirectory.boolValue {
                files.append(url)
                continue
            }
            let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles])
            while let item = enumerator?.nextObject() as? URL {
                if (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    files.append(item)
                }
            }
        }
        return files
    }

    // MARK: - DICOM series

    /// Media Storage SOP Class of a DICOMDIR (an index of the files on a disc or in an export).
    private static let dicomDirClassUID = "1.2.840.10008.1.3.10"

    /// DICOM modalities that hold no image: structured reports, presentation states, key objects,
    /// registrations, radiotherapy plans and structures, documents, waveforms.
    private static let nonImageModalities: Set<String> = [
        "SR", "PR", "KO", "REG", "RTSTRUCT", "RTPLAN", "RTRECORD", "DOC", "PLAN", "FID",
        "ECG", "HD", "AU", "RWV",
    ]

    /// Returns the image series as scans, plus how many segmentation and non-image series were skipped.
    private static func groupDicom(_ files: [(url: URL, header: DicomHeader)])
        -> (scans: [Scan], segmentations: Int, nonImage: Int) {
        // Group by series UID; fall back to the containing folder if a file has none.
        let groups = Dictionary(grouping: files) { file in
            file.header.seriesInstanceUID ?? file.url.deletingLastPathComponent().path
        }

        var imageSeries: [(header: DicomHeader, files: [URL])] = []
        var segmentations = 0
        var nonImage = 0
        for (_, members) in groups {
            let header = members[0].header
            if header.modality == "SEG" { segmentations += 1; continue } // segmentation objects aren't images
            if let modality = header.modality, nonImageModalities.contains(modality) { nonImage += 1; continue }
            let urls = members.map(\.url).sorted { $0.lastPathComponent < $1.lastPathComponent }
            imageSeries.append((header, urls))
        }

        let scans = imageSeries.map { series -> Scan in
            let header = series.header
            let modality = header.modality ?? ""
            // Prefer the series description; otherwise "CT series 3" rather than a long UID folder name.
            let fallback = header.seriesNumber.map { "series \($0)" } ?? "series"
            let description = header.seriesDescription ?? fallback
            var name = modality.isEmpty ? description.capitalizedFirst : "\(modality) · \(description)"
            if name.count > 60 { name = String(name.prefix(57)) + "…" }

            var parts: [String] = []
            if series.files.count == 1, let frames = header.numberOfFrames, frames > 1 {
                parts.append("\(frames) frames")
            } else {
                parts.append("\(series.files.count) slice\(series.files.count == 1 ? "" : "s")")
            }
            if let date = formattedDate(header.studyDate) { parts.append(date) }
            return Scan(name: name, format: .dicom, modality: modality, summary: parts.joined(separator: " · "),
                        imageFiles: series.files,
                        contentID: ScanContent.id(dicomSeries: header.seriesInstanceUID, fileCount: series.files.count))
        }

        // By name; scans with the same name by where they are, so the order is the same every time.
        let sorted = scans.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? ($0.imageFiles.first?.path ?? "") < ($1.imageFiles.first?.path ?? "") : order == .orderedAscending
        }
        return (sorted, segmentations, nonImage)
    }

    private static func formattedDate(_ dicomDate: String?) -> String? {
        guard let dicomDate, dicomDate.count == 8 else { return nil }
        let parser = DateFormatter()
        parser.dateFormat = "yyyyMMdd"
        parser.locale = Locale(identifier: "en_US_POSIX")
        guard let date = parser.date(from: dicomDate) else { return nil }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

nonisolated private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
