import Foundation
import Observation

/// One scan sent to the server for segmentation.
nonisolated struct ServerJob: Identifiable, Codable, Sendable, Equatable {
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
    var scanName: String
    /// The name the job was given on the server (`PATCH /records/{id}`), if it was renamed there.
    var name: String?
    /// A nickname the user gave the scan that the server doesn't have yet. Sent once the job is done; nil
    /// when there is nothing to send. Saved, so it is still sent if the app is closed meanwhile.
    var nameToSend: String?
    /// True for a job listed from Browse Server: it was sent from another computer, so `sentAt` is only when it was listed.
    /// Optional so lists saved before this existed still load.
    var addedFromServer: Bool?
    /// True for a failed upload whose whole scan reached the server before the reply was lost: the server may
    /// have made the job anyway. Optional so lists saved before this existed still load.
    var replyLost: Bool?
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
    /// The seconds left at `now`, counted down from the server's last estimate; nil without one.
    func secondsLeft(at now: Date) -> Double? {
        guard let secondsLeft, let estimateTime else { return nil }
        return Double(secondsLeft) - now.timeIntervalSince(estimateTime)
    }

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

    /// What the job is called in the app: a name waiting to be sent to the server, else its name there, else the
    /// scan's name. A name given while the server can't be asked is shown at once, everywhere.
    var displayName: String { nameToSend ?? name ?? scanName }

    /// The add-ons asked for, one after another. Some titles hold commas, so they are split with semicolons, and
    /// the ones the server skips without a licence are marked *.
    var addonList: String {
        addons.map { $0.needsLicence ? "\($0.title) *" : $0.title }.joined(separator: "; ")
    }

    /// The CT as the server read it. The label map and models are on its grid.
    var ctFile: ServerClient.FileRecord? { resultFiles.first { $0.fileType == "nifti" } }
    /// One label id per voxel: which organ each voxel is.
    var labelsFile: ServerClient.FileRecord? { resultFiles.first { $0.fileType == "nifti_segmented" } }
    /// Each label's name, parent organ and volume in mL. Results from older servers don't have one.
    var labelTableFile: ServerClient.FileRecord? { resultFiles.first { $0.fileType == "label_table" } }

    /// Where each organ is in the textured 3D model, so single organs can be hidden or faded in 3D.
    /// Results meshed before the server wrote it don't have one.
    var meshPartsFile: ServerClient.FileRecord? { resultFiles.first { $0.fileType == "mesh_parts" } }

    /// The 3D model the app shows: the textured one. Nil when the server made none (a result that only
    /// lists a coloured model has none the app can show).
    var shownMesh: ServerClient.FileRecord? {
        resultFiles.first { $0.fileType == "mz3" && $0.meshStyle == "textured" }
    }

    /// Finished or failed jobs the server knows about; it can rename (finished only) and delete these.
    var isOnServer: Bool { serverID != nil && !isActive }

    /// True when the job finished and its files are known, so its results can be shown.
    var hasResults: Bool { state == .done && ctFile != nil }

    /// True when the job finished but its list of files couldn't be fetched yet (the server was
    /// busy or out of reach), so the app keeps asking.
    var needsResults: Bool { state == .done && resultFiles.isEmpty && serverID != nil }

    /// Waiting, running, finished without its list of files, or finished with a nickname to send: the server
    /// still has to be asked.
    var needsChecking: Bool { serverID != nil && (isActive || needsResults || (state == .done && nameToSend != nil)) }
}

/// A finished job this Mac sent that the user took off the list with Remove from List. It is noted, so opening the
/// job again from Browse Server makes it this Mac's job again, with its scan and name, rather than one sent from
/// another computer. Kept on this Mac only (`removed-jobs.json`, beside the list); never sent anywhere.
nonisolated struct RemovedJob: Codable, Sendable {
    let serverID: String
    let server: URL
    let scanID: Scan.ID
    let scanContentID: String?
    let scanName: String
    let name: String?
    let nameToSend: String?
    let addons: [ServerClient.Addon]
    let sentAt: Date

    init(_ job: ServerJob, serverID: String) {
        self.serverID = serverID
        server = job.server
        scanID = job.scanID
        scanContentID = job.scanContentID
        scanName = job.scanName
        name = job.name
        nameToSend = job.nameToSend
        addons = job.addons
        sentAt = job.sentAt
    }

    func isFor(_ serverID: String, on server: URL) -> Bool {
        self.serverID == serverID && ServerClient.sameServer(self.server, server)
    }
}

