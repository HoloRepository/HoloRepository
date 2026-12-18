import Foundation
import zlib

/// The body of a `POST /new-job` request: a multipart form with the scan and the job's options.
///
/// The body is streamed to the server straight from the scan's files, so nothing is copied on this Mac
/// and a large scan is never held in memory. For DICOM, the series is put in a ZIP as it is sent, as the
/// server expects. Its exact length is worked out first (from the files' sizes), so the server and the
/// progress bar know how much is coming.
nonisolated struct UploadPackage: Sendable {
    let boundary: String
    /// The whole body's length in bytes.
    let length: Int64
    fileprivate let parts: [Part]

    fileprivate enum Part: Sendable {
        /// Bytes known up front (form fields, part headers, the end of the form).
        case bytes(Data)
        /// A file sent as it is (a NIfTI scan).
        case file(URL, size: Int64)
        /// DICOM files, as one uncompressed ZIP.
        case zip([ZipEntry])
    }

    fileprivate struct ZipEntry: Sendable {
        let url: URL
        let name: Data
        let size: Int64
    }

    /// The most files the server takes in one DICOM upload (its `MAX_ZIP_FILES`); it refuses more with `upload_too_large`.
    static let maxFiles = 50_000

    /// Temporary files earlier versions of the app wrote while sending, removed at launch.
    static let filePrefix = "holo-upload-"

    /// Plans the request body: reads only the files' sizes, so it is quick. Call it off the main thread
    /// all the same (a network drive can be slow to answer). The caller must have read access to the files
    /// until the upload ends.
    static func make(format: ScanFormat, files: [URL], model: String,
                     addons: [ServerClient.Addon]) throws -> UploadPackage {
        let boundary = "HoloRepository-\(UUID().uuidString)"
        func field(_ name: String, _ value: String) -> Data {
            Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        func size(of file: URL) throws -> Int64 {
            do {
                guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw CocoaError(.fileReadUnknown) }
                return Int64(size)
            } catch {
                throw ServerError("Couldn't read the scan's files to send them: \(error.localizedDescription)")
            }
        }

        var head = field("file_type", format == .dicom ? "dicom" : "nifti") + field("model", model)
        for addon in addons { head += field("addons", addon.rawValue) }
        // A neutral file name: the scan's own may contain the patient's name, and the server reads the
        // file's format from its content, not its name.
        let fileName: String
        let contentType: String
        let body: Part
        switch format {
        case .dicom:
            fileName = "scan.zip"
            contentType = "application/zip"
            guard !files.isEmpty else { throw ServerError("The scan has no files to send.") }
            // Refused before anything is sent: the server would only refuse it after the whole upload. Also keeps the
            // ZIP within the classic format's 65,535 files.
            guard files.count <= Self.maxFiles else {
                throw ServerError("The scan has \(files.count.formatted()) files, more than the server takes (\(maxFiles.formatted())). Choose a folder with only the series you want segmented.")
            }
            body = .zip(try files.enumerated().map { index, file in
                // Numbered names: slices from different folders can share a file name.
                ZipEntry(url: file, name: Data((String(format: "%05d", index + 1) + ".dcm").utf8), size: try size(of: file))
            })
        case .nifti:
            guard let file = files.first else { throw ServerError("The scan has no file to send.") }
            fileName = file.lastPathComponent.lowercased().hasSuffix(".gz") ? "scan.nii.gz" : "scan.nii"
            contentType = "application/octet-stream"
            body = .file(file, size: try size(of: file))
        }
        head += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\nContent-Type: \(contentType)\r\n\r\n".utf8)
        let parts: [Part] = [.bytes(head), body, .bytes(Data("\r\n--\(boundary)--\r\n".utf8))]
        let length = try parts.reduce(Int64(0)) { $0 + (try $1.length) }
        return UploadPackage(boundary: boundary, length: length, parts: parts)
    }

    /// Writes the whole body to `out`, reading the files as it goes. Returns when done, or throws when a
    /// file can't be read, changed size since `make`, or the upload was stopped (the stream was closed).
    /// Not private, so the tests can check the body it writes.
    func write(to out: OutputStream) throws {
        let writer = StreamWriter(out)
        for part in parts {
            switch part {
            case .bytes(let data):
                try writer.write(data)
            case .file(let url, let size):
                _ = try writer.copy(url, expecting: size)
            case .zip(let entries):
                try writeZip(entries, with: writer)
            }
        }
    }

    /// Streams DICOM files as a ZIP with uncompressed ("stored") entries: slices barely compress, and
    /// storing is quick. Each file's checksum is only known once it has been read, so it follows the
    /// file in a "data descriptor" (and is in the central directory at the end), as ZIP allows.
    private func writeZip(_ entries: [ZipEntry], with writer: StreamWriter) throws {
        var central = Data()
        var offset: UInt32 = 0
        for entry in entries {
            let local = ZipFormat.localHeader(name: entry.name)
            try writer.write(local)
            let crc = try writer.copy(entry.url, expecting: entry.size)
            let size = UInt32(entry.size)
            try writer.write(ZipFormat.dataDescriptor(crc: crc, size: size))
            central += ZipFormat.centralHeader(name: entry.name, crc: crc, size: size, offset: offset)
            offset += UInt32(local.count) + size + UInt32(ZipFormat.dataDescriptorLength)
        }
        try writer.write(central)
        try writer.write(ZipFormat.end(count: entries.count, centralSize: UInt32(central.count), centralOffset: offset))
    }

    /// Removes temporary upload files left by earlier versions of the app, which copied the scan first.
    static func removeLeftovers() {
        let folder = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(filePrefix) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }
}

