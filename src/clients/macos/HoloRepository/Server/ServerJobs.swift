import Foundation
import Observation

/// One scan sent to the server for segmentation.
nonisolated struct ServerJob: Identifiable, Codable, Sendable {
    enum State: Codable, Sendable, Equatable {
        /// Preparing the files and sending them. Not saved: an upload doesn't survive a restart.
        case uploading(progress: Double)
        case inQueue
        case inProgress
        case done
        case failed(String)
    }

    /// The app's own id, from the moment the user presses Send (before the server gives one).
    let id: UUID
    /// The server's job id, once the upload is accepted. Also the id of the job's results record.
    var serverID: String?
    /// The server the job was sent to (each job keeps its own, if the address changes later).
    let server: URL
    let scanName: String
    /// The name the job was given on the server (`PATCH /records/{id}`), if it was renamed there.
    var name: String?
    let scanID: Scan.ID
    /// The scan's content id (see `ScanContent`), so the job is still found for the scan after its files
    /// were moved, or it was removed from the list and opened again (it then has a new `scanID`).
    var scanContentID: String?
    let addons: [ServerClient.Addon]
    let sentAt: Date
    var state: State
    /// While waiting: how many jobs are ahead of this one.
    var jobsAhead: Int?
    /// While waiting or running: the server's estimate of seconds left.
    var secondsLeft: Int?
    /// The time `secondsLeft` was given, so the countdown can carry on between status checks.
    var estimateTime: Date?
    /// The finished job's files on the server (CT, label map, meshes), for showing the results.
    var resultFiles: [ServerClient.FileRecord] = []
    /// Set while the status can't be checked (for example the server is restarting), with the
    /// reason. The app keeps trying.
    var problem: String?

    var isActive: Bool {
        switch state {
        case .uploading, .inQueue, .inProgress: true
        case .done, .failed: false
        }
    }
}

extension ServerJob {
    /// Whether this job was sent for this scan. By what the files hold when both fingerprints are known
    /// (so a scan moved or opened again still finds it, and other files saved where it was don't); else by
    /// the scan's id in the list.
    func isFor(_ scan: Scan) -> Bool {
        if let mine = scanContentID, let theirs = scan.contentID, ScanContent.comparable(mine, theirs) { return mine == theirs }
        return scanID == scan.id
    }

    /// While uploading: the whole scan has reached the server, which is reading it before it answers. The
    /// upload can't be stopped then: the server would make the job anyway, without the app knowing.
    var isFullySent: Bool {
        if case .uploading(let progress) = state { progress >= 1 } else { false }
    }

    /// What the job is called in the app: its name on the server, or else the scan's name.
    var displayName: String { name ?? scanName }

    /// The CT as the server read it. The label map and models are on its grid.
    var ctFile: ServerClient.FileRecord? { resultFiles.first { $0.fileType == "nifti" } }
    /// One label id per voxel: which organ each voxel is.
    var labelsFile: ServerClient.FileRecord? { resultFiles.first { $0.fileType == "nifti_segmented" } }
    /// Each label's name, parent organ and volume in mL. Results from older servers don't have one.
    var labelTableFile: ServerClient.FileRecord? { resultFiles.first { $0.fileType == "label_table" } }

    /// The 3D model of the organs in a style, if the server made one.
    func meshFile(_ style: MeshStyle) -> ServerClient.FileRecord? {
        resultFiles.first { $0.fileType == "mz3" && $0.meshStyle == style.rawValue }
    }

    /// The model the app shows: the textured one, or the coloured one for results from before the
    /// server made textured models. Nil when the server made no model.
    var shownMesh: (file: ServerClient.FileRecord, style: MeshStyle)? {
        for style in [MeshStyle.textured, .coloured] {
            if let file = meshFile(style) { return (file, style) }
        }
        return nil
    }

    /// Finished or failed jobs the server knows about; it can rename (finished only) and delete these.
    var isOnServer: Bool { serverID != nil && !isActive }

    /// True when the job finished and its files are known, so its results can be shown.
    var hasResults: Bool { state == .done && ctFile != nil }

    /// True when the job finished but its list of files couldn't be fetched yet (the server was
    /// busy or out of reach), so the app keeps asking.
    var needsResults: Bool { state == .done && resultFiles.isEmpty && serverID != nil }

    /// Waiting, running, or finished without its list of files: the server still has to be asked.
    var needsChecking: Bool { serverID != nil && (isActive || needsResults) }
}

