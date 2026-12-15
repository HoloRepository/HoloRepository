//
//  HoloServerAPI.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import Foundation

// Types copy the HoloRepository server's API contract (src/server/API contract.md, v0.1.0): same names and values.
// They stay separate from the app's own models. The server has no accounts, so requests carry no token.

/// Kind of file stored on the server. Values the app doesn't know yet decode as `unknown`, so a newer server
/// doesn't break the record list.
enum APIFileType: String, Decodable, Hashable, Sendable {
    case nifti
    case niftiSegmented = "nifti_segmented"
    /// JSON naming each label in the label map: `{"<id>": {"name", "parent", "ml", "tissue"}}`.
    case labelTable = "label_table"
    case mz3
    /// JSON: where each structure is in the textured mesh (`[APIMeshPart]`). Not in jobs meshed before it existed.
    case meshParts = "mesh_parts"
    case unknown

    init(from decoder: any Decoder) throws {
        self = APIFileType(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// How a mesh is coloured. New results have only `textured`; older ones may also, or only, have `coloured`, which the
/// app doesn't use.
enum APIMeshStyle: String, Decodable, Hashable, Sendable {
    case coloured
    case textured
    case unknown

    init(from decoder: any Decoder) throws {
        self = APIMeshStyle(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// One structure's place in the record's textured mesh (an entry of the `mesh_parts` file): its vertices and faces
/// are these contiguous ranges, and its faces use only its own vertices.
nonisolated struct APIMeshPart: Decodable, Hashable, Sendable {
    let label: Int
    let firstVertex: Int
    let vertexCount: Int
    let firstFace: Int
    let faceCount: Int
}

/// The body of an error reply (4xx except 422).
nonisolated struct APIErrorReply: Decodable, Sendable {
    let detail: String?
    let code: String?
}

/// A single file. Download it with `GET /files/{file_id}`.
struct APIFileRecord: Decodable, Hashable, Sendable {
    let id: String
    let fileType: APIFileType
    /// Set for `mz3` files only.
    let meshStyle: APIMeshStyle?
}

/// A record, linking all the files that belong to one upload. The server lists finished records only, newest first.
struct APIRecord: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let files: [APIFileRecord]
    /// Display name set on the server (`PATCH /records/{id}`, added after v0.1.0); nil until renamed, or on an
    /// older server.
    var name: String? = nil

    /// The mesh for the tissue shader: per vertex, ambient light in red and the tissue in green (see
    /// `holo_tissue.js`). Every new result has it; a record without it can't be opened.
    var texturedMesh: APIFileRecord? {
        files.first { $0.fileType == .mz3 && $0.meshStyle == .textured }
    }

    /// The label map (`nifti_segmented`): which organ each voxel is, drawn over the CT on the 2D views.
    var labelMap: APIFileRecord? {
        files.first { $0.fileType == .niftiSegmented }
    }

    /// The structures' names, volumes and tissues (`label_table`).
    var labelTable: APIFileRecord? {
        files.first { $0.fileType == .labelTable }
    }

    /// Where each structure is in the textured mesh (`mesh_parts`). Without it the whole model is shown.
    var meshParts: APIFileRecord? {
        files.first { $0.fileType == .meshParts }
    }

    /// The CT itself (`nifti`), for the 2D views. Can be hundreds of MB.
    var ct: APIFileRecord? {
        files.first { $0.fileType == .nifti }
    }

    /// Short form of the id (the server's job id) for lists, e.g. "1a2b3c4d".
    var shortID: String { String(id.prefix(8)) }

    /// The server's name for the record, or "Scan 1a2b3c4d".
    var title: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return "Scan \(shortID)"
    }

    /// The longest name the server takes (`RecordRename`).
    static let maxNameLength = 100

    /// `text` as the server would save it (trimmed), or nil if it's empty or too long. The server counts characters
    /// as Python does (Unicode scalars), so some emoji count as two or more.
    static func validName(_ text: String) -> String? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.unicodeScalars.count <= maxNameLength else { return nil }
        return name
    }
}

/// Why a server request failed, in plain words for the screen.
enum HoloServerError: LocalizedError, Equatable {
    case invalidAddress
    case unreachable
    case notAHoloRepositoryServer
    case fileNotFound
    /// The server says the record or its file is gone (`record_not_found`, `file_not_found`).
    case scanDeleted
    /// The scan's job is still running, or one of its files is being downloaded (`job_not_finished`, `file_in_use`).
    case scanInUse
    /// The server is older than rename and delete (`PATCH`/`DELETE /records/{id}` answer 404 without a code).
    case serverNeedsUpdate
    /// The server refused the name (422).
    case invalidName
    case unexpectedStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            "The server address isn't valid. It should look like http://192.168.1.20:8000."
        case .unreachable:
            "Can't reach the HoloRepository server. Check it's running and that this phone is on the same network."
        case .notAHoloRepositoryServer:
            "That address answered, but it isn't a HoloRepository server."
        case .fileNotFound:
            "The server no longer has this file. Refresh the list and try again."
        case .scanDeleted:
            "This scan has been deleted from the server."
        case .scanInUse:
            "This scan is in use on the server. Try again in a moment."
        case .serverNeedsUpdate:
            "This server needs updating to rename or delete scans."
        case .invalidName:
            "A name needs 1 to \(APIRecord.maxNameLength) characters."
        case .unexpectedStatus(let code):
            "The server couldn't answer (error \(code)). Try again in a moment."
        }
    }
}

/// Reads records and downloads files from the HoloRepository server, and renames or deletes records. It never uploads
/// scans.
struct HoloServerClient: Sendable {
    let baseURL: URL
    var session: URLSession = .shared