/// Scans sent to the server and what became of them. The list is saved, so jobs that finish while
/// the app is closed are still found. It is `server-jobs.json`, in the app's folder for saved lists
/// (see `SavedLists`). It holds only job ids, scan and job names and states, never any image data.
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

    /// Called with the scan's id when sending a scan ends (sent, failed or stopped), so its files can be closed.
    @ObservationIgnored var uploadEnded: ((Scan.ID) -> Void)?
    /// Called when this Mac renamed a job on the server (server, job id, new name) or deleted it (name nil),
    /// so Browse Server's list keeps up without asking the server again.
    @ObservationIgnored var recordChanged: ((_ server: URL, _ serverID: String, _ name: String?) -> Void)?
    /// Called when the server says it no longer has a finished job, once it has been taken off the list, so the
    /// user can be told.
    @ObservationIgnored var jobGone: ((ServerJob) -> Void)?
    /// How many renames by the user are on their way for each job: a waiting nickname isn't sent for it meanwhile.
    @ObservationIgnored private var renaming: [UUID: Int] = [:]
    /// The nickname each job was waiting to send when its renames began, to keep if they all fail.
    @ObservationIgnored private var nicknameBeforeRenames: [UUID: String?] = [:]
    /// Counts each job's renames, and the newest name asked for, so an older rename that answers after a newer
    /// one was asked for never decides the name. `newest` is nil once that newest rename has failed.
    @ObservationIgnored private var renames: [UUID: (count: Int, newest: String?)] = [:]

    /// The app's list, for asking before quitting while scans are being sent.
    @MainActor static weak var current: ServerJobs?

    /// The server's only model so far.
    static let model = "nv-segment-ct"
    static let modelTitle = "NV-Segment-CT"
    // The tests shorten these three, so they don't wait as long as the app does.
    /// How often a waiting or running job's status is checked.
    static var pollInterval: Duration = .seconds(2)
    /// How often a finished job's list of files is asked for again, when it couldn't be fetched.
    static var resultsRetryInterval: Duration = .seconds(15)
    /// The longest wait between checks on a job whose server doesn't answer.
    static var longestRetryInterval: Duration = .seconds(60)

    /// How far, in seconds, the server's estimate may be from the countdown before it replaces it.
    static let estimateTolerance: Double = 30

    init(storeURL: URL? = nil) {
        self.storeURL = storeURL ?? SavedLists.folder.appending(path: "server-jobs.json")
        removedURL = self.storeURL.deletingLastPathComponent().appending(path: "removed-jobs.json")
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

    /// Sends a scan to the server and starts a job. The scan's files must be open for reading (`RecentScans.reresolve`)
    /// and stay so until the upload ends: `uploadEnded` is called then, so they can be closed.
    func send(_ scan: Scan, to client: ServerClient, addons: [ServerClient.Addon]) {
        var job = ServerJob(id: UUID(), server: client.baseURL, scanName: scan.name, scanID: scan.id,
                            scanContentID: scan.contentID, addons: addons, sentAt: .now, state: .uploading(progress: 0))
        if scan.nameChosen { job.nameToSend = scan.name }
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
                    if let code = (error as? ServerError)?.code, [ErrorCode.scanTooLarge, ErrorCode.uploadTooLarge].contains(code) {
                        reason = "The scan is too large for this server. \(reason)"
                    }
                    // An answer from the server (it refused the scan, say) means it made no job: its reason is the truth.
                    let lost = fullySent && (error as? ServerError)?.status == nil
                    if lost {
                        // The server had the whole scan: it may have made the job before the reply was lost.
                        reason = "The scan was sent, but the server's reply didn't arrive (\(reason)) The server may still be segmenting it, so check its job list before sending it again."
                    }
                    update(id) {
                        $0.state = .failed(reason)
                        $0.nameToSend = nil // no job on the server to give it to
                        if lost { $0.replyLost = true }
                    }
                    save()
                }
            }
            uploads[id] = nil
            uploadEnded?(scan.id)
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

    /// Renames a job that hasn't finished. One being sent, waiting or running takes the name now and sends it to
    /// the server when it is done (as a nickname is). A failed one has no record on the server, so it is renamed
    /// only in the app. Finished jobs are renamed on the server (`rename`).
    func renameUnfinished(_ job: ServerJob, to newName: String) throws {
        let name = try Self.checkedName(newName)
        guard let current = jobs.first(where: { $0.id == job.id }), current.state != .done else {
            throw ServerError("A finished job is renamed on the server.")
        }
        update(job.id) {
            $0.scanName = name
            $0.name = nil
            $0.nameToSend = $0.isActive ? name : nil
        }
        save()
        pollIfNeeded()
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

    /// Takes a job off the list when the user chooses Remove from List. A finished job this Mac sent is noted
    /// (`RemovedJob`), so Browse Server brings it back as this Mac's.
    func removeFromList(_ job: ServerJob) {
        if let current = jobs.first(where: { $0.id == job.id }), current.state == .done, current.addedFromServer != true,
           let serverID = current.serverID {
            removed.removeAll { $0.isFor(serverID, on: current.server) }
            removed.append(RemovedJob(current, serverID: serverID))
            saveRemoved()
        }
        remove(job)
    }

    /// Takes off the list a job the server says it no longer has (deleted from another computer, say), and out
    /// of Browse Server's list.
    func removeGone(_ job: ServerJob) {
        remove(job)
        guard let serverID = job.serverID else { return }
        forgetRemoved(serverID, on: job.server)
        recordChanged?(job.server, serverID, nil)
    }

    /// Whether the server still has a finished job, asked again now (it may have been deleted from
    /// another computer). Nil when the server can't be reached. Picks up its latest name and files.
    func stillOnServer(_ job: ServerJob) async -> Bool? {
        guard let serverID = job.serverID,
              let records = try? await records(on: job.server, maxAge: .zero) else { return nil } // must be current
        guard let record = records.first(where: { $0.id == serverID }) else { return false }
        update(job.id) {
            $0.resultFiles = record.files
            $0.name = record.name ?? $0.name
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
        let name = try Self.checkedName(newName)
        guard let serverID = job.serverID, job.state == .done else {
            throw ServerError("Only finished jobs can be renamed.")
        }
        // The user's name wins over a nickname still waiting. It is saved as the name to send before the server
        // is asked, so if the app quits before the answer, the name is still sent next time, as a nickname would be.
        // Several renames close together count as one: the nickname kept is the one from before the first.
        if renaming[job.id] == nil { nicknameBeforeRenames[job.id] = jobs.first { $0.id == job.id }?.nameToSend }
        let waiting = nicknameBeforeRenames[job.id] ?? nil
        update(job.id) { $0.nameToSend = name }
        save()
        renaming[job.id, default: 0] += 1
        defer { renameEnded(job.id) }
        let mine = (renames[job.id]?.count ?? 0) + 1
        renames[job.id] = (mine, name)
        do {
            try await ServerClient(baseURL: job.server).renameRecord(serverID, to: name)
        } catch {
            // Not renamed: the nickname, if one was waiting, is still to be sent.
            update(job.id) { if $0.nameToSend == name { $0.nameToSend = waiting } }
            save()
            pollIfNeeded()
            // A newer name was asked for meanwhile: what became of that one is what counts.
            if renames[job.id]?.count != mine { throw CancellationError() }
            renames[job.id]?.newest = nil // an older rename still on its way may decide the name after all
            if let error = error as? ServerError, error.status == 404, error.code == ErrorCode.recordNotFound {
                throw ServerError(Self.goneMessage, status: 404, code: ErrorCode.recordNotFound)
            }
            throw error
        }
        recordsCache[job.server] = nil // a list fetched before doesn't have the name
        if let newer = renames[job.id], newer.count != mine, let newest = newer.newest {
            // A newer name was asked for meanwhile, and the server may have taken this one after it: the newest is
            // sent again (once no rename is on its way), so it is the one the server keeps.
            update(job.id) { $0.nameToSend = newest }
            save()
            pollIfNeeded()
            throw CancellationError()
        }
        update(job.id) {
            $0.name = name
            $0.scanName = name // one name everywhere: the scan it was sent for has it too
            // The nickname from before is replaced too (a newer rename that failed may have put it back).
            if $0.nameToSend == name || $0.nameToSend == waiting { $0.nameToSend = nil }
        }
        save()
        recordChanged?(job.server, serverID, name)
    }

    /// One rename of a job has had its answer.
    private func renameEnded(_ id: UUID) {
        let left = (renaming[id] ?? 1) - 1
        renaming[id] = left > 0 ? left : nil
        if left <= 0 { nicknameBeforeRenames[id] = nil }
    }

    /// Gives a finished job a name to send to its server at its next check (as a nickname is), for a server that
    /// couldn't be asked now: it didn't answer, or it isn't the one in Settings.
    func renameLater(_ job: ServerJob, to name: String) {
        guard jobs.contains(where: { $0.id == job.id && $0.state == .done && $0.serverID != nil }) else { return }
        update(job.id) {
            $0.nameToSend = name
            $0.scanName = name // the scan already has it
        }
        save()
        pollIfNeeded()
    }

    /// A name without its surrounding spaces, or an error if it is empty or longer than the server takes.
    private static func checkedName(_ newName: String) throws -> String {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ServerError("Type a name for the job.") }
        guard fitsOnServer(name) else {
            throw ServerError("The name is too long. Use at most \(maxNameLength) characters.")
        }
        return name
    }

    /// Shown when a job listed from Browse Server is to be deleted from the server.
    static let notYoursMessage = "This job was sent from another computer, so it can't be deleted from here. It can only be removed from this Mac's list."

    /// Shown when the server says it has no record of a finished job.
    static let goneMessage = "The server no longer has this job. It may have been deleted from another computer."

    /// Whether the server takes this name: at most `maxNameLength` characters, counted as the server counts
    /// them (Unicode code points, so an emoji flag is two).
    static func fitsOnServer(_ name: String) -> Bool {
        name.unicodeScalars.count <= maxNameLength
    }

    /// Lists a finished job from the server's list (Browse Server), so it can be shown like any other. Returns
    /// the job already listed for that server's job, if there is one: it is never listed twice.
    /// Nil for a job with no CT file: there is nothing to show, and it would only be asked about again and again.
    /// Nil too for one the saved list has from a newer version of the app (`hasUnreadableCopy`).
    @discardableResult
    func add(_ record: ServerClient.Record, on server: URL) -> ServerJob? {
        if let existing = jobs.first(where: { $0.serverID == record.id && ServerClient.sameServer($0.server, server) }) {
            // This Mac's copy may not have caught up yet (still waiting, or its files not fetched): the server's
            // list shows the job is done, so it can be shown now.
            guard !existing.hasResults, record.hasResults else { return existing }
            update(existing.id) {
                $0.state = .done
                $0.resultFiles = record.files
                $0.name = record.name ?? $0.name
                $0.problem = nil
                $0.jobsAhead = nil
                $0.secondsLeft = nil
                $0.estimateTime = nil
            }
            save()
            pollIfNeeded() // a nickname still waiting is sent
            return jobs.first { $0.id == existing.id }
        }
        guard record.hasResults, !hasUnreadableCopy(of: record.id, on: server) else { return nil }
        if let note = removed.first(where: { $0.isFor(record.id, on: server) }) {
            // This Mac sent it, and the user only took it off the list: it is this Mac's job again.
            var job = ServerJob(id: UUID(), serverID: record.id, server: note.server, scanName: note.scanName,
                                scanID: note.scanID, scanContentID: note.scanContentID, addons: note.addons,
                                sentAt: note.sentAt, state: .done, resultFiles: record.files)
            job.name = record.name ?? note.name
            job.nameToSend = note.nameToSend == job.name ? nil : note.nameToSend
            jobs.insert(job, at: 0)
            forgetRemoved(record.id, on: server)
            save()
            pollIfNeeded() // a name still waiting is sent
            return job
        }
        var job = ServerJob(id: UUID(), serverID: record.id, server: server, scanName: record.name ?? "Job \(record.id.prefix(8))",
                            scanID: UUID(), addons: [], sentAt: .now, state: .done, resultFiles: record.files)
        job.name = record.name
        job.addedFromServer = true
        jobs.insert(job, at: 0)
        save()
        return job
    }

    /// Deletes a finished or failed job and all its files from the server, then takes it off the list.
    /// Never one listed from Browse Server: it was sent from another computer, and isn't this Mac's to delete.
    func deleteFromServer(_ job: ServerJob) async throws {
        guard job.addedFromServer != true else { throw ServerError(Self.notYoursMessage) }
        guard let serverID = job.serverID, !job.isActive else {
            throw ServerError("A job can't be deleted while it is waiting or running.")
        }
        do {
            try await ServerClient(baseURL: job.server).deleteRecord(serverID)
        } catch let error as ServerError where error.status == 404 && error.code == ErrorCode.recordNotFound {
            // Already gone from the server (deleted from another computer, say): just drop it here.
        }
        remove(job.id)
        forgetRemoved(serverID, on: job.server)
        recordChanged?(job.server, serverID, nil)
    }

    /// Picks up names given to finished jobs on the server since the app last looked (from another
    /// computer, or the server's web page). Asks each server once; one that doesn't answer is skipped.
    func refreshNames() {
        let servers = Set(jobs.filter { $0.state == .done && $0.serverID != nil }.map(\.server))
        for server in servers {
            Task {
                let namesBefore = Dictionary(jobs.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
                guard let records = try? await records(on: server, maxAge: .seconds(5)) else { return }
                let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                // A job renamed while the list was on its way keeps its new name.
                var changed = false
                for job in jobs where job.server == server && job.state == .done {
                    guard let serverID = job.serverID, let record = byID[serverID] else { continue }
                    // A server without a name never wipes the one the job has (a nickname just sent, or waiting).
                    let renamedMeanwhile = namesBefore[job.id] != job.name
                    let name = renamedMeanwhile ? job.name : record.name ?? job.name
                    if job.name != name || job.resultFiles != record.files {
                        update(job.id) {
                            $0.name = name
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
                // Already shown as done with its results (listed from Browse Server while this check was on its
                // way): an older answer never moves it back.
                if $0.hasResults && (status.status == .inQueue || status.status == .inProgress) { return }
                $0.jobsAhead = status.queuePosition
                // The countdown carries on between checks. A new estimate only replaces it when it is well off, so
                // a check that changes nothing shown leaves the list alone (a change redraws the sidebar, which
                // drops a drag there).
                if let seconds = status.etaSeconds {
                    let now = Date.now
                    if $0.secondsLeft(at: now).map({ abs($0 - Double(seconds)) >= Self.estimateTolerance }) ?? true {
                        $0.secondsLeft = seconds
                        $0.estimateTime = now
                    }
                } else {
                    $0.secondsLeft = nil
                    $0.estimateTime = nil
                }
                switch status.status {
                case .inQueue: $0.state = .inQueue
                case .inProgress: $0.state = .inProgress
                case .done:
                    $0.state = .done
                    finished = true
                case .error:
                    $0.state = .failed(status.msg ?? "The server couldn't segment this scan.")
                    $0.nameToSend = nil
                }
            }
            failedChecks[job.id] = nil
            if jobs.first(where: { $0.id == job.id })?.isActive == true { nextCheck[job.id] = nil } // answered: back to every 2 s
            if finished { await fetchResults(job.id, serverID: serverID, client: client) }
            if let now = jobs.first(where: { $0.id == job.id }), now.state == .done, now.nameToSend != nil {
                // A job finished earlier keeps its list of files; one just finished gets it above.
                await sendNickname(job.id, client: client)
            }
            if !(jobs.first { $0.id == job.id }?.needsChecking ?? false) {
                nextCheck[job.id] = nil
                save()
            }
        } catch let error as ServerError where error.status == 404 && error.code == ErrorCode.jobNotFound {
            // The server itself says it has no such job. (Any other "not found" may come from something
            // else answering at that address while the server is down, so it is only a passing problem.)
            if let done = jobs.first(where: { $0.id == job.id }), done.state == .done {
                // A finished one was deleted there (from another computer, say): it goes, as when its results
                // can't be shown.
                removeGone(done)
                jobGone?(done)
                return
            }
            update(job.id) {
                $0.state = .failed("The server no longer has this job. Its data may have been cleared.")
                $0.nameToSend = nil
            }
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

    /// Finds the finished job's files. The record has the same id as the job. A list fetched in the last few
    /// seconds is used if it has the job; one fetched before the job was done doesn't, so then it is asked again.
    private func fetchResults(_ id: UUID, serverID: String, client: ServerClient) async {
        var list = try? await records(on: client.baseURL, maxAge: .seconds(5))
        if list?.contains(where: { $0.id == serverID }) == false {
            list = try? await records(on: client.baseURL, maxAge: .zero)
        }
        guard let record = list?.first(where: { $0.id == serverID }) else { return }
        update(id) {
            $0.resultFiles = record.files
            $0.name = record.name ?? $0.name
        }
    }

    /// Sends the nickname waiting on a finished job. The server refusing it counts as sent once (the app keeps
    /// the name); a server that can't be reached, or answers with a server error (5xx), is tried again later.
    private func sendNickname(_ id: UUID, client: ServerClient) async {
        guard let job = jobs.first(where: { $0.id == id }), job.state == .done, let serverID = job.serverID,
              let nickname = job.nameToSend, !job.resultFiles.isEmpty, renaming[id] == nil else { return }
        do {
            try await client.renameRecord(serverID, to: nickname)
            // Only if the nickname is still the one waiting: the user may have renamed the job meanwhile, and
            // then that name is the one the server and Browse Server keep.
            if jobs.first(where: { $0.id == id })?.nameToSend == nickname {
                update(id) {
                    $0.name = nickname
                    $0.scanName = nickname
                    $0.nameToSend = nil
                }
                recordsCache[client.baseURL] = nil // the list fetched before doesn't have the name
                recordChanged?(client.baseURL, serverID, nickname)
            }
        } catch let error as ServerError where (400..<500).contains(error.status ?? 0) {
            update(id) { if $0.nameToSend == nickname { $0.nameToSend = nil } }
        } catch {
            nextCheck[id] = ContinuousClock.now + Self.resultsRetryInterval
        }
        save()
    }

    // MARK: - Helpers

    /// A server's list of finished jobs (`GET /records`), fetched again only when the last one is older than
    /// `maxAge`. Asks made while a fetch is running share it. The server has no way to ask about one job, and
    /// its list grows with every job anyone sends, so it is asked for as rarely as possible.
    func records(on server: URL, maxAge: Duration) async throws -> [ServerClient.Record] {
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

    /// Not private so the tests can stand in for URLSession's progress reports, which their pretend server doesn't send.
    func updateUploadProgress(_ id: UUID, _ fraction: Double) {
        // A late progress report must not undo the upload having finished.
        guard case .uploading = jobs.first(where: { $0.id == id })?.state else { return }
        update(id) { $0.state = .uploading(progress: fraction) }
    }

    /// Puts jobs the user dragged under Segmented Scans in their new place, and saves the list once. A job added
    /// later still goes on top.
    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard let moved = jobs.moving(jobs.map(\.id), fromOffsets: offsets, toOffset: destination) else { return }
        jobs = moved
        save()
    }

    /// Changes a job. The list is only written when the job really changed, as every write redraws the sidebar.
    private func update(_ id: UUID, _ change: (inout ServerJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        var job = jobs[index]
        change(&job)
        if job != jobs[index] { jobs[index] = job }
    }

    private func remove(_ id: UUID) {
        jobs.removeAll { $0.id == id }
        nextCheck[id] = nil
        failedChecks[id] = nil
        renames[id] = nil
        save()
    }

    // MARK: - Saving the list

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Read job by job: one this version can't read (an add-on from a newer version, say) is left out of
        // the list but kept in the file, instead of the whole list being lost the next time it is saved.
        // A list saved before removed jobs were noted has no file of them, and one that can't be read is only a
        // loss of notes: either way the list itself loads.
        // Notes this version can't read (from a newer version, say) are kept in the file, as the list's are.
        if let notes = SavedLists.load(RemovedJob.self, from: removedURL, using: decoder) {
            removed = notes.entries
            removedUnreadable = notes.unreadable
        }
        guard let saved = SavedLists.load(ServerJob.self, from: storeURL, using: decoder) else { return }
        unreadable = saved.unreadable
        jobs = saved.entries.map { job in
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
        try? SavedLists.encode(kept, keeping: unreadable, using: encoder).write(to: storeURL, options: .atomic)
    }

    /// Saved jobs this version can't read, written back as they were.
    @ObservationIgnored private var unreadable: SavedLists.Unreadable = []

    /// Finished jobs this Mac sent that the user took off the list (see `RemovedJob`), and where they are saved.
    @ObservationIgnored private var removed: [RemovedJob] = []
    @ObservationIgnored private let removedURL: URL
    /// Notes this version can't read, written back as they were.
    @ObservationIgnored private var removedUnreadable: SavedLists.Unreadable = []

    private func saveRemoved() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? SavedLists.encode(removed, keeping: removedUnreadable, using: encoder).write(to: removedURL, options: .atomic)
    }

    /// Drops the note of a removed job: it is back on the list, or gone from the server.
    private func forgetRemoved(_ serverID: String, on server: URL) {
        guard removed.contains(where: { $0.isFor(serverID, on: server) }) else { return }
        removed.removeAll { $0.isFor(serverID, on: server) }
        saveRemoved()
    }

    /// Whether the saved list has this server's job in an entry this version can't read (saved by a newer
    /// version of the app). It isn't listed, but must not be added a second time.
    func hasUnreadableCopy(of serverID: String, on server: URL) -> Bool {
        unreadable.contains { kept in
            guard let entry = kept.entry as? [String: Any], entry["serverID"] as? String == serverID,
                  let address = entry["server"] as? String else { return false }
            return ServerClient.sameServer(server, URL(string: address))
        }
    }
}
