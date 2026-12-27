import CryptoKit
import Foundation
import Testing
import zlib
@testable import HoloRepository

/// The body of `POST /new-job`, streamed from the scan's files. For DICOM it holds a ZIP the app builds as it
/// sends, so the tests open that ZIP the way the server does, with Python's `zipfile`.
struct UploadPackageTests {
    /// Three DICOM files of different sizes, in two folders, two with the same name.
    private func dicomFiles(in folder: TestFolder) throws -> [URL] {
        [try folder.write(Data.pattern(70_000, seed: 1), to: "a/IM1"),
         try folder.write(Data.pattern(1, seed: 2), to: "a/IM2"),
         try folder.write(Data.pattern(2_500_000, seed: 3), to: "b/IM1")]
    }

    private func body(of package: UploadPackage) throws -> Data {
        let out = OutputStream(toMemory: ())
        out.open()
        defer { out.close() }
        try package.write(to: out)
        return try #require(out.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
    }

    /// The uploaded file's bytes: between the file part's headers and the end of the form.
    private func filePart(of body: Data, boundary: String) throws -> Data {
        let headerEnd = try #require(body.range(of: Data("Content-Type: application/".utf8)))
        let start = try #require(body.range(of: Data("\r\n\r\n".utf8), in: headerEnd.upperBound..<body.endIndex)).upperBound
        let end = try #require(body.range(of: Data("\r\n--\(boundary)--\r\n".utf8), options: .backwards)).lowerBound
        return body.subdata(in: start..<end)
    }

    // MARK: - The form

    @Test func theFormHasTheJobsOptions() throws {
        let folder = try TestFolder()
        let package = try UploadPackage.make(format: .dicom, files: try dicomFiles(in: folder), model: "nv-segment-ct",
                                             addons: [.kidney, .liver])
        let text = String(decoding: try body(of: package), as: UTF8.self)
        #expect(text.hasPrefix("--\(package.boundary)\r\n"))
        #expect(text.contains("name=\"file_type\"\r\n\r\ndicom\r\n"))
        #expect(text.contains("name=\"model\"\r\n\r\nnv-segment-ct\r\n"))
        #expect(text.contains("name=\"addons\"\r\n\r\nkidney\r\n"))
        #expect(text.contains("name=\"addons\"\r\n\r\nliver\r\n"))
        // A neutral file name: the scan's own could hold the patient's name.
        #expect(text.contains("name=\"file\"; filename=\"scan.zip\"\r\nContent-Type: application/zip\r\n"))
        #expect(text.hasSuffix("\r\n--\(package.boundary)--\r\n"))
    }

    @Test func everyAddonIsSentAsItsOwnField() throws {
        let folder = try TestFolder()
        let package = try UploadPackage.make(format: .dicom, files: try dicomFiles(in: folder), model: "m",
                                             addons: [.kidney, .coronaryArteries, .headGlands])
        let text = String(decoding: try body(of: package), as: UTF8.self)
        #expect(text.components(separatedBy: "name=\"addons\"").count - 1 == 3)
        #expect(text.contains("name=\"addons\"\r\n\r\ncoronary_arteries\r\n"))
        #expect(text.contains("name=\"addons\"\r\n\r\nhead_glands\r\n"))
    }

    @Test func theLengthWorkedOutFirstIsTheLengthSent() throws {
        let folder = try TestFolder()
        let dicom = try UploadPackage.make(format: .dicom, files: try dicomFiles(in: folder), model: "m", addons: [])
        #expect(Int64(try body(of: dicom).count) == dicom.length)

        let nifti = try UploadPackage.make(format: .nifti, files: [try folder.write(Data.pattern(123_457), to: "scan.nii.gz")],
                                           model: "m", addons: [.liver])
        #expect(Int64(try body(of: nifti).count) == nifti.length)
    }

    @Test func aNiftiFileIsSentAsItIs() throws {
        let folder = try TestFolder()
        let contents = Data.pattern(300_001)
        let package = try UploadPackage.make(format: .nifti, files: [try folder.write(contents, to: "Patient name.nii.gz")],
                                             model: "m", addons: [])
        let body = try body(of: package)
        #expect(String(decoding: body, as: UTF8.self).contains("filename=\"scan.nii.gz\""))
        #expect(try filePart(of: body, boundary: package.boundary) == contents)
    }

    @Test func aFileThatChangedSizeStopsTheUpload() throws {
        let folder = try TestFolder()
        let files = try dicomFiles(in: folder)
        let package = try UploadPackage.make(format: .dicom, files: files, model: "m", addons: [])
        try Data.pattern(10).write(to: files[0])
        #expect(throws: (any Error).self) { try body(of: package) }
    }