/// How the server's 3D model of the organs is drawn. Raw values are the server's `mesh_style`.
nonisolated enum MeshStyle: String, Sendable {
    /// Each organ with the look of its tissue. The app always shows this one when the server made it.
    case textured
    /// One plain colour per tissue. Only for results from servers that didn't make textured models.
    case coloured
}

/// Scans sent to the server and what became of them. The list is saved, so jobs that finish while
/// the app is closed are still found:
///
///     ~/Library/Containers/uk.ac.ucl.holorepository2027.macos/Data/
///         Library/Application Support/HoloRepository2027/server-jobs.json
///
/// It holds only job ids, scan and job names and states, never any image data.
@Observable
final class ServerJobs {
    private(set) var jobs: [ServerJob] = []

    @ObservationIgnored private let storeURL: URL
    @ObservationIgnored private var uploads: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var poller: Task<Void, Never>?
    /// Jobs whose status is being checked right now (a check is never started twice).
    @ObservationIgnored private var checking: Set<UUID> = []
    /// When each job may be asked about next. Jobs whose server doesn't answer are asked less and less often.
    @ObservationIgnored private var nextCheck: [UUID: ContinuousClock.Instant] = [:]
    /// How many times in a row each job's server didn't answer.
    @ObservationIgnored private var failedChecks: [UUID: Int] = [:]
    /// Each server's list of finished jobs, as last fetched (or being fetched), so checks close together
    /// share one request: the list holds every job on the server.
    @ObservationIgnored private var recordsCache: [URL: (time: ContinuousClock.Instant, list: Task<[ServerClient.Record], Error>)] = [:]

    /// The app's list, for asking before quitting while scans are being sent.
    @MainActor static weak var current: ServerJobs?

    /// The server's only model so far.
    static let model = "nv-segment-ct"
    static let modelTitle = "NV-Segment-CT"
    /// How often a waiting or running job's status is checked.
    static let pollInterval: Duration = .seconds(2)
    /// How often a finished job's list of files is asked for again, when it couldn't be fetched.
    static let resultsRetryInterval: Duration = .seconds(15)
    /// The longest wait between checks on a job whose server doesn't answer.
    static let longestRetryInterval: Duration = .seconds(60)

