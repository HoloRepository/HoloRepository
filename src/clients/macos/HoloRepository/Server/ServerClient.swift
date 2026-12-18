import Foundation
import Synchronization

/// Talks to the HoloRepository server (the team's FastAPI app in `src/server`).
///
/// The server segments CT scans. Its API (`src/server/API contract.md`, v0.1.0):
///
/// 1. `POST /new-job`: upload a ZIP of DICOM files or a NIfTI file, get a job id.
/// 2. `GET /job-status?job_id=…`: poll until the job is done (with queue place and time left).
/// 3. `GET /records`: the files and name of each finished job. A record's id is its job's id.
/// 4. `GET /files/{id}`: download one file.
/// 5. `PATCH /records/{id}` renames a finished job; `DELETE /records/{id}` deletes one.
///
/// The server has no accounts. Nothing is sent until the user asks for a scan to be segmented.
nonisolated struct ServerClient: Sendable {
    let baseURL: URL

    /// Where the server is when it runs on this Mac (`uv run fastapi run`).
    static let defaultAddress = "http://127.0.0.1:8000"

    /// The routes the app uses, checked by `checkConnection`.
    static let requiredRoutes = ["/new-job", "/job-status", "/records", "/files/{file_id}"]

    /// A client for an address the user typed, such as "127.0.0.1:8000" or "http://server:8000".
    /// Returns nil if it isn't a usable http(s) address.
    init?(address: String) {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host() != nil else { return nil }
        baseURL = url
    }

    /// Whether two addresses are the same server: "localhost" and "127.0.0.1" are both this Mac, a missing
    /// port is the usual one, and a slash at the end doesn't matter.
    nonisolated static func sameServer(_ a: URL, _ b: URL?) -> Bool {
        guard let b else { return false }
        func key(_ url: URL) -> String {
            let scheme = url.scheme?.lowercased() ?? "http"
            var host = (url.host(percentEncoded: false) ?? "").lowercased()
            if ["localhost", "127.0.0.1", "::1"].contains(host) { host = "this-mac" }
            let port = url.port ?? (scheme == "https" ? 443 : 80)
            var path = url.path(percentEncoded: false)
            while path.hasSuffix("/") { path.removeLast() }
            return "\(scheme)://\(host):\(port)\(path)"
        }
        return key(a) == key(b)
    }

    init(baseURL: URL) {
        self.baseURL = baseURL
    }

    /// URL handlers put in front of the network in the app's own URL sessions (the upload's, and the viewer's
    /// downloads of results). Always empty in the app; the tests put their pretend server here.
    static var testProtocols: [AnyClass] {
        get { testProtocolList.withLock { $0 } }
        set { testProtocolList.withLock { $0 = newValue } }
    }
    private static let testProtocolList = Mutex<[AnyClass]>([])

    /// A URL session configuration with `testProtocols` in front.
    static func configuration(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        configuration.protocolClasses = testProtocols + (configuration.protocolClasses ?? [])
        return configuration
    }

    // MARK: - Requests

    /// Checks that a HoloRepository server answers at this address. The API has no health route,
    /// so this reads the API description FastAPI always serves and checks it has every route the
    /// app uses (the Windows app does the same).
    func checkConnection() async throws {
        var request = URLRequest(url: url("openapi.json"))
        request.timeoutInterval = 10
        let data: Data
        do {
            data = try await send(request)
        } catch let error as ServerError where (400..<500).contains(error.status ?? 0) {
            // Something answered, but not with the API description: another web server, or an address with a
            // path (copied from the server's /docs page, say). A server fault (5xx) keeps its own message.
            throw ServerError("That address answered, but it isn't a HoloRepository server. Use just the server's host and port, like \(Self.defaultAddress).")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let paths = object["paths"] as? [String: Any],
              Self.requiredRoutes.allSatisfy({ paths[$0] != nil }) else {
            throw ServerError("That address answered, but it isn't a HoloRepository server.")
        }
    }

    /// Streams a request body (see `UploadPackage`) to the server and starts a job.
    /// - Parameter progress: called with the fraction sent so far (0…1), on any thread.
    func startJob(_ package: UploadPackage, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        var request = URLRequest(url: url("new-job"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(package.boundary)", forHTTPHeaderField: "Content-Type")
        // The server reads the whole CT before it answers, which takes a while for a big scan. Giving up
        // sooner would leave the server making a job the app never hears of, so wait up to 30 minutes.
        request.timeoutInterval = 30 * 60
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await UploadSender(package, progress: progress).send(request)
        } catch let error as URLError {
            throw ServerError(describing: error, address: baseURL)
        }
        guard (200..<300).contains(http.statusCode) else { throw ServerError(status: http.statusCode, body: data) }
        return try decode(Job.self, from: data).id
    }

    func jobStatus(_ jobID: String) async throws -> JobStatus {
        var components = URLComponents(url: url("job-status"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "job_id", value: jobID)]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        return try decode(JobStatus.self, from: try await send(request))
    }

    func records() async throws -> [Record] {
        var request = URLRequest(url: url("records"))
        request.timeoutInterval = 20
        return try decode([Record].self, from: try await send(request))
    }

    /// Gives a finished job's record a name (`PATCH /records/{id}`), 1–100 characters.
    func renameRecord(_ id: String, to name: String) async throws {
        var request = URLRequest(url: url("records").appending(path: id))
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["name": name])
        request.timeoutInterval = 20
        _ = try await sendToRecordRoute(request, doing: "rename jobs")
    }

    /// Deletes a finished or failed job and all its files (`DELETE /records/{id}`). The server
    /// refuses (409) while the job waits or runs, or while one of its files is being downloaded.
    func deleteRecord(_ id: String) async throws {
        var request = URLRequest(url: url("records").appending(path: id))
        request.httpMethod = "DELETE"
        request.timeoutInterval = 20
        _ = try await sendToRecordRoute(request, doing: "delete jobs")
    }

    /// Where to download one of a finished job's files (`GET /files/{id}`).
    func fileURL(_ fileID: String) -> URL {
        url("files").appending(path: fileID)
    }

    /// Where each organ is in a finished job's 3D model (`GET /viewer/mesh-parts/{job}`), so single
    /// organs can be hidden in 3D. Older servers don't have it.
    func meshPartsURL(_ jobID: String) -> URL {
        url("viewer/mesh-parts").appending(path: jobID)
    }

    // MARK: - Helpers

    private func url(_ path: String) -> URL {
        baseURL.appending(path: path)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            throw ServerError(describing: error, address: baseURL)
        }
        guard let http = response as? HTTPURLResponse else { throw ServerError("The server sent an unexpected reply.") }
        guard (200..<300).contains(http.statusCode) else {
            throw ServerError(status: http.statusCode, body: data)
        }
        return data
    }

    /// Sends a request to `/records/{id}`. Servers from before renaming and deleting have no such
    /// route; FastAPI then answers "Not Found" or "Method Not Allowed", which says nothing useful.
    private func sendToRecordRoute(_ request: URLRequest, doing what: String) async throws -> Data {
        do {
            return try await send(request)
        } catch let error as ServerError where ["Not Found", "Method Not Allowed"].contains(error.message) {
            throw ServerError("This server can't \(what). It may be an older version of the server.", status: error.status)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw ServerError("The server's reply couldn't be read. It may be a different version of the server.")
        }
    }
}

