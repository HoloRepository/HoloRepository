import CryptoKit
import Foundation

/// The two file formats the viewer can open.
nonisolated enum ScanFormat: String, Codable, Sendable {
    /// A series of DICOM slices (`.dcm`, or extensionless files with a DICOM header).
    case dicom
    /// A single NIfTI volume (`.nii` or `.nii.gz`).
    case nifti

    var title: String {
        switch self {
        case .dicom: "DICOM"
        case .nifti: "NIfTI"
        }
    }
}

/// One scan the user can view: either a DICOM series or a NIfTI volume.
///
/// A scan is always read from where its files already are; the app never copies it.
/// It is either just *opened* (forgotten when the app quits) or kept in the app's list of scans
/// (the app remembers where it is, so it can be reopened quickly).
nonisolated struct Scan: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var format: ScanFormat
    /// The modality the DICOM files give, such as "CT" ("" when unknown, e.g. most NIfTI files).
    var modality: String
    /// Short human-readable description, e.g. "129 slices · 3 Jan 2002".
    var summary: String
    var imageFiles: [URL]
    /// What the files hold, the same wherever they are (see `ScanContent`). Pairs the scan with jobs it was
    /// sent in even after it was moved, removed and opened again, or opened from a copy. Nil when unknown.
    var contentID: String?
    /// True when the scan is kept in the app's list of scans.
    var isRecent: Bool
    var addedAt: Date
    /// True once the user renamed the scan. Only such a name is sent to the server; the automatic one never is.
    var nameChosen = false

    var symbol: String {
        switch format {
        case .dicom: "square.stack.3d.up"
        case .nifti: "cube"
        }
    }

    init(id: UUID = UUID(), name: String, format: ScanFormat, modality: String, summary: String,
         imageFiles: [URL], contentID: String? = nil, isRecent: Bool = false, addedAt: Date = .now) {
        self.id = id
        self.name = name
        self.format = format
        self.modality = modality
        self.summary = summary
        self.imageFiles = imageFiles
        self.contentID = contentID
        self.isRecent = isRecent
        self.addedAt = addedAt
    }
}

extension Scan {
    /// The scan's files as comparable paths, to tell whether two scans are the same files.
    nonisolated static func fileSet(_ files: [URL]) -> Set<String> {
        Set(files.map { $0.standardizedFileURL.path })
    }
}

/// Tells whether two scans are the same scan, whatever their files are called and wherever they are.
nonisolated enum ScanContent {
    /// A DICOM series: its Series Instance UID, which is unique to that series, and how many files it has
    /// (part of a series is a different scan to the server).
    static func id(dicomSeries uid: String?, fileCount: Int) -> String? {
        guard let uid = uid?.trimmingCharacters(in: .whitespaces), !uid.isEmpty else { return nil }
        return "dicom:\(uid):\(fileCount)"
    }

    /// A NIfTI file: its size and a hash of three megabytes of it, from the start (the header), the middle
    /// and the end. The start alone isn't enough: files resampled to the same grid can have identical headers
    /// and only air in their first slices. Reads the file, so call it off the main thread.
    static func id(nifti file: URL) -> String? {
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let piece = 1 << 20
        var hasher = SHA256()
        for offset in Set([0, max(0, size / 2 - piece / 2), max(0, size - piece)]).sorted() {
            guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let data = try? handle.read(upToCount: piece), !data.isEmpty else { return nil }
            hasher.update(data: data)
        }
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return "\(niftiKind):\(size):\(hash)"
    }

    /// Changed when the way NIfTI files are fingerprinted changes, so old and new fingerprints are never compared.
    private static let niftiKind = "nifti2"

    /// Whether two content ids were made the same way (both DICOM, or both with this version's NIfTI hash),
    /// so comparing them means something.
    static func comparable(_ a: String, _ b: String) -> Bool {
        a.prefix { $0 != ":" } == b.prefix { $0 != ":" }
    }

    /// Works out the id of a scan saved before scans had one. Reads its files, so call it off the main thread.
    static func id(of scan: Scan) -> String? {
        switch scan.format {
        case .nifti:
            return scan.imageFiles.count == 1 ? id(nifti: scan.imageFiles[0]) : nil
        case .dicom:
            guard let first = scan.imageFiles.first else { return nil }
            return id(dicomSeries: DicomHeaderReader.read(first)?.seriesInstanceUID, fileCount: scan.imageFiles.count)
        }
    }
}

nonisolated extension URL {
    /// True for `.nii` and `.nii.gz` files.
    var isNIfTI: Bool {
        let name = lastPathComponent.lowercased()
        return name.hasSuffix(".nii") || name.hasSuffix(".nii.gz")
    }

    /// File name without `.nii`, `.nii.gz` or `.dcm`.
    var scanBaseName: String {
        var name = lastPathComponent
        for ext in [".nii.gz", ".nii", ".dcm"] where name.lowercased().hasSuffix(ext) {
            name.removeLast(ext.count)
            break
        }
        return name
    }
}
