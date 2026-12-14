import AppKit
import Observation

/// One window's model: coordinates opening files, the scan lists, the window's viewer and server jobs.
/// Views call into this. The scans opened (`RecentScans`) and server jobs are shared by every window; the rest is the window's own.
@Observable
final class AppModel {
    let recents: RecentScans
    let viewer = ViewerController()
    let serverJobs: ServerJobs

    /// Whether the panel on the right (scan details, organs, 3D options) is open.
    var showInspector = false

    /// Set when File ▸ Open Scan… is chosen with no window open: the window it opens shows the Open panel.
    static var showOpenPanelInNextWindow = false

    /// The scan to confirm sending to the server (shows the Segment on Server sheet).
    var scanToSegment: Scan?

    /// The selected sidebar row: a scan, or a finished server job whose results are shown.
    /// (Scans and jobs both have UUIDs, so one List selection covers both.)
    private(set) var selectedID: UUID?

    /// Set when a picked folder contained several scans, so the user can choose.
    var importChoice: ImportResult?
    private(set) var isImporting = false
    var message: UserMessage?
    /// The selected Recent scan whose files couldn't be found, so the viewer can say so.
    private(set) var notFoundScanID: Scan.ID?

    /// Access to the files of the scans shown in the picker sheet, until it closes.
    @ObservationIgnored private var choiceAccess: PickedFiles?

