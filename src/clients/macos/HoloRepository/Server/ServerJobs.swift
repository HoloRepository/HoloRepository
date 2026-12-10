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
    /// When each finished job without its list of files was last asked about.
    @ObservationIgnored private var lastResultsCheck: [UUID: ContinuousClock.Instant] = [:]

    /// The server's only model so far.
    static let model = "nv-segment-ct"
    static let modelTitle = "NV-Segment-CT"
    /// How often a waiting or running job's status is checked.
    static let pollInterval: Duration = .seconds(2)
    /// How often a finished job's list of files is asked for again, when it couldn't be fetched.
    static let resultsRetryInterval: Duration = .seconds(15)

    init(storeURL: URL? = nil) {
        // Still "HoloRepository2027": the folder from before the app was renamed, so saved lists carry over.
        let folder = URL.applicationSupportDirectory.appending(path: "HoloRepository2027", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.storeURL = storeURL ?? folder.appending(path: "server-jobs.json")
        UploadPackage.removeLeftovers()
        load()
        pollIfNeeded()
        refreshNames()
    }

    var hasActiveJobs: Bool { jobs.contains(where: \.isActive) }

    // MARK: - Sending a scan

    /// Sends a scan to the server and starts a job. The scan's files must stay readable until the
    /// upload ends (they are, while the scan is open or in Recent scans).
    func send(_ scan: Scan, to client: ServerClient, addons: [ServerClient.Addon]) {
        let job = ServerJob(id: UUID(), server: client.baseURL, scanName: scan.name, scanID: scan.id,
                            addons: addons, sentAt: .now, state: .uploading(progress: 0))
        jobs.insert(job, at: 0)
        let id = job.id
        let format = scan.format
        let files = scan.imageFiles
        let model = Self.model
        uploads[id] = Task {
            var package: UploadPackage?
            do {
                // Packaging runs off the main thread; stopping the upload stops it too.
                let packaging = Task.detached(priority: .userInitiated) {
                    try UploadPackage.make(format: format, files: files, model: model, addons: addons)
                }
                let made = try await withTaskCancellationHandler {
                    try await packaging.value
                } onCancel: {
                    packaging.cancel()
                }
                package = made
                try Task.checkCancellation()
                let serverID = try await client.startJob(made) { fraction in
                    Task { @MainActor in self.updateUploadProgress(id, fraction) }
                }
                update(id) {
                    $0.serverID = serverID
                    $0.state = .inQueue
                }
                save()
                pollIfNeeded()
            } catch {
                // A stopped upload reaches here as a URL error, not a CancellationError.
                if Task.isCancelled || error is CancellationError {
                    remove(id)
                } else {
                    update(id) { $0.state = .failed((error as? ServerError)?.message ?? error.localizedDescription) }
                    save()
                }
            }
            package?.delete()
            uploads[id] = nil
        }
    }

    /// Stops an upload that hasn't finished. A job the server has accepted can't be cancelled
    /// (the server has no way to), only removed from this list.
    func cancelUpload(_ job: ServerJob) {
        uploads[job.id]?.cancel()
    }

    /// Takes a job off the list. Its results stay on the server.
    func remove(_ job: ServerJob) {
        cancelUpload(job)
        remove(job.id)
    }

    /// Puts a job taken off the list back where it was (Undo), and checks on it again if it isn't done.
    func restore(_ job: ServerJob, at index: Int) {
        guard !jobs.contains(where: { $0.id == job.id }) else { return }
        jobs.insert(job, at: min(index, jobs.count))
        save()
        pollIfNeeded()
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
                guard let records = try? await ServerClient(baseURL: server).records() else { return }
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
                    if job.needsResults {
                        if let last = lastResultsCheck[job.id], now - last < Self.resultsRetryInterval { continue }
                        lastResultsCheck[job.id] = now
                    }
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
            if finished { await fetchResults(job.id, serverID: serverID, client: client) }
            if !(jobs.first { $0.id == job.id }?.needsChecking ?? false) {
                lastResultsCheck[job.id] = nil
                save()
            }
        } catch let error as ServerError where error.status == 404 {
            update(job.id) { $0.state = .failed("The server no longer has this job. Its data may have been cleared.") }
            save()
        } catch {
            // Keep trying: the server may be restarting, or the network back soon.
            let reason = (error as? ServerError)?.message ?? error.localizedDescription
            update(job.id) { $0.problem = reason }
        }
    }

    /// Finds the finished job's files. The record has the same id as the job.
    private func fetchResults(_ id: UUID, serverID: String, client: ServerClient) async {
        guard let records = try? await client.records(),
              let record = records.first(where: { $0.id == serverID }) else { return }
        update(id) {
            $0.resultFiles = record.files
            $0.name = record.name
        }
    }

    // MARK: - Helpers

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
        lastResultsCheck[id] = nil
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