    @Test func aFileThatChangesWhileItIsSentStopsTheUpload() async throws {
        let folder = try TestFolder()
        let files = try dicomFiles(in: folder)
        let package = try UploadPackage.make(format: .dicom, files: files, model: "nv-segment-ct", addons: [])
        try Data.pattern(10).write(to: files[2]) // replaced after the sizes were read
        try await PretendServer.run({ _ in .json(#"{"id": "srv1"}"#) }) {
            let client = ServerClient(baseURL: PretendServer.address)
            let error = await #expect(throws: ServerError.self) { _ = try await client.startJob(package) { _ in } }
            #expect(error?.message == "A file of the scan changed or was moved while it was being sent. Try again.")
        }
    }

    @Test func progressIsReportedOncePerPercent() throws {
        let folder = try TestFolder()
        let package = try UploadPackage.make(format: .nifti, files: [try folder.write(Data.pattern(10_000), to: "scan.nii")],
                                             model: "nv-segment-ct", addons: [])
        let reports = Shared<[Double]>([])
        let sender = UploadSender(package) { fraction in reports.value.append(fraction) }
        let task = URLSession.shared.dataTask(with: PretendServer.address)
        let length = package.length
        for sent in [0, length / 1000, length / 100, length / 100 + 1, length / 2, length, length + 50] {
            sender.urlSession(.shared, task: task, didSendBodyData: 1, totalBytesSent: sent, totalBytesExpectedToSend: length)
        }
        #expect(reports.value.first == 0)
        #expect(reports.value.last == 1) // never more than all of it
        #expect(reports.value.count == 4) // 0 %, 1 %, 50 %, 100 %
    }

    @Test func anUploadThatEndsBeforeItIsWaitedForStillEnds() async throws {
        let folder = try TestFolder()
        let package = try UploadPackage.make(format: .nifti, files: [try folder.write(Data.pattern(1000), to: "scan.nii")],
                                             model: "nv-segment-ct", addons: [])
        let sender = UploadSender(package) { _ in }
        // Stopped at once: URLSession can report the end before `send` waits for it.
        let task = URLSession.shared.dataTask(with: PretendServer.address)
        sender.urlSession(.shared, task: task, didCompleteWithError: URLError(.cancelled))
        let ended = Shared(false)
        // A server that would take a minute to answer: only the end already reported can end it sooner.
        try await PretendServer.run({ _ in .json("{}", delay: 60) }) {
            Task {
                var request = URLRequest(url: PretendServer.address.appending(path: "new-job"))
                request.httpMethod = "POST"
                _ = try? await sender.send(request)
                ended.value = true
            }
            #expect(await waitUntil(5) { ended.value })
        }
    }

    @Test func aScanWithNoFilesIsntSent() {
        #expect(throws: ServerError.self) { try UploadPackage.make(format: .dicom, files: [], model: "m", addons: []) }
    }

    @Test func aScanWithTooManyFilesForAZipIsntSent() {
        // 65,535 is already too many: in a ZIP's last record, it means "see the larger record" to some readers.
        let files = (0..<65_535).map { URL(fileURLWithPath: "/nowhere/\($0).dcm") } // counted before they are read
        let error = #expect(throws: ServerError.self) { try UploadPackage.make(format: .dicom, files: files, model: "m", addons: []) }
        #expect(error?.message == "The scan has 65,535 files, more than fit in one upload (65,534). Choose a folder with only the series you want segmented.")
        #expect(error?.code == nil) // it says what's wrong on its own, without "too large for this server" before it

        // One fewer is allowed, though it is over the server's default limit: a server can be set to take more, so it
        // is left to the server to refuse. These fail only because they don't exist.
        let allowed = #expect(throws: ServerError.self) {
            try UploadPackage.make(format: .dicom, files: Array(files.dropLast()), model: "m", addons: [])
        }
        #expect(allowed?.message.hasPrefix("Couldn't read the scan's files") == true)
    }

    // MARK: - The ZIP

    @Test func theZipHoldsEveryFileUnchanged() throws {
        let folder = try TestFolder()
        let files = try dicomFiles(in: folder)
        let package = try UploadPackage.make(format: .dicom, files: files, model: "m", addons: [])
        let entries = try ZipReader.entries(of: try filePart(of: try body(of: package), boundary: package.boundary))

        #expect(entries.map(\.name) == ["00001.dcm", "00002.dcm", "00003.dcm"]) // numbered: two files share a name
        for (entry, file) in zip(entries, files) {
            let contents = try Data(contentsOf: file)
            #expect(entry.data == contents)
            #expect(entry.crc == contents.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) })
        }
    }

    /// The check the server's own code makes: Python's `zipfile` opens the ZIP, its checksums are right, and
    /// every file comes out with the same bytes.
    @Test(.enabled(if: Python.path != nil, "Python 3 wasn't found"))
    func pythonsZipfileOpensTheZip() throws {
        let folder = try TestFolder()
        let files = try dicomFiles(in: folder)
        let package = try UploadPackage.make(format: .dicom, files: files, model: "m", addons: [])
        let zipFile = try folder.write(try filePart(of: try body(of: package), boundary: package.boundary), to: "scan.zip")

        let output = try Python.run("""
            import hashlib, sys, zipfile
            with zipfile.ZipFile(sys.argv[1]) as archive:
                assert archive.testzip() is None, "a checksum is wrong"
                for info in archive.infolist():
                    print(info.filename, info.compress_type, hashlib.sha256(archive.read(info)).hexdigest())
            """, arguments: [zipFile.path])

        let expected = zip(1..., files).map { index, file in
            let hash = SHA256.hash(data: try! Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
            return String(format: "%05d.dcm 0 ", index) + hash // 0: stored, not compressed
        }
        #expect(output.split(separator: "\n").map(String.init) == expected)
    }

    /// On GitHub, the Python check must run, not be skipped.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOLO_REQUIRE_PYTHON"] == "1"))
    func pythonIsThereWhenRequired() {
        #expect(Python.path != nil)
    }
}

/// Reads a ZIP the way the server's `zipfile` does: from the central directory at the end, then each file's
/// local header.
nonisolated private enum ZipReader {
    struct Entry {
        let name: String
        let crc: UInt32
        let data: Data
    }

    struct Broken: Error {
        let reason: String
    }

    static func entries(of zip: Data) throws -> [Entry] {
        let bytes = [UInt8](zip)
        func u16(_ at: Int) throws -> Int {
            guard at + 2 <= bytes.count else { throw Broken(reason: "ends early") }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8
        }
        func u32(_ at: Int) throws -> UInt32 {
            guard at + 4 <= bytes.count else { throw Broken(reason: "ends early") }
            return UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }

        let end = bytes.count - 22
        guard end >= 0, try u32(end) == 0x0605_4B50 else { throw Broken(reason: "no end of central directory") }
        let count = try u16(end + 10)
        guard Int(try u32(end + 12)) + Int(try u32(end + 16)) == end else { throw Broken(reason: "central directory in the wrong place") }

        var entries: [Entry] = []
        var at = Int(try u32(end + 16))
        for _ in 0..<count {
            guard try u32(at) == 0x0201_4B50 else { throw Broken(reason: "bad central header") }
            guard try u16(at + 10) == 0 else { throw Broken(reason: "compressed") }
            let crc = try u32(at + 16)
            let size = Int(try u32(at + 20))
            guard Int(try u32(at + 24)) == size else { throw Broken(reason: "sizes differ") }
            let nameLength = try u16(at + 28)
            let extra = try u16(at + 30), comment = try u16(at + 32)
            let local = Int(try u32(at + 42))
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)

            guard try u32(local) == 0x0403_4B50 else { throw Broken(reason: "bad local header") }
            let localName = try u16(local + 26), localExtra = try u16(local + 28)
            let start = local + 30 + localName + localExtra
            guard start + size <= bytes.count else { throw Broken(reason: "file data ends early") }
            entries.append(Entry(name: name, crc: crc, data: Data(bytes[start..<(start + size)])))
            at += 46 + nameLength + extra + comment
        }
        return entries
    }
}

/// Runs Python 3 for the tests. The tests run inside the app's sandbox, where `/usr/bin/python3` (Xcode's) won't
/// start, so a Python installed elsewhere is used: `HOLO_TEST_PYTHON` (pass `TEST_RUNNER_HOLO_TEST_PYTHON` to
/// `xcodebuild`), python.org's, or Homebrew's.
nonisolated enum Python {
    static let path: String? = {
        let candidates = [ProcessInfo.processInfo.environment["HOLO_TEST_PYTHON"],
                          "/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
                          "/opt/homebrew/bin/python3",
                          "/usr/local/bin/python3"].compactMap { $0 }
        return candidates.first { path in
            FileManager.default.isExecutableFile(atPath: path) && (try? run("print(1)", with: path)) == "1"
        }
    }()

    struct Failed: Error, CustomStringConvertible {
        let description: String
    }

    static func run(_ script: String, arguments: [String] = []) throws -> String {
        guard let path else { throw Failed(description: "Python 3 wasn't found") }
        return try run(script, arguments: arguments, with: path)
    }

    private static func run(_ script: String, arguments: [String] = [], with python: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-I", "-c", script] + arguments
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let text = output.fileHandleForReading.readDataToEndOfFile()
        let problem = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failed(description: "Python failed: " + String(decoding: problem, as: UTF8.self))
        }
        return String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