// MARK: - API types (they mirror the server's models)

extension ServerClient {
    nonisolated struct Job: Decodable, Sendable {
        let id: String
    }

    nonisolated enum Status: String, Codable, Sendable {
        case inQueue = "in_queue"
        case inProgress = "in_progress"
        case done
        case error
    }

    nonisolated struct JobStatus: Decodable, Sendable {
        let status: Status
        /// A short reason, when `status` is `error`.
        let msg: String?
        /// How many jobs run before this one (the running one included); 0 while it runs.
        let queuePosition: Int?
        /// Estimated seconds until this job is done. Nil while the server is starting up.
        let etaSeconds: Int?

        enum CodingKeys: String, CodingKey {
            case status, msg
            case queuePosition = "queue_position"
            case etaSeconds = "eta_seconds"
        }
    }

    nonisolated struct Record: Decodable, Sendable {
        let id: String
        let files: [FileRecord]
        /// The name given with `PATCH /records/{id}`; nil until renamed (and on older servers).
        let name: String?

        /// Whether the job has a CT to show (a record without one has no results).
        var hasResults: Bool { files.contains { $0.fileType == "nifti" } }
    }

    nonisolated struct FileRecord: Codable, Sendable, Hashable {
        /// Use with `GET /files/{id}`.
        let id: String
        /// `nifti` (the CT), `nifti_segmented` (the label map), `label_table` (each label's name and
        /// volume, as JSON) or `mz3` (a mesh). Types the app doesn't know are ignored.
        let fileType: String
        /// `coloured` or `textured`, for meshes only.
        let meshStyle: String?

        enum CodingKeys: String, CodingKey {
            case id
            case fileType = "file_type"
            case meshStyle = "mesh_style"
        }
    }