nonisolated private extension UploadPackage.Part {
    var length: Int64 {
        get throws {
            switch self {
            case .bytes(let data):
                return Int64(data.count)
            case .file(_, let size):
                return size
            case .zip(let entries):
                var total: Int64 = 0
                for entry in entries {
                    let name = Int64(entry.name.count)
                    total += Int64(ZipFormat.localHeaderLength) + name + entry.size + Int64(ZipFormat.dataDescriptorLength)
                    total += Int64(ZipFormat.centralHeaderLength) + name
                }
                total += Int64(ZipFormat.endLength)
                guard total < 0xFFFF_FFFF else { throw ServerError("The scan is too large to send in one piece (over 4 GB).") }
                return total
            }
        }
    }
}

// MARK: - Writing to the upload stream

/// Writes to the stream URLSession reads the body from. Writes wait while the network catches up.
nonisolated private final class StreamWriter {
    private let out: OutputStream
    private static let chunk = 1 << 20

    init(_ out: OutputStream) {
        self.out = out
    }

    func write(_ data: Data) throws {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return }
            var sent = 0
            while sent < buffer.count {
                let n = out.write(base + sent, maxLength: buffer.count - sent)
                guard n > 0 else { throw UploadStopped() } // closed: the upload was stopped or failed
                sent += n
            }
        }
    }

    /// Sends a file in pieces and returns its CRC-32 (for ZIP). Throws if its size isn't `expected`
    /// any more: the server would get a broken body.
    func copy(_ url: URL, expecting expected: Int64) throws -> UInt32 {
        let input: FileHandle
        do {
            input = try FileHandle(forReadingFrom: url)
        } catch {
            throw ServerError("Couldn't read the scan's files to send them: \(error.localizedDescription)")
        }
        defer { try? input.close() }
        var crc = zlib.crc32(0, nil, 0)
        var total: Int64 = 0
        while true {
            let piece: Data
            do {
                guard let read = try input.read(upToCount: Self.chunk), !read.isEmpty else { break }
                piece = read
            } catch {
                throw ServerError("Couldn't read the scan's files to send them: \(error.localizedDescription)")
            }
            total += Int64(piece.count)
            guard total <= expected else { throw Self.changed }
            crc = piece.withUnsafeBytes { buffer in
                zlib.crc32(crc, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count))
            }
            try write(piece)
        }
        guard total == expected else { throw Self.changed }
        return UInt32(truncatingIfNeeded: crc)
    }

    private static let changed = ServerError("A file of the scan changed or was moved while it was being sent. Try again.")
}

/// The upload stream was closed before the whole body was written.
nonisolated private struct UploadStopped: Error {}