    /// The server's host and port as file-name text, e.g. "192_168_1_20-8000". Cached files start with it, so two
    /// servers' files never share a name.
    var cacheKey: String {
        let host = (baseURL.host() ?? "").map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" }
        return "\(String(host))-\(baseURL.port ?? (baseURL.scheme == "https" ? 443 : 80))"
    }

    /// `GET /records`.
    func records() async throws -> [APIRecord] {
        let data = try await get("records", timeout: 15)
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode([APIRecord].self, from: data)
        } catch {
            throw HoloServerError.notAHoloRepositoryServer
        }
    }

    /// `GET /files/{file_id}`: the file's raw bytes.
    func file(id: String) async throws -> Data {
        try await get("files/\(id)", timeout: 120)
    }

    /// `GET /files/{file_id}`, saved straight to `destination` (for large files such as the label map and CT).
    /// `progress` is called with 0...1 as it downloads, on any thread.
    func download(id: String, to destination: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        var request = URLRequest(url: baseURL.appending(path: "files/\(id)"), timeoutInterval: 300)
        request.httpMethod = "GET"
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await session.download(for: request,
                                                               delegate: progress.map(DownloadProgress.init))
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw HoloServerError.unreachable
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw HoloServerError.unreachable }
        guard (200..<300).contains(status) else {
            let body = try? Data(contentsOf: temporary)
            throw Self.error(status: status, body: body, path: "files/\(id)")
        }
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: destination)
        try manager.moveItem(at: temporary, to: destination)
    }

    /// `PATCH /records/{id}`: sets the record's name for everyone using the server. `name` should come from
    /// `APIRecord.validName`.
    func rename(id: String, to name: String) async throws {
        let body = try JSONEncoder().encode(["name": name])
        _ = try await send("PATCH", "records/\(id)", body: body, timeout: 15)
    }

    /// `DELETE /records/{id}`: deletes the scan and everything found on it from the server, for everyone.
    func delete(id: String) async throws {
        _ = try await send("DELETE", "records/\(id)", timeout: 30)
    }

    private func get(_ path: String, timeout: TimeInterval) async throws -> Data {
        try await send("GET", path, timeout: timeout)
    }

    private func send(_ method: String, _ path: String, body: Data? = nil, timeout: TimeInterval) async throws -> Data {
        var request = URLRequest(url: baseURL.appending(path: path), timeoutInterval: timeout)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw HoloServerError.unreachable
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw HoloServerError.unreachable }
        guard (200..<300).contains(status) else { throw Self.error(status: status, body: data, path: path) }
        return data
    }

    /// The error for a failed reply. The server's error replies carry a `code`: `record_not_found` and
    /// `file_not_found` mean the scan was deleted; `job_not_finished` and `file_in_use` that it's busy. A 404 without
    /// one isn't from a HoloRepository server, except for a file, which older servers (before the codes) answered
    /// that way, and for `records/{id}`, which servers before rename and delete don't have.
    static func error(status: Int, body: Data?, path: String) -> HoloServerError {
        let code = body.flatMap { try? JSONDecoder().decode(APIErrorReply.self, from: $0) }?.code
        switch (status, code) {
        case (_, "record_not_found"), (_, "file_not_found"): return .scanDeleted
        case (_, "job_not_finished"), (_, "file_in_use"): return .scanInUse
        case (404, nil) where path.hasPrefix("files/"): return .fileNotFound
        case (404, nil) where path.hasPrefix("records/"): return .serverNeedsUpdate
        case (405, nil) where path.hasPrefix("records/"): return .serverNeedsUpdate
        case (404, nil): return .notAHoloRepositoryServer
        case (422, _): return .invalidName
        default: return .unexpectedStatus(status)
        }
    }
}