    init(storeURL: URL? = nil) {
        // Still "HoloRepository2027": the folder from before the app was renamed, so saved lists carry over.
        let folder = URL.applicationSupportDirectory.appending(path: "HoloRepository2027", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.storeURL = storeURL ?? folder.appending(path: "server-jobs.json")
        UploadPackage.removeLeftovers()
        load()
        Self.current = self
        pollIfNeeded()
        refreshNames()
    }

    var hasActiveJobs: Bool { jobs.contains(where: \.isActive) }

    /// Scans being sent right now (quitting would stop them, and may leave a job on the server the app never hears of).
    var uploadsInProgress: Int { jobs.filter { if case .uploading = $0.state { true } else { false } }.count }

    // MARK: - Sending a scan

    /// Sends a scan to the server and starts a job. The scan's files must stay readable until the
    /// upload ends (they are, while the scan is open or listed).
    func send(_ scan: Scan, to client: ServerClient, addons: [ServerClient.Addon]) {
        let job = ServerJob(id: UUID(), server: client.baseURL, scanName: scan.name, scanID: scan.id,
                            scanContentID: scan.contentID, addons: addons, sentAt: .now, state: .uploading(progress: 0))
        jobs.insert(job, at: 0)
        let id = job.id
        let format = scan.format
        let files = scan.imageFiles
        let model = Self.model
        uploads[id] = Task {
            do {
                // Only the files' sizes are read here; the body is streamed from the files as it is sent.
                let package = try await Task.detached(priority: .userInitiated) {
                    try UploadPackage.make(format: format, files: files, model: model, addons: addons)
                }.value
                try Task.checkCancellation()
                let serverID = try await client.startJob(package) { fraction in
                    Task { @MainActor in self.updateUploadProgress(id, fraction) }
                }
                update(id) {
                    $0.serverID = serverID
                    $0.state = .inQueue
                }
                save()
                pollIfNeeded()
            } catch {
                let fullySent = jobs.first { $0.id == id }?.isFullySent ?? false
                // A stopped upload reaches here as a URL error, not a CancellationError.
                if (Task.isCancelled || error is CancellationError) && !fullySent {
                    remove(id)
                } else {
                    var reason = (error as? ServerError)?.message ?? error.localizedDescription
                    if fullySent {
                        // The server had the whole scan: it may have made the job before the reply was lost.
                        reason = "The scan was sent, but the server's reply didn't arrive (\(reason)) The server may still be segmenting it, so check its job list before sending it again."
                    }
                    update(id) { $0.state = .failed(reason) }
                    save()
                }
            }
            uploads[id] = nil
        }
    }

    /// Stops an upload that hasn't finished. Returns false once the whole scan has been sent: the server
    /// is then making the job, and stopping would only leave it there without the app knowing. A job the
    /// server has accepted can't be stopped (the server has no way to), only deleted once it's done.
    @discardableResult
    func cancelUpload(_ job: ServerJob) -> Bool {
        guard let current = jobs.first(where: { $0.id == job.id }), !current.isFullySent else { return false }
        uploads[job.id]?.cancel()
        return true
    }

    /// Gives jobs sent before scans had a content id the id of their scan, while the app still lists it.
    func fillContentIDs(from scans: [Scan]) {
        var changed = false
        for index in jobs.indices where jobs[index].scanContentID == nil {
            guard let content = scans.first(where: { $0.id == jobs[index].scanID })?.contentID else { continue }
            jobs[index].scanContentID = content
            changed = true
        }
        if changed { save() }
    }

    /// Takes a job off the list without asking the server: for one the server never got, no longer has, or
    /// can't be reached to delete (it keeps it, and keeps working on it if it was).
    func remove(_ job: ServerJob) {
        uploads[job.id]?.cancel()
        remove(job.id)
    }

    /// Whether the server still has a finished job, asked again now (it may have been deleted from
    /// another computer). Nil when the server can't be reached. Picks up its latest name and files.
    func stillOnServer(_ job: ServerJob) async -> Bool? {
        guard let serverID = job.serverID,
              let records = try? await records(on: job.server, maxAge: .zero) else { return nil } // must be current
        guard let record = records.first(where: { $0.id == serverID }) else { return false }
        update(job.id) {
            $0.resultFiles = record.files
            $0.name = record.name
        }
        save()
        return true
    }

    // MARK: - Renaming and deleting on the server

    /// The longest name the server takes.
    static let maxNameLength = 100

    /// Renames a finished job on the server, so it has this name everywhere it is shown. Surrounding
    /// spaces are dropped; an empty name is refused.
    func rename(_ job: ServerJob, to newName: String) async throws {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ServerError("Type a name for the job.") }
        guard name.count <= Self.maxNameLength else {
            throw ServerError("The name is too long. Use at most \(Self.maxNameLength) characters.")
        }
        guard let serverID = job.serverID, job.state == .done else {
            throw ServerError("Only finished jobs can be renamed.")
        }
        try await ServerClient(baseURL: job.server).renameRecord(serverID, to: name)
        update(job.id) { $0.name = name }
        save()
    }

    /// Deletes a finished or failed job and all its files from the server, then takes it off the list.
    func deleteFromServer(_ job: ServerJob) async throws {
        guard let serverID = job.serverID, !job.isActive else {
            throw ServerError("A job can't be deleted while it is waiting or running.")
        }
        do {
            try await ServerClient(baseURL: job.server).deleteRecord(serverID)
        } catch let error as ServerError where error.status == 404 && error.message.hasPrefix("No record") {
            // Already gone from the server (deleted from another computer, say): just drop it here.
        }
        remove(job.id)
    }

    /// Picks up names given to finished jobs on the server since the app last looked (from another
    /// computer, or the server's web page). Asks each server once; one that doesn't answer is skipped.
    func refreshNames() {
        let servers = Set(jobs.filter { $0.state == .done && $0.serverID != nil }.map(\.server))
        for server in servers {
            Task {
                guard let records = try? await records(on: server, maxAge: .seconds(5)) else { return }
                let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                var changed = false
                for job in jobs where job.server == server && job.state == .done {
                    guard let serverID = job.serverID, let record = byID[serverID] else { continue }
                    if job.name != record.name || job.resultFiles != record.files {
                        update(job.id) {
                            $0.name = record.name
                            $0.resultFiles = record.files
                        }
                        changed = true
                    }
                }
                if changed { save() }
            }
        }
    }

    // MARK: - Following jobs

    /// Checks waiting and running jobs every few seconds until none are left. Finished jobs whose
    /// list of files couldn't be fetched are asked about again, less often.
    ///
    /// Each job is checked on its own: a server that doesn't answer (switched off, or out of
    /// reach) takes a while to time out, and must not hold up jobs on other servers.
    private func pollIfNeeded() {
        guard poller == nil, jobs.contains(where: \.needsChecking) else { return }
        poller = Task {
            while !Task.isCancelled {
                let waiting = jobs.filter(\.needsChecking)
                if waiting.isEmpty { break }
                let now = ContinuousClock.now
                for job in waiting where !checking.contains(job.id) {
                    if let next = nextCheck[job.id], now < next { continue }
                    if job.needsResults { nextCheck[job.id] = now + Self.resultsRetryInterval }
                    checking.insert(job.id)
                    Task {
                        await refresh(job)
                        checking.remove(job.id)
                    }
                }
                try? await Task.sleep(for: Self.pollInterval)
            }
            poller = nil
        }
    }

