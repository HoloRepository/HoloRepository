import AppKit
import Observation

/// Coordinates opening files, Recent scans, the viewer and server jobs. Views call into this.
@Observable
final class AppModel {
    let recents = RecentScans()
    let viewer = ViewerController()
    let serverJobs = ServerJobs()

    /// The scan to confirm sending to the server (shows the Segment on Server sheet).
    var scanToSegment: Scan?

    /// Scans opened this session and not kept in Recent scans. They disappear when the app quits.
    private(set) var openedScans: [Scan] = []
    /// The selected sidebar row: a scan, or a finished server job whose results are shown.
    /// (Scans and jobs both have UUIDs, so one List selection covers both.)
    private(set) var selectedID: UUID?

    /// Set when a picked folder contained several scans, so the user can choose.
    var importChoice: ImportResult?
    private(set) var isImporting = false
    var message: UserMessage?
    /// The selected Recent scan whose files couldn't be found, so the viewer can say so.
    private(set) var notFoundScanID: Scan.ID?

    /// Read access to files the user picked, for scans that aren't in Recent scans (those read
    /// through their own bookmarks). Several scans from one folder share the same access.
    @ObservationIgnored private var access: [Scan.ID: PickedFiles] = [:]
    /// Access for the scans shown in the picker sheet, until it closes.
    @ObservationIgnored private var choiceAccess: PickedFiles?