    struct UserMessage: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
    }

    var selectedScan: Scan? {
        recents.scan(withID: selectedID)
    }

    var selectedJob: ServerJob? {
        serverJobs.jobs.first { $0.id == selectedID }
    }

    /// False while files are being read or the user is choosing from several scans.
    var canImport: Bool { !isImporting && importChoice == nil }

    // MARK: - Server

    /// The server segments CT only: DICOM files that say CT, or a scan the viewer has shown and
    /// whose values look like CT (Hounsfield units), for NIfTI files that don't say.
    func canSegment(_ scan: Scan?) -> Bool {
        guard let scan else { return false }
        return whyCantSegment(scan) == nil
    }

    /// Why a scan can't be sent to the server, or nil if it can.
    func whyCantSegment(_ scan: Scan) -> String? {
        if recents.isMissing(scan.id) { return "This scan's files can't be found" }
        if scan.modality == "CT" { return nil }
        if !scan.modality.isEmpty { return "The server segments CT scans only" }
        // NIfTI files don't say what kind of scan they are, so the values decide, once shown.
        guard viewer.loadedScan?.id == scan.id, viewer.status == .ready else {
            if case .failed = viewer.status { return "The scan couldn't be opened, so it can't be checked" }
            return "Wait for the scan to finish opening"
        }
        return viewer.looksLikeCT ? nil : "The server segments CT scans only, and this scan's values don't look like CT"
    }

    /// Sends the selected scan to the server, or, if it was sent before and the server still has
    /// that job, shows the job instead: sending it again would only make a second copy there.
    func segmentSelectedScan() {
        guard let scan = selectedScan else { return }
        guard let job = existingJob(for: scan) else {
            if canSegment(scan) { scanToSegment = scan }
            return
        }
        guard job.state == .done else {
            message = UserMessage(title: "This scan is already being segmented",
                                  detail: "It's under Segmented Scans. Its results open from there once the server is done.")
            return
        }
        Task {
            switch await serverJobs.stillOnServer(job) {
            case true?:
                if let found = serverJobs.jobs.first(where: { $0.id == job.id }), found.hasResults {
                    select(found.id)
                } else {
                    message = UserMessage(title: "The results aren't ready to show",
                                          detail: "The server has this job but not its files yet. Try again in a moment.")
                }
            case false?:
                // Deleted on the server (from another computer, say): send the scan again.
                serverJobs.remove(job)
                if selectedScan?.id == scan.id { scanToSegment = scan }
            case nil:
                message = UserMessage(title: "Couldn't reach the server",
                                      detail: "This scan was sent to \(job.server.host() ?? "the server") before. Check the server is running, then try again, so the scan isn't sent twice.")
            }
        }
    }

    /// Whether Segment does something for this scan: sends it, or shows the job it was already sent in.
    func canSegmentOrShowResults(_ scan: Scan?) -> Bool {
        guard let scan else { return false }
        return existingJob(for: scan) != nil || canSegment(scan)
    }

    /// The job a scan was already sent in to the server in Settings, unless it failed. Matched by the scan's
    /// id in the list of scans, or by what its files hold, so moving the files, or removing the scan and opening it
    /// again, doesn't lose the job. Each server keeps its own job: after a change of server the scan is sent
    /// there, and changing back finds the first job again.
    func existingJob(for scan: Scan) -> ServerJob? {
        let server = currentServer
        return serverJobs.jobs.first { job in
            guard job.isFor(scan), ServerClient.sameServer(job.server, server) else { return false }
            if case .failed = job.state { return false }
            return true
        }
    }

    /// The server set in Settings.
    private var currentServer: URL? {
        ServerClient(address: serverAddress() ?? ServerClient.defaultAddress)?.baseURL
    }

    /// The server address set in Settings. The tests give their own, so they never change the user's settings.
    @ObservationIgnored var serverAddress: () -> String? = { UserDefaults.standard.string(forKey: ServerSettings.addressKey) }

    /// The finished job a scan was segmented in on the server set in Settings, matched like `existingJob`.
    /// Such a scan is shown under Segmented Scans only: its results hold the same CT, and Show Without
    /// Colours shows it plain. Jobs on other servers don't count, so after a change of server the scan is
    /// listed again and can be sent to the new one.
    func segmentedJob(for scan: Scan) -> ServerJob? {
        let server = currentServer
        return serverJobs.jobs.first { $0.state == .done && $0.isFor(scan) && ServerClient.sameServer($0.server, server) }
    }

    /// The scans listed under Unsegmented Scans: those opened on this Mac with no finished job on the server
    /// in Settings. A segmented scan comes back here if its job is deleted. (Worked out in one pass over each
    /// list, as the sidebar asks for it every time it is redrawn.)
    var unsegmentedScans: [Scan] {
        let server = currentServer
        let done = serverJobs.jobs.filter { $0.state == .done && ServerClient.sameServer($0.server, server) }
        guard !done.isEmpty else { return recents.scans }
        let contents = Set(done.compactMap(\.scanContentID))
        let byScanID = Dictionary(grouping: done, by: \.scanID)
        return recents.scans.filter { scan in
            if let content = scan.contentID, contents.contains(content) { return false }
            return !(byScanID[scan.id]?.contains { $0.isFor(scan) } ?? false)
        }
    }

    /// The scan on this Mac that a job was sent for, if the app still knows where it is.
    func localScan(for job: ServerJob) -> Scan? {
        recents.scans.first { job.isFor($0) && !recents.isMissing($0.id) }
    }

    /// Shows the scan a job was sent for from this Mac, without the server: when it can't be reached, or to
    /// look at the scan as it was sent.
    func showOriginalScan(of job: ServerJob) {
        guard let scan = localScan(for: job) else { return }
        if selectedID == scan.id { retrySelected() } else { select(scan.id) }
    }

    /// How many scans the app keeps at most. Beyond that, the oldest segmented ones (shown only as their
    /// jobs) are forgotten, so the list, and what the app reads at launch, doesn't grow for ever.
    static let maxKeptScans = 200

    private func forgetOldSegmentedScans() {
        let extra = recents.scans.count - Self.maxKeptScans
        guard extra > 0 else { return }
        let segmented = recents.scans
            .filter { scan in
                // Never one being sent: forgetting it would end the app's access to the files being read.
                scan.id != selectedID && !isUploading(scan) && serverJobs.jobs.contains { $0.state == .done && $0.isFor(scan) }
            }
            .sorted { $0.addedAt < $1.addedAt }
        let forgotten = segmented.prefix(extra).map(\.id)
        recents.remove(Array(forgotten))
        forgotten.forEach(viewer.forget(scanID:))
    }

    /// Whether a listed scan was segmented on the server in Settings and its results can be shown.
    private func hasResults(_ id: Scan.ID) -> Bool {
        guard let scan = recents.scan(withID: id) else { return false }
        return segmentedJob(for: scan)?.hasResults ?? false
    }

    /// Shows a scan, or its results if it was already segmented, so the same scan never shows up twice.
    private func showScanOrResults(_ id: Scan.ID) {
        if let scan = recents.scan(withID: id), let job = segmentedJob(for: scan), job.hasResults {
            select(job.id)
        } else {
            select(id)
        }
    }

    /// Called when a job's results couldn't be shown. If the server no longer has the job (it was deleted
    /// there, from another computer, say), it is taken off the list, so its scan is listed under Unsegmented
    /// Scans again and can be sent again, instead of staying hidden behind results that can't be shown.
    func resultsFailed(_ job: ServerJob) async {
        guard await serverJobs.stillOnServer(job) == false, selectedID == job.id,
              serverJobs.jobs.contains(where: { $0.id == job.id }) else { return }
        let scan = localScan(for: job)
        dropJob(job, forgettingScan: false)
        message = UserMessage(title: "The server no longer has “\(job.displayName)”",
                              detail: "It was deleted on the server, perhaps from another computer, so it has been taken off the list."
                                + (scan == nil ? "" : " The scan is back under Unsegmented Scans, so you can send it again."))
        if let scan { select(scan.id) }
    }

    /// Takes a job off the list without asking the server: one it never got, or one it couldn't be reached to delete.
    /// Unless `forgettingScan` is false, the scan it was sent for is forgotten too (see `forgetScan(of:)`).
    func dropJob(_ job: ServerJob, forgettingScan: Bool = true) {
        if selectedID == job.id { select(nil) }
        let scans = forgettingScan ? recents.scans.filter(job.isFor) : []
        serverJobs.remove(job)
        viewer.forget(job)
        forget(scans)
    }

    /// When the user removes a job, the scan it was sent for goes too, instead of coming back under
    /// Unsegmented Scans: they removed it on purpose. Only the app's note of the scan goes; its files are
    /// not touched, and opening them again lists it again. A scan another listed job was sent for, or one
    /// being sent right now, is kept.
    private func forget(_ scans: [Scan]) {
        let gone = scans.filter { scan in
            !isUploading(scan) && !serverJobs.jobs.contains { $0.isFor(scan) }
        }
        guard !gone.isEmpty else { return }
        if let id = selectedID, gone.contains(where: { $0.id == id }) { select(nil) }
        recents.remove(gone.map(\.id))
        gone.forEach(viewer.forget)
    }

    /// Renames a finished job on the server. A problem is shown to the user.
    func renameJob(_ job: ServerJob, to name: String) {
        Task {
            do {
                try await serverJobs.rename(job, to: name)
                if let renamed = serverJobs.jobs.first(where: { $0.id == job.id }) { viewer.updateLoadedResult(renamed) }
            } catch {
                message = UserMessage(title: "Couldn't rename the job", detail: error.localizedDescription)
            }
        }
    }

    /// Deletes a finished or failed job and its files from the server, and takes it off the list.
    /// This is what removing a job does: the list only holds jobs the server still has.
    func deleteJobFromServer(_ job: ServerJob) {
        Task {
            do {
                if selectedID == job.id { select(nil) } // its files can't be deleted while they're being read
                let scans = recents.scans.filter(job.isFor)
                try await serverJobs.deleteFromServer(job)
                viewer.forget(job)
                forget(scans)
            } catch {
                // Without this, a job on a server that's gone could never leave the list.
                undeletedJob = UndeletedJob(job: job, reason: error.localizedDescription)
            }
        }
    }

    /// A job the server couldn't delete (out of reach, say), so the user can take it off the list instead.
    struct UndeletedJob: Identifiable {
        let id = UUID()
        let job: ServerJob
        let reason: String
    }

    var undeletedJob: UndeletedJob?

    /// The scans listed as this window last saw them, to tell which were removed.
    @ObservationIgnored private var listedScanIDs: Set<Scan.ID>

    init(recents: RecentScans, serverJobs: ServerJobs) {
        self.recents = recents
        self.serverJobs = serverJobs
        listedScanIDs = Set(recents.scans.map(\.id))
        viewer.onDropFiles = { [weak self] urls in self?.importItems(urls) }
    }

    // MARK: - Other windows

    /// Catches up with what another window changed in the shared lists: a job or Recent scan this window shows
    /// was removed there, or renamed.
    func listsChanged() {
        serverJobs.fillContentIDs(from: recents.scans)
        // Scans removed (here or in another window): drop this window's in-memory copy of them.
        let listed = Set(recents.scans.map(\.id))
        listedScanIDs.subtracting(listed).forEach(viewer.forget(scanID:))
        listedScanIDs = listed
        guard selectedID != nil else { return }
        if let job = selectedJob {
            viewer.updateLoadedResult(job)
        } else if let scan = selectedScan {
            viewer.updateLoadedScan(scan)
        } else {
            select(nil) // removed in another window
        }
    }

    // MARK: - Opening

    /// Shows the Open panel. Files and folders are both allowed.
    func showOpenPanel() {
        guard canImport else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        panel.message = "Choose a NIfTI file (.nii, .nii.gz), DICOM files, or a folder containing a DICOM series."
        guard panel.runModal() == .OK else { return }
        importItems(panel.urls)
    }

    func importItems(_ urls: [URL]) {
        // One import at a time: a second one could replace the scan list the user is choosing from.
        guard !urls.isEmpty, canImport else { return }
        isImporting = true
        let picked = PickedFiles(picking: urls)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                var result = ScanImporter.importItems(at: urls)
                // One scan is opened at once: its fingerprint is needed now. (With several, only the one the
                // user picks is read; see `openPicked`.)
                if result.scans.count == 1, result.scans[0].format == .nifti, let file = result.scans[0].imageFiles.first {
                    result.scans[0].contentID = ScanContent.id(nifti: file)
                }
                return result
            }.value
            isImporting = false
            if !result.warnings.isEmpty && result.scans.isEmpty {
                message = UserMessage(title: "No scans could be opened", detail: result.warnings.joined(separator: "\n\n"))
            } else if result.scans.isEmpty {
                message = UserMessage(title: "No scans found",
                                      detail: "Couldn't find any NIfTI (.nii, .nii.gz) or DICOM (.dcm) files in what you picked.")
            } else if result.scans.count == 1 {
                open(result.scans[0])
                if !result.warnings.isEmpty {
                    message = UserMessage(title: "Opened with warnings", detail: result.warnings.joined(separator: "\n\n"))
                }
            } else {
                choiceAccess = picked
                importChoice = result
            }
            if picked !== choiceAccess { picked.release() } // the list reads through its own bookmarks
        }
    }

    /// Called when the picker sheet closes. Gives up access to the scans the user didn't open.
    func finishChoice() {
        guard let picked = choiceAccess else { return }
        choiceAccess = nil
        if opensRunning > 0 { accessToRelease = picked } else { picked.release() }
    }

    /// Shows a scan the importer found (or its results, if it was segmented), and keeps it under Unsegmented
    /// scans until the user removes it or it is segmented.
    /// Only where its files are is saved, never a copy. (Its files are still readable here: the
    /// access from the Open panel or the drag ends only after this, once its bookmark is saved.)
    func open(_ scan: Scan) {
        // A Recent scan shown as missing whose files the user has just found: point it at them.
        if let lost = recents.missingScan(like: scan),
           (try? recents.relocate(lost.id, to: scan.imageFiles, contentID: scan.contentID)) != nil {
            // Other files at its old place: what was kept in memory for it is another scan's.
            if let content = scan.contentID, let old = lost.contentID, content != old { viewer.forget(scanID: lost.id) }
            if lost.id != selectedID || hasResults(lost.id) { showScanOrResults(lost.id) } else { retrySelected() }
            return
        }
        // The same files are already listed: show that entry rather than a second copy.
        if let existing = recents.scan(matchingFiles: scan.imageFiles) {
            // Unless other files are at that place now (an export saved over the old one, or a reused CD
            // folder): then it's another scan, and must not be shown with the old one's results or images.
            let replaced = scan.contentID != nil && existing.contentID != nil && scan.contentID != existing.contentID
            if let content = scan.contentID { recents.setContentID(existing.id, content) }
            if replaced { viewer.forget(scanID: existing.id) }
            // Opening a segmented scan's files goes to its results, even while its original is shown.
            if existing.id != selectedID || hasResults(existing.id) {
                showScanOrResults(existing.id)
            } else if replaced || viewer.loadedScan?.id != existing.id {
                retrySelected()
            }
            return
        }
        // The same scan, moved or renamed while the app was open: show that entry at its new place.
        if let (moved, gone) = recents.scan(movedTo: scan.imageFiles, contentID: scan.contentID) {
            if gone { _ = try? recents.relocate(moved.id, to: scan.imageFiles, contentID: scan.contentID) }
            if moved.id != selectedID || hasResults(moved.id) { showScanOrResults(moved.id) } else { retrySelected() }
            return
        }
        do {
            showScanOrResults(try recents.add(scan).id)
            forgetOldSegmentedScans()
        } catch {
            message = UserMessage(title: "Couldn't open \(scan.name)", detail: error.localizedDescription)
        }
    }

    /// Opens a scan chosen in the picker. A NIfTI file's fingerprint is only worked out now, for the one
    /// opened, not for every file the picker lists. The picked files stay readable until it is done.
    func openPicked(_ scan: Scan) {
        guard scan.contentID == nil, scan.format == .nifti, let file = scan.imageFiles.first else {
            open(scan)
            return
        }
        opensRunning += 1
        Task {
            var scan = scan
            scan.contentID = await Task.detached(priority: .userInitiated) { ScanContent.id(nifti: file) }.value
            open(scan)
            opensRunning -= 1
            if opensRunning == 0, let picked = accessToRelease {
                accessToRelease = nil
                picked.release()
            }
        }
    }

    /// Picked files whose access ends once the opens still running are done.
    @ObservationIgnored private var accessToRelease: PickedFiles?
    @ObservationIgnored private var opensRunning = 0

    func select(_ id: UUID?) {
        guard id != selectedID else { return }
        selectedID = id
        notFoundScanID = nil
        if let job = selectedJob {
            if job.hasResults { viewer.loadResult(job) } else { viewer.unload() }
            return
        }
        guard let scan = selectedScan else {
            viewer.unload()
            return
        }
        // Look the files up again: they may have been moved or deleted since the app started,
        // or a drive that was missing may be connected now.
        guard let (found, complete) = recents.reresolve(scan.id), complete else {
            showNotFound(scan)
            return
        }
        // Checking every file can be slow on a network drive, so it runs in the background.
        // Meanwhile the previous scan is taken off screen, so it isn't mistaken for this one.
        viewer.showOpening(found)
        let files = found.imageFiles
        Task {
            let exist = await Task.detached(priority: .userInitiated) { RecentScans.filesExist(files) }.value
            guard selectedID == found.id else { return } // the user has moved on
            recents.setMissing(found.id, !exist)
            guard exist else { return showNotFound(found) }
            // Files kept in iCloud may not be on this Mac right now: ask for them, and say why it takes a while.
            let inCloud = await Task.detached(priority: .userInitiated) { RecentScans.startDownloadingFromICloud(files) }.value
            guard selectedID == found.id else { return }
            if inCloud { viewer.showOpening(found, message: "Downloading \(found.name) from iCloud…") }
            // Check the files still hold the same scan: other files may have been saved at the same place
            // since (an export saved over the old one). Then it's another scan, with no results yet.
            let content = await Task.detached(priority: .userInitiated) { ScanContent.id(of: found) }.value
            guard selectedID == found.id else { return }
            var scan = found
            if let content, content != found.contentID {
                if found.contentID != nil { viewer.forget(scanID: found.id) }
                recents.setContentID(found.id, content)
                scan.contentID = content
                // The files now hold a scan that was already segmented: show its results, as for any
                // segmented scan (it is no longer listed under Unsegmented Scans).
                if let job = segmentedJob(for: scan), job.hasResults { return select(job.id) }
            }
            viewer.load(scan)
        }
    }

    /// Opens the selected scan again, for example after reconnecting its drive.
    func retrySelected() {
        guard let id = selectedID else { return }
        selectedID = nil
        select(id)
    }

    private func showNotFound(_ scan: Scan) {
        recents.setMissing(scan.id, true)
        viewer.unload()
        notFoundScanID = scan.id
    }

    // MARK: - The list of scans

    func addAllToRecents(_ scans: [Scan]) {
        for scan in scans where recents.scan(withID: scan.id) == nil {
            // Already listed, at a place its files were moved to while the app was open: nothing to add.
            if recents.scan(movedTo: scan.imageFiles, contentID: scan.contentID) != nil { continue }
            do {
                _ = try recents.add(scan, access: false) // not opened now; its files are read when it is
            } catch {
                message = UserMessage(title: "Couldn't add \(scan.name) to Unsegmented Scans", detail: error.localizedDescription)
                return
            }
        }
        forgetOldSegmentedScans()
    }

    /// Changes the name shown in the app. The scan's files are not renamed.
    func rename(_ scan: Scan, to newName: String) {
        recents.rename(scan, to: newName)
        if let renamed = recents.scan(withID: scan.id) { viewer.updateLoadedScan(renamed) }
    }

    /// Whether the scan is being sent to a server right now.
    private func isUploading(_ scan: Scan) -> Bool {
        serverJobs.jobs.contains { if case .uploading = $0.state { $0.scanID == scan.id } else { false } }
    }

    /// Forgets a scan and closes it if it's shown. Its files are not touched.
    func removeFromRecents(_ scan: Scan) {
        // Removing it ends the app's access to its files, which the upload is still reading.
        if isUploading(scan) {
            message = UserMessage(title: "This scan is being sent to the server",
                                  detail: "It can be removed once it has been sent, or after you stop sending it.")
            return
        }
        recents.remove(scan)
        if selectedID == scan.id { select(nil) }
        viewer.forget(scan)
    }
}

/// Read access to files outside the sandbox (from the Open panel, a drag or a bookmark).
/// macOS counts each start; every start must be matched by one stop, or the access leaks
/// until the app quits.
private final class PickedFiles {
    private var urls: [URL]

    /// Starts access to what the user picked. URLs that need no access (start returns false)
    /// must not be stopped, so they aren't kept.
    init(picking urls: [URL]) {
        self.urls = urls.filter { $0.startAccessingSecurityScopedResource() }
    }

    func release() {
        urls.forEach { $0.stopAccessingSecurityScopedResource() }
        urls = []
    }
}