    private func refresh(_ job: ServerJob) async {
        guard let serverID = job.serverID else { return }
        let client = ServerClient(baseURL: job.server)
        do {
            let status = try await client.jobStatus(serverID)
            var finished = false
            update(job.id) {
                $0.problem = nil
                $0.jobsAhead = status.queuePosition
                $0.secondsLeft = status.etaSeconds
                $0.estimateTime = status.etaSeconds == nil ? nil : .now
                switch status.status {
                case .inQueue: $0.state = .inQueue
                case .inProgress: $0.state = .inProgress
                case .done:
                    $0.state = .done
                    finished = true
                case .error: $0.state = .failed(status.msg ?? "The server couldn't segment this scan.")
                }
            }
            failedChecks[job.id] = nil
            if jobs.first(where: { $0.id == job.id })?.isActive == true { nextCheck[job.id] = nil } // answered: back to every 2 s
            if finished { await fetchResults(job.id, serverID: serverID, client: client) }
            if !(jobs.first { $0.id == job.id }?.needsChecking ?? false) {
                nextCheck[job.id] = nil
                save()
            }
        } catch let error as ServerError where error.status == 404 && error.message.hasPrefix("No job") {
            // The server itself says it has no such job. (Any other "not found" may come from something
            // else answering at that address while the server is down, so it is only a passing problem.)
            update(job.id) { $0.state = .failed("The server no longer has this job. Its data may have been cleared.") }
            save()
        } catch {
            // Keep trying, less and less often: the server may be restarting, or the network back soon.
            let reason = (error as? ServerError)?.message ?? error.localizedDescription
            update(job.id) { $0.problem = reason }
            let failures = (failedChecks[job.id] ?? 0) + 1
            failedChecks[job.id] = failures
            let wait = min(Self.pollInterval * (1 << min(failures, 5)), Self.longestRetryInterval)
            nextCheck[job.id] = ContinuousClock.now + wait
        }
    }

    /// Finds the finished job's files. The record has the same id as the job.
    private func fetchResults(_ id: UUID, serverID: String, client: ServerClient) async {
        guard let records = try? await records(on: client.baseURL, maxAge: .seconds(5)),
              let record = records.first(where: { $0.id == serverID }) else { return }
        update(id) {
            $0.resultFiles = record.files
            $0.name = record.name
        }
    }

    // MARK: - Helpers

    /// A server's list of finished jobs (`GET /records`), fetched again only when the last one is older than
    /// `maxAge`. Asks made while a fetch is running share it. The server has no way to ask about one job, and
    /// its list grows with every job anyone sends, so it is asked for as rarely as possible.
    private func records(on server: URL, maxAge: Duration) async throws -> [ServerClient.Record] {
        let now = ContinuousClock.now
        if let cached = recordsCache[server], now - cached.time < maxAge {
            return try await cached.list.value
        }
        let list = Task { try await ServerClient(baseURL: server).records() }
        recordsCache[server] = (now, list)
        do {
            return try await list.value
        } catch {
            if recordsCache[server]?.time == now { recordsCache[server] = nil } // don't keep a failure
            throw error
        }
    }

    private func updateUploadProgress(_ id: UUID, _ fraction: Double) {
        // A late progress report must not undo the upload having finished.
        guard case .uploading = jobs.first(where: { $0.id == id })?.state else { return }
        update(id) { $0.state = .uploading(progress: fraction) }
    }

    private func update(_ id: UUID, _ change: (inout ServerJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    private func remove(_ id: UUID) {
        jobs.removeAll { $0.id == id }
        nextCheck[id] = nil
        failedChecks[id] = nil
        save()
    }

    // MARK: - Saving the list

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: storeURL),
              let saved = try? decoder.decode([ServerJob].self, from: data) else { return }
        jobs = saved.map { job in
            var job = job
            // An upload that was running when the app quit never reached the server.
            if case .uploading = job.state { job.state = .failed("The app was closed before the scan was sent.") }
            job.problem = nil
            return job
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        // Uploads still running aren't saved; the server doesn't know them yet.
        let kept = jobs.filter { if case .uploading = $0.state { false } else { true } }
        try? encoder.encode(kept).write(to: storeURL, options: .atomic)
    }
}