/// Reports a download's progress (`URLSessionTask.progress`) as it goes.
private nonisolated final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(_ report: @escaping @Sendable (Double) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        observation = task.progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
            report(progress.fractionCompleted)
        }
    }
}

/// Where the server is. Saved on the device; the default suits the iOS Simulator with the server on the same Mac.
enum HoloServerSettings {
    static let addressKey = "holoServerAddress"
    static let defaultAddress = "http://127.0.0.1:8000"

    static var address: String {
        get { UserDefaults.standard.string(forKey: addressKey) ?? defaultAddress }
        set { UserDefaults.standard.set(newValue, forKey: addressKey) }
    }

    /// An http(s) URL with a host, or nil. A missing scheme is taken as http.
    nonisolated static func url(from text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains("://") { trimmed = "http://" + trimmed }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty else { return nil }
        return url
    }

    static var client: HoloServerClient? {
        url(from: address).map { HoloServerClient(baseURL: $0) }
    }
}

/// Server files downloaded for the viewer, kept in the app's caches folder (iOS may clear it when space is low).
/// The viewer page reads them as `server/<name>` through `ViewerSchemeHandler`.
enum ServerFileCache {
    nonisolated static var directory: URL {
        URL.cachesDirectory.appending(path: "ServerFiles", directoryHint: .isDirectory)
    }

    /// File name for a server's file id, e.g. "1a2b…-mesh-textured" on 127.0.0.1:8000 ->
    /// "127_0_0_1-8000-1a2b…-mesh-textured.mz3" (`server` is `HoloServerClient.cacheKey`). Nil for ids that aren't
    /// plain letters, digits, '-' and '_', so an id can never point outside the folder.
    nonisolated static func fileName(forFileID id: String, extension ext: String, server: String) -> String? {
        let name = "\(server)-\(id)"
        guard !id.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return "\(name).\(ext)"
    }

    /// A cached file by name, or nil if it isn't there (or the name could reach outside the folder).
    static func url(forName name: String) -> URL? {
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { return nil }
        let url = directory.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path()) ? url : nil
    }

    /// Downloads a server file once (straight to disk) and returns its name in the cache.
    static func file(_ file: APIFileRecord, extension ext: String, using client: HoloServerClient,
                     progress: (@Sendable (Double) -> Void)? = nil) async throws -> String {
        guard let name = fileName(forFileID: file.id, extension: ext, server: client.cacheKey) else { throw HoloServerError.fileNotFound }
        if url(forName: name) != nil { return name }
        try await client.download(id: file.id, to: directory.appending(path: name), progress: progress)
        return name
    }

    /// Downloads the record's textured mesh once and returns its name in the cache.
    static func mesh(for record: APIRecord, using client: HoloServerClient) async throws -> String {
        guard let mesh = record.texturedMesh,
              let name = fileName(forFileID: mesh.id, extension: "mz3", server: client.cacheKey) else {
            throw HoloServerError.fileNotFound
        }
        if url(forName: name) != nil { return name }
        let data = try await client.file(id: mesh.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: name), options: [.atomic, .completeFileProtection])
        return name
    }

    /// Deletes everything cached for one record from one server (`server` is `HoloServerClient.cacheKey`): its
    /// downloads and the organs cut from them. Every such file is named "<server>-<record id>-…".
    static func removeFiles(forRecord id: String, server: String) {
        guard ScanLink.isValidRecordID(id) else { return }
        let manager = FileManager.default
        let prefix = "\(server)-\(id)-"
        let names = (try? manager.contentsOfDirectory(atPath: directory.path())) ?? []
        for name in names where name.hasPrefix(prefix) {
            try? manager.removeItem(at: directory.appending(path: name))
        }
    }
}