    /// Optional extra models the server runs after the main one.
    nonisolated enum Addon: String, CaseIterable, Codable, Sendable, Identifiable {
        case kidney, liver, heartChambers = "heart_chambers", lungVessels = "lung_vessels",
             airwayWall = "airway_wall", neckVessels = "neck_vessels", larynx,
             coronaryArteries = "coronary_arteries", abdominalArteries = "abdominal_arteries",
             venousSinuses = "venous_sinuses", brainRegions = "brain_regions", headGlands = "head_glands"

        var id: String { rawValue }

        /// How the sheet lists the add-ons.
        enum Group: CaseIterable {
            case circulatory, structures

            var title: String {
                switch self {
                case .circulatory: "Blood vessels and heart"
                case .structures: "Other structures"
                }
            }
        }

        var group: Group {
            switch self {
            case .kidney, .airwayWall, .larynx, .brainRegions, .headGlands: .structures
            case .liver, .heartChambers, .lungVessels, .neckVessels, .coronaryArteries, .abdominalArteries,
                 .venousSinuses: .circulatory
            }
        }

        /// True if the server needs a TotalSegmentator licence to run it.
        var needsLicence: Bool {
            switch self {
            case .heartChambers, .coronaryArteries, .abdominalArteries, .venousSinuses, .brainRegions: true
            case .kidney, .liver, .lungVessels, .airwayWall, .neckVessels, .larynx, .headGlands: false
            }
        }

        var title: String {
            switch self {
            case .kidney: "Kidney cysts"
            case .liver: "Liver vessels"
            case .heartChambers: "Heart chambers and pulmonary artery"
            case .lungVessels: "Lung arteries and veins"
            case .airwayWall: "Airway wall"
            case .neckVessels: "Neck arteries and veins"
            case .larynx: "Larynx, hyoid and cartilages"
            case .coronaryArteries: "Coronary arteries"
            case .abdominalArteries: "Abdominal arteries"
            case .venousSinuses: "Brain venous sinuses"
            case .brainRegions: "Brain regions"
            case .headGlands: "Eyes, optic nerves, glands and cavities"
            }
        }

        var help: String {
            switch self {
            case .kidney: "Also find cysts in the kidneys. Skipped if the scan has no kidneys."
            case .liver: "Also find the blood vessels in the liver. Skipped if the scan has no liver."
            case .heartChambers: "Also find the heart's chambers and the pulmonary artery. Skipped if the scan has no heart."
            case .lungVessels: "Also find the lung arteries and veins. Skipped if the scan has no lung."
            case .airwayWall: "Also find the wall of the bronchi. Skipped if the scan has no lung."
            case .neckVessels: "Also find the internal carotid arteries and internal jugular veins. Skipped if the scan has no neck."
            case .larynx: "Also find the larynx, the hyoid and its cartilages, and parts of the skull. Skipped if the scan has no neck."
            case .coronaryArteries: "Also find the coronary arteries. Skipped if the scan has no heart."
            case .abdominalArteries: "Also find the celiac trunk, the superior mesenteric artery and the renal arteries. Skipped if the scan has no kidneys."
            case .venousSinuses: "Also find the venous sinuses of the brain. Skipped if the scan has no brain."
            case .brainRegions: "Also find 15 regions of the brain, such as the lobes, cerebellum and brainstem. Skipped if the scan has no brain."
            case .headGlands: "Also find the eyes, optic nerves, salivary glands, nasal cavities and palate. Skipped if the scan has no skull."
            }
        }
    }
}

// MARK: - Errors

/// The `code` values the server sends with an error. The app checks these, never the words of the message.
nonisolated enum ErrorCode {
    static let unreadableScan = "unreadable_scan"
    static let scanTooLarge = "scan_too_large"
    static let uploadTooLarge = "upload_too_large"
    static let jobNotFound = "job_not_found"
    static let recordNotFound = "record_not_found"
    static let fileNotFound = "file_not_found"
    static let jobNotFinished = "job_not_finished"
    static let fileInUse = "file_in_use"
}

/// A problem talking to the server, with a message to show the user.
nonisolated struct ServerError: LocalizedError, Sendable {
    let message: String
    /// The HTTP status, when the server answered with an error.
    var status: Int?
    /// What the server says went wrong, for the app to check (see `ErrorCode`). Nil when it sent none.
    var code: String?

    init(_ message: String, status: Int? = nil, code: String? = nil) {
        self.message = message
        self.status = status
        self.code = code
    }

    var errorDescription: String? { message }

    init(describing error: URLError, address: URL) {
        let place = address.absoluteString
        switch error.code {
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut, .networkConnectionLost:
            self.init("Can't reach the server at \(place). Check that it's running, and that the address in Settings is right.")
        case .notConnectedToInternet:
            self.init("This Mac isn't connected to a network, so the server at \(place) can't be reached.")
        case .appTransportSecurityRequiresSecureConnection:
            self.init("The app only sends scans over plain http to this Mac or the local network. Use an https address for the server at \(place).")
        case .cancelled:
            self.init("Cancelled.")
        default:
            self.init("Couldn't talk to the server at \(place): \(error.localizedDescription)")
        }
    }

    /// The server sends errors as `{"detail": "…", "code": "…"}`, or FastAPI's list of validation problems.
    init(status: Int, body: Data) {
        let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        if let detail = object?["detail"] as? String, !detail.isEmpty {
            self.init(detail, status: status, code: object?["code"] as? String)
        } else if let list = object?["detail"] as? [[String: Any]],
                  case let messages = list.compactMap({ $0["msg"] as? String }), !messages.isEmpty {
            self.init(messages.joined(separator: "; "), status: status)
        } else if status == 404 {
            self.init("The server couldn't find that. It may be a different version of the server.", status: status)
        } else {
            self.init("The server returned an error (\(status)).", status: status)
        }
    }
}