/// The pieces of a ZIP file (the classic format: up to 65,535 files and 4 GB).
nonisolated private enum ZipFormat {
    static let localHeaderLength = 30
    static let dataDescriptorLength = 16
    static let centralHeaderLength = 46
    static let endLength = 22
    /// Bit 3: sizes and checksum follow the data. Bit 11: names are UTF-8.
    static let flags: UInt16 = 0x0808

    static func localHeader(name: Data) -> Data {
        var data = Data()
        data.append(le32: 0x0403_4B50)
        data.append(le16: 20)            // version needed: 2.0
        data.append(le16: flags)
        data.append(le16: 0)             // method: stored
        data.append(le16: 0)             // time
        data.append(le16: 0x0021)        // date: 1 Jan 1980
        data.append(le32: 0)             // checksum, sizes: in the data descriptor
        data.append(le32: 0)
        data.append(le32: 0)
        data.append(le16: UInt16(name.count))
        data.append(le16: 0)             // extra field length
        data.append(name)
        return data
    }

    static func dataDescriptor(crc: UInt32, size: UInt32) -> Data {
        var data = Data()
        data.append(le32: 0x0807_4B50)
        data.append(le32: crc)
        data.append(le32: size)          // compressed size
        data.append(le32: size)          // uncompressed size
        return data
    }

    static func centralHeader(name: Data, crc: UInt32, size: UInt32, offset: UInt32) -> Data {
        var data = Data()
        data.append(le32: 0x0201_4B50)
        data.append(le16: 20)            // made by: 2.0
        data.append(le16: 20)            // version needed
        data.append(le16: flags)
        data.append(le16: 0)             // stored
        data.append(le16: 0)
        data.append(le16: 0x0021)
        data.append(le32: crc)
        data.append(le32: size)
        data.append(le32: size)
        data.append(le16: UInt16(name.count))
        data.append(le16: 0)             // extra
        data.append(le16: 0)             // comment
        data.append(le16: 0)             // disk
        data.append(le16: 0)             // internal attributes
        data.append(le32: 0)             // external attributes
        data.append(le32: offset)
        data.append(name)
        return data
    }

    static func end(count: Int, centralSize: UInt32, centralOffset: UInt32) -> Data {
        var data = Data()
        data.append(le32: 0x0605_4B50)
        data.append(le16: 0)
        data.append(le16: 0)
        data.append(le16: UInt16(count))
        data.append(le16: UInt16(count))
        data.append(le32: centralSize)
        data.append(le32: centralOffset)
        data.append(le16: 0)             // comment length
        return data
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

// MARK: - Sending

/// Sends an `UploadPackage` with URLSession, writing the body on a thread of its own as the network
/// takes it. Reports progress once per whole percent, and the server's reply when it comes.
///
/// URLSession calls it on its own queue and the writer runs on its thread, so everything it changes is
/// behind `lock`.
nonisolated final class UploadSender: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let package: UploadPackage
    private let report: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var lastPercent = -1
    private var reply = Data()
    private var writeError: Error?
    private var writerStream: OutputStream?
    private var task: URLSessionTask?
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    /// How the request ended, when it ended before `send` was waiting for it (stopped at once, say).
    private var finished: Result<(Data, HTTPURLResponse), Error>?

    init(_ package: UploadPackage, progress: @escaping @Sendable (Double) -> Void) {
        self.package = package
        self.report = progress
    }

    /// Sends the request with the package as its body, and returns the server's reply.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.setValue(String(package.length), forHTTPHeaderField: "Content-Length")
        let session = URLSession(configuration: ServerClient.configuration(.ephemeral), delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.uploadTask(withStreamedRequest: request)
        lock.withLock { self.task = task }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Stopping just before this cancels the task at once, and URLSession may report that before
                // anyone waits for it: then it is answered now, or it would wait for ever.
                let early: Result<(Data, HTTPURLResponse), Error>? = lock.withLock {
                    if let finished { return finished }
                    self.continuation = continuation
                    return nil
                }
                if let early { continuation.resume(with: early) } else { task.resume() }
            }
        } onCancel: {
            task.cancel()
        }
    }

    // URLSession asks for the body (again, if it has to resend it).
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    needNewBodyStream completionHandler: @escaping @Sendable (InputStream?) -> Void) {
        var input: InputStream?
        var bound: OutputStream?
        Stream.getBoundStreams(withBufferSize: 1 << 20, inputStream: &input, outputStream: &bound)
        guard let input, let bound else { return completionHandler(nil) }
        let previous: OutputStream? = lock.withLock {
            let previous = writerStream
            writerStream = bound
            writeError = nil
            return previous
        }
        previous?.close() // an earlier attempt's writer stops
        let package = package
        nonisolated(unsafe) let output = bound // only this thread writes to it; closing it from elsewhere is safe
        let thread = Thread { [weak self] in
            output.open()
            do {
                try package.write(to: output)
            } catch is UploadStopped {
                // The upload was stopped or failed; URLSession reports why.
            } catch {
                // The body can't be finished: stop the request at once, or the server would wait for the rest.
                self?.writerFailed(output, error)
            }
            output.close()
        }
        thread.name = "Upload body"
        thread.qualityOfService = .userInitiated
        thread.start()
        completionHandler(input)
    }

    private func writerFailed(_ stream: OutputStream, _ error: Error) {
        let task: URLSessionTask? = lock.withLock {
            guard writerStream === stream else { return nil }
            writeError = error
            return self.task
        }
        task?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard package.length > 0 else { return }
        let fraction = min(1, Double(totalBytesSent) / Double(package.length))
        let percent = Int(fraction * 100)
        let isNew = lock.withLock {
            guard percent != lastPercent else { return false }
            lastPercent = percent
            return true
        }
        if isNew { report(fraction) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { reply.append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (reply, writeError, writer) = lock.withLock { (self.reply, self.writeError, self.writerStream) }
        writer?.close()
        let result: Result<(Data, HTTPURLResponse), Error>
        if let writeError {
            result = .failure(writeError) // a file that couldn't be read explains it better than the broken upload
        } else if let error {
            result = .failure(error)
        } else if let http = task.response as? HTTPURLResponse {
            result = .success((reply, http))
        } else {
            result = .failure(ServerError("The server sent an unexpected reply."))
        }
        let continuation = lock.withLock {
            defer { self.continuation = nil }
            if self.continuation == nil { finished = result }
            return self.continuation
        }
        continuation?.resume(with: result)
    }
}