    struct UserMessage: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
    }

    var selectedScan: Scan? {
        recents.scan(withID: selectedID) ?? openedScans.first { $0.id == selectedID }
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

    func segmentSelectedScan() {
        guard let scan = selectedScan, canSegment(scan) else { return }
        scanToSegment = scan
    }

    /// A job just taken off the list, which Undo can put back for a few seconds.
    struct RemovedJob: Identifiable {
        let id = UUID()
        let job: ServerJob
        /// Its place in the list.
        let index: Int
        /// Whether its results were on screen, so Undo shows them again.
        let wasShown: Bool
    }

    /// How long Undo is offered after a job is taken off the list.
    static let undoSeconds = 8.0

    private(set) var removedJob: RemovedJob?

    /// Takes a job off the list (its results stay on the server), and off screen if it's shown.
    /// For a few seconds, Undo can put it back.
    func removeJob(_ job: ServerJob) {
        let index = serverJobs.jobs.firstIndex { $0.id == job.id }
        let current = index.map { serverJobs.jobs[$0] } ?? job
        let wasShown = selectedID == job.id
        if wasShown { select(nil) }
        serverJobs.remove(job)
        // A stopped upload never reached the server, so there is nothing to bring back.
        if case .uploading = current.state { return }
        guard let index else { return }
        let removed = RemovedJob(job: current, index: index, wasShown: wasShown)
        removedJob = removed
        Task {
            try? await Task.sleep(for: .seconds(Self.undoSeconds))
            if removedJob?.id == removed.id { removedJob = nil }
        }
    }

    /// Puts the job just taken off the list back, as it was.
    func undoRemoveJob() {
        guard let removed = removedJob else { return }
        removedJob = nil
        serverJobs.restore(removed.job, at: removed.index)
        // Shown again only if the user hasn't opened something else since.
        if removed.wasShown && selectedID == nil { select(removed.job.id) }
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
    func deleteJobFromServer(_ job: ServerJob) {
        Task {
            do {
                if selectedID == job.id { select(nil) } // its files can't be deleted while they're being read
                try await serverJobs.deleteFromServer(job)
            } catch {
                message = UserMessage(title: "Couldn't delete the job from the server", detail: error.localizedDescription)
            }
        }
    }

    init() {
        viewer.onDropFiles = { [weak self] urls in self?.importItems(urls) }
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
            let result = await Task.detached(priority: .userInitiated) { ScanImporter.importItems(at: urls) }.value
            isImporting = false
            if !result.warnings.isEmpty && result.scans.isEmpty {
                message = UserMessage(title: "No scans could be opened", detail: result.warnings.joined(separator: "\n\n"))
            } else if result.scans.isEmpty {
                message = UserMessage(title: "No scans found",
                                      detail: "Couldn't find any NIfTI (.nii, .nii.gz) or DICOM (.dcm) files in what you picked.")
            } else if result.scans.count == 1 {
                open(result.scans[0], access: picked)
                if !result.warnings.isEmpty {
                    message = UserMessage(title: "Opened with warnings", detail: result.warnings.joined(separator: "\n\n"))
                }
            } else {
                choiceAccess = picked
                importChoice = result
            }
            releaseIfUnused(picked) // nothing was opened
        }
    }

    /// Called when the picker sheet closes. Gives up access to the scans the user didn't open.
    func finishChoice() {
        guard let picked = choiceAccess else { return }
        choiceAccess = nil
        releaseIfUnused(picked)
    }

    /// Shows a scan the importer found. It isn't added to Recent scans until the user asks.
    func open(_ scan: Scan) {
        open(scan, access: choiceAccess)
    }

    private func open(_ scan: Scan, access picked: PickedFiles?) {
        // The same files are already listed: show that entry rather than a second copy.
        let files = Scan.fileSet(scan.imageFiles)
        // A Recent scan shown as missing whose files the user has just found: point it at them.
        if let lost = recents.missingScan(like: scan), (try? recents.relocate(lost.id, to: scan.imageFiles)) != nil {
            if lost.id != selectedID { select(lost.id) } else { retrySelected() }
            return
        }
        if let existing = recents.scan(matchingFiles: scan.imageFiles)
            ?? openedScans.first(where: { Scan.fileSet($0.imageFiles) == files }) {
            if existing.id != selectedID {
                select(existing.id)
            } else if viewer.loadedScan?.id != existing.id {
                retrySelected()
            }
            return
        }
        if let picked, access[scan.id] == nil { access[scan.id] = picked }
        if !openedScans.contains(where: { $0.id == scan.id }) {
            openedScans.insert(scan, at: 0)
        }
        select(scan.id)
    }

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
        guard scan.isRecent else {
            viewer.load(scan)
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
            if exist { viewer.load(found) } else { showNotFound(found) }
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

    /// Removes an opened scan (not in Recent scans) from the sidebar.
    func close(_ scan: Scan) {
        openedScans.removeAll { $0.id == scan.id }
        if selectedID == scan.id { select(nil) }
        viewer.forget(scan)
        releaseAccess(for: scan.id)
    }

    // MARK: - Recent scans

    /// Remembers where a scan is so it can be reopened quickly. Nothing is copied.
    func addToRecents(_ scan: Scan) {
        guard !scan.isRecent else { return }
        do {
            let kept = try recents.add(scan)
            openedScans.removeAll { $0.id == scan.id }
            if kept.id != scan.id {
                // These files were already in Recent scans; show that entry instead.
                if selectedID == scan.id { select(kept.id) }
            } else {
                viewer.updateLoadedScan(kept)
            }
            releaseAccess(for: scan.id) // Recent scans now has its own access
        } catch {
            message = UserMessage(title: "Couldn't add to Recent scans", detail: error.localizedDescription)
        }
    }

    func addAllToRecents(_ scans: [Scan]) {
        for scan in scans where recents.scan(withID: scan.id) == nil {
            do {
                _ = try recents.add(scan)
                // Already open from earlier: list it once, under Recent scans.
                if let opened = openedScans.first(where: { Scan.fileSet($0.imageFiles) == Scan.fileSet(scan.imageFiles) }) {
                    if selectedID == opened.id {
                        addToRecents(opened)
                    } else {
                        openedScans.removeAll { $0.id == opened.id }
                        viewer.forget(opened)
                        releaseAccess(for: opened.id)
                    }
                }
                releaseAccess(for: scan.id)
            } catch {
                message = UserMessage(title: "Couldn't add \(scan.name) to Recent scans", detail: error.localizedDescription)
                return
            }
        }
    }

    /// Changes the name shown in the app. The scan's files are not renamed.
    func rename(_ scan: Scan, to newName: String) {
        recents.rename(scan, to: newName)
        if let renamed = recents.scan(withID: scan.id) { viewer.updateLoadedScan(renamed) }
    }

    /// Forgets a scan. Its files are not touched. If it's open, it stays open for this session.
    func removeFromRecents(_ scan: Scan) {
        let wasMissing = recents.isMissing(scan.id)
        let stillShown = selectedID == scan.id && !wasMissing
        // A scan that stays open keeps reading its files, so take over its access instead of ending it.
        let kept = recents.remove(scan, keepAccess: stillShown)
        guard selectedID == scan.id else { return }
        if !stillShown {
            select(nil)
        } else {
            access[scan.id] = PickedFiles(alreadyAccessing: kept)
            var opened = scan
            opened.isRecent = false
            openedScans.insert(opened, at: 0)
            viewer.updateLoadedScan(opened)
        }
    }

    // MARK: - File access

    /// The scan no longer needs its picked files. Access ends once no other scan shares it.
    private func releaseAccess(for id: Scan.ID) {
        guard let picked = access.removeValue(forKey: id) else { return }
        releaseIfUnused(picked)
    }

    private func releaseIfUnused(_ picked: PickedFiles) {
        guard picked !== choiceAccess, !access.values.contains(where: { $0 === picked }) else { return }
        picked.release()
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

    /// Takes over access that was already started elsewhere.
    init(alreadyAccessing urls: [URL]) {
        self.urls = urls
    }

    func release() {
        urls.forEach { $0.stopAccessingSecurityScopedResource() }
        urls = []
    }
}
