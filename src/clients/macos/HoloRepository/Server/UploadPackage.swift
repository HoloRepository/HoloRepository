import Foundation

/// The body of a `POST /new-job` request: a multipart form with the scan and the job's options.
///
/// It is written to a temporary file so that a large scan is streamed to the server instead of
/// being held in memory. For DICOM, the series is put in a ZIP inside that file, as the server
/// expects. The file is a short-lived copy of the scan: `delete()` removes it as soon as the
/// upload ends, and leftovers (if the app was quit mid-upload) are removed at the next launch.
nonisolated struct UploadPackage: Sendable {
    let bodyFile: URL
    let boundary: String

    /// Temporary files start with this, so leftovers can be found and removed.
    static let filePrefix = "holo-upload-"

    /// Builds the request body. Slow for a large series (it reads every file), so call it off the
    /// main thread. The caller must have read access to the scan's files.
    static func make(format: ScanFormat, files: [URL], model: String,
                     addons: [ServerClient.Addon]) throws -> UploadPackage {
        let boundary = "HoloRepository-\(UUID().uuidString)"
        let bodyFile = FileManager.default.temporaryDirectory
            .appending(path: "\(filePrefix)\(UUID().uuidString).form")
        guard FileManager.default.createFile(atPath: bodyFile.path, contents: nil),
              let out = try? FileHandle(forWritingTo: bodyFile) else {
            throw ServerError("Couldn't prepare the scan for upload (no space for a temporary file?).")
        }
        do {
            defer { try? out.close() }
            func field(_ name: String, _ value: String) throws {
                try out.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
            }
            try field("file_type", format == .dicom ? "dicom" : "nifti")
            try field("model", model)
            for addon in addons { try field("addons", addon.rawValue) }

            let fileName = format == .dicom ? "scan.zip" : safeFileName(files.first?.lastPathComponent ?? "scan.nii")
            let contentType = format == .dicom ? "application/zip" : "application/octet-stream"
            try out.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\nContent-Type: \(contentType)\r\n\r\n".utf8))
            switch format {
            case .dicom:
                var zip = ZipWriter(out)
                for (index, file) in files.enumerated() {
                    if Task.isCancelled { throw CancellationError() }
                    // Numbered names: slices from different folders can share a file name.
                    let name = String(format: "%05d-", index + 1) + safeFileName(file.lastPathComponent)
                    try zip.add(name: name, data: Data(contentsOf: file))
                }
                try zip.finish()
            case .nifti:
                guard let file = files.first else { throw ServerError("The scan has no file to send.") }
                try copy(file, to: out)
            }
            try out.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        } catch {
            try? FileManager.default.removeItem(at: bodyFile)
            if error is ServerError || error is CancellationError { throw error }
            throw ServerError("Couldn't read the scan's files to send them: \(error.localizedDescription)")
        }
        return UploadPackage(bodyFile: bodyFile, boundary: boundary)
    }

    func delete() {
        try? FileManager.default.removeItem(at: bodyFile)
    }

    /// Removes temporary upload files left over from an earlier run.
    static func removeLeftovers() {
        let folder = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(filePrefix) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    /// A file name that can't break the form's header line.
    private static func safeFileName(_ name: String) -> String {
        let cleaned = name.map { "\"\\\r\n/".contains($0) ? "_" : $0 }
        return cleaned.isEmpty ? "file" : String(cleaned)
    }

    private static func copy(_ file: URL, to out: FileHandle) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty {
            try out.write(contentsOf: chunk)
        }
    }
}

/// Writes a ZIP archive with uncompressed ("stored") entries. DICOM slices barely compress, and
/// storing keeps this simple and quick. Limits of the plain ZIP format: 65,535 files, 4 GB.
nonisolated struct ZipWriter {
    private let out: FileHandle
    private var central = Data()
    private var count = 0
    private var offset: UInt64 = 0

    init(_ out: FileHandle) {
        self.out = out
    }

    mutating func add(name: String, data: Data) throws {
        let nameBytes = Data(name.utf8)
        guard count < 0xFFFF, offset + UInt64(data.count) + UInt64(nameBytes.count) + 30 < 0xFFFF_FFFF else {
            throw ServerError("The scan is too large to send in one piece (over 4 GB or 65,535 files).")
        }
        let crc = CRC32.checksum(data)
        let size = UInt32(data.count)
        let localOffset = UInt32(offset)

        var local = Data()
        local.append(le32: 0x0403_4B50)     // local file header
        local.append(le16: 20)              // version needed: 2.0
        local.append(le16: 0x0800)          // flags: names are UTF-8
        local.append(le16: 0)               // method: stored
        local.append(le16: 0)               // time
        local.append(le16: 0x0021)          // date: 1 Jan 1980
        local.append(le32: crc)
        local.append(le32: size)            // compressed size
        local.append(le32: size)            // uncompressed size
        local.append(le16: UInt16(nameBytes.count))
        local.append(le16: 0)               // extra field length
        local.append(nameBytes)
        try out.write(contentsOf: local)
        try out.write(contentsOf: data)
        offset += UInt64(local.count + data.count)

        central.append(le32: 0x0201_4B50)   // central directory header
        central.append(le16: 20)            // made by: 2.0
        central.append(le16: 20)            // version needed
        central.append(le16: 0x0800)
        central.append(le16: 0)
        central.append(le16: 0)
        central.append(le16: 0x0021)
        central.append(le32: crc)
        central.append(le32: size)
        central.append(le32: size)
        central.append(le16: UInt16(nameBytes.count))
        central.append(le16: 0)             // extra
        central.append(le16: 0)             // comment
        central.append(le16: 0)             // disk
        central.append(le16: 0)             // internal attributes
        central.append(le32: 0)             // external attributes
        central.append(le32: localOffset)
        central.append(nameBytes)
        count += 1
    }

    mutating func finish() throws {
        guard offset + UInt64(central.count) < 0xFFFF_FFFF else {
            throw ServerError("The scan is too large to send in one piece (over 4 GB).")
        }
        var end = Data()
        end.append(le32: 0x0605_4B50)       // end of central directory
        end.append(le16: 0)
        end.append(le16: 0)
        end.append(le16: UInt16(count))
        end.append(le16: UInt16(count))
        end.append(le32: UInt32(central.count))
        end.append(le32: UInt32(offset))
        end.append(le16: 0)                 // comment length
        try out.write(contentsOf: central)
        try out.write(contentsOf: end)
    }
}

/// The CRC-32 checksum ZIP uses for each file.
nonisolated enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for byte in bytes {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

nonisolated private extension Data {
    mutating func append(le16 value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func append(le32 value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
