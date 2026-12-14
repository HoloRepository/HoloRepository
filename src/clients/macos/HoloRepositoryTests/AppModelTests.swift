import AppKit
import Foundation
import Testing
@testable import HoloRepository

/// The app's main steps, as a window does them: opening scans, showing them, sending them to be segmented,
/// and looking after the jobs. The viewer page runs for real; the server is the pretend one.
@MainActor
@Suite(.serialized)
final class AppModelTests {
    let folder: TestFolder
    let other = URL(string: "http://127.0.0.1:59997")! // another server, where nothing answers
    /// The last test's windows, closed when the next test starts (on the main thread, as windows must be).
    private static var windows: [NSWindow] = []

    init() throws {
        Self.windows.removeAll()
        ServerJobs.stopTestLists()
        ServerJobs.useTestTimings()
        folder = try TestFolder()
    }

    /// A window's model, with these jobs already in the list, using the pretend server. Returns once the
    /// viewer page is ready.
    private func makeModel(jobs: [ServerJob] = [], server: URL = PretendServer.address) async throws -> AppModel {
        let jobsFile = folder.url.appending(path: "server-jobs.json")
        if !jobs.isEmpty { try saveJobs(jobs, to: jobsFile) }
        let model = AppModel(recents: RecentScans(storeURL: folder.url.appending(path: "recent-scans.json")),
                             serverJobs: ServerJobs.forTest(jobsFile))
        model.serverAddress = { server.absoluteString }
        // The viewer page draws into a window, as in the app (never shown).
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = model.viewer.webView
        Self.windows.append(window)
        #expect(await waitUntil(20) { model.viewer.status == .idle })
        return model
    }

    private func dicomScan(_ name: String, series: String = "1.1", modality: String = "CT") throws -> Scan {
        let files = try (1...3).map { try folder.write(TestDicom.file(series: series, modality: modality), to: "\(name)/\($0).dcm") }
        return Scan(name: "CT · \(name)", format: .dicom, modality: modality, summary: "3 slices", imageFiles: files,
                    contentID: ScanContent.id(dicomSeries: series, fileCount: 3))
    }

    private func niftiScan(_ name: String, _ data: Data = TestNifti.ct) throws -> Scan {
        let file = try folder.write(data, to: "\(name).nii")
        return Scan(name: name, format: .nifti, modality: "", summary: "", imageFiles: [file], contentID: ScanContent.id(nifti: file))
    }

    private func isFailed(_ status: ViewerController.Status) -> Bool {
        if case .failed = status { true } else { false }
    }

    // MARK: - Which scans can be segmented

    @Test func ctScansCanBeSegmentedAndOthersSayWhyNot() async throws {
        let model = try await makeModel()
        let ct = try dicomScan("Chest")
        let pet = try dicomScan("Pet", series: "2.2", modality: "PT")
        #expect(model.whyCantSegment(ct) == nil)
        #expect(model.canSegment(ct))
        #expect(model.whyCantSegment(pet) == "The server segments CT scans only")
        #expect(!model.canSegment(pet))
        #expect(!model.canSegment(nil))
        #expect(!model.canSegmentOrShowResults(nil))

        let listed = try model.recents.add(ct)
        model.recents.setMissing(listed.id, true)
        #expect(model.whyCantSegment(listed) == "This scan's files can't be found")
    }

    @Test func aNiftiScanCanBeSegmentedOnceItsValuesLookLikeCT() async throws {
        let model = try await makeModel()
        let ct = try niftiScan("ct")
        let notCT = try niftiScan("other", TestNifti.file { x, _, _ in Int16(x * 10) }) // 0 to 150
        let broken = try niftiScan("broken", Data("not a scan".utf8))
        #expect(model.whyCantSegment(ct) == "Wait for the scan to finish opening")

        model.open(ct)
        #expect(await waitUntil(20) { model.viewer.status == .ready })
        #expect(model.whyCantSegment(try #require(model.selectedScan)) == nil)

        model.open(notCT)
        #expect(await waitUntil(20) { model.viewer.status == .ready })
        #expect(model.whyCantSegment(try #require(model.selectedScan))
                == "The server segments CT scans only, and this scan's values don't look like CT")

        model.open(broken)
        #expect(await waitUntil(20) { self.isFailed(model.viewer.status) })
        #expect(model.whyCantSegment(try #require(model.selectedScan)) == "The scan couldn't be opened, so it can't be checked")
    }

    // MARK: - Segmented and unsegmented scans

    @Test func onlyJobsOnTheServerInSettingsCount() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        let liver = try dicomScan("Liver", series: "1.2")
        let head = try dicomScan("Head", series: "1.3")
        let jobs = [
            ServerJob.make(serverID: "a", state: .done, files: true, for: chest),
            ServerJob.make(serverID: "b", state: .done, files: true, for: liver, server: other),
            ServerJob.make(serverID: "c", state: .failed("No CT"), for: head),
        ]
        let model = try await makeModel(jobs: jobs)
        #expect(model.unsegmentedScans.isEmpty)
        model.addAllToRecents([chest, liver, head])

        #expect(model.segmentedJob(for: chest)?.serverID == "a")
        #expect(model.segmentedJob(for: liver) == nil) // segmented on another server
        #expect(model.existingJob(for: head) == nil) // it failed, so it can be sent again
        #expect(Set(model.unsegmentedScans.map(\.id)) == [liver.id, head.id])
        #expect(model.canSegmentOrShowResults(chest))

        // A copy of the chest scan somewhere else is the same scan.
        let copy = try dicomScan("Copy", series: "1.1")
        #expect(model.segmentedJob(for: copy)?.serverID == "a")

        // Another server chosen in Settings.
        model.serverAddress = { self.other.absoluteString }
        #expect(model.segmentedJob(for: liver)?.serverID == "b")
        #expect(Set(model.unsegmentedScans.map(\.id)) == [chest.id, head.id])
    }

    @Test func withNothingSegmentedEveryScanIsUnsegmented() async throws {
        let model = try await makeModel()
        model.addAllToRecents([try dicomScan("Chest", series: "1.1"), try dicomScan("Liver", series: "1.2")])
        #expect(model.unsegmentedScans.map(\.id) == model.recents.scans.map(\.id))
    }

    // MARK: - Segmenting the selected scan

    @Test func segmentingAScanNotSentYetAsksHowToSendIt() async throws {
        let model = try await makeModel()
        let chest = try dicomScan("Chest")
        model.segmentSelectedScan() // nothing selected: nothing happens
        #expect(model.scanToSegment == nil)
        model.addAllToRecents([chest])
        model.select(chest.id)
        model.segmentSelectedScan()
        #expect(model.scanToSegment?.id == chest.id)
    }

    @Test func segmentingAScanThatIsBeingSegmentedSaysSo() async throws {
        let chest = try dicomScan("Chest")
        let model = try await makeModel(jobs: [ServerJob.make(state: .inQueue, for: chest)])
        model.addAllToRecents([chest])
        model.select(chest.id)
        model.segmentSelectedScan()
        #expect(model.message?.title == "This scan is already being segmented")
        #expect(model.scanToSegment == nil)
        model.serverJobs.jobs.forEach(model.serverJobs.remove)
    }

    @Test func segmentingASegmentedScanShowsItsResults() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        try await PretendServer.run({ request in
            request.url.path == "/records" ? .json(#"[{"id": "srv1", "files": [{"id": "ct1", "file_type": "nifti"}]}]"#) : .notFound
        }) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.select(chest.id)
            model.segmentSelectedScan()
            #expect(await waitUntil { model.selectedID == job.id })
            #expect(model.selectedJob?.id == job.id)
            #expect(model.scanToSegment == nil)
        }
    }

    @Test func segmentingAScanDeletedFromTheServerSendsItAgain() async throws {
        let chest = try dicomScan("Chest")
        try await PretendServer.run({ request in request.url.path == "/records" ? .json("[]") : .notFound }) {
            let model = try await makeModel(jobs: [ServerJob.make(state: .done, files: true, for: chest)])
            model.addAllToRecents([chest])
            model.select(chest.id)
            model.segmentSelectedScan()
            #expect(await waitUntil { model.scanToSegment != nil })
            #expect(model.scanToSegment?.id == chest.id)
            #expect(model.serverJobs.jobs.isEmpty)
        }
    }

    @Test func segmentingAScanWhoseResultsAreNotListedYetSaysSo() async throws {
        let chest = try dicomScan("Chest")
        try await PretendServer.run({ request in
            request.url.path == "/records" ? .json(#"[{"id": "srv1", "files": []}]"#) : .notFound
        }) {
            let model = try await makeModel(jobs: [ServerJob.make(state: .done, files: true, for: chest)])
            model.addAllToRecents([chest])
            model.select(chest.id)
            model.segmentSelectedScan()
            #expect(await waitUntil { model.message != nil })
            #expect(model.message?.title == "The results aren't ready to show")
            model.serverJobs.jobs.forEach(model.serverJobs.remove)
        }
    }

    @Test func segmentingWhileTheServerIsOffSaysSo() async throws {
        let chest = try dicomScan("Chest")
        let model = try await makeModel(jobs: [ServerJob.make(state: .done, files: true, for: chest, server: other)], server: other)
        model.addAllToRecents([chest])
        model.select(chest.id)
        model.segmentSelectedScan()
        #expect(await waitUntil { model.message != nil })
        #expect(model.message?.title == "Couldn't reach the server")
        #expect(model.message?.detail.contains("127.0.0.1") == true)
        #expect(model.serverJobs.jobs.count == 1) // kept, so the scan isn't sent twice
    }

    // MARK: - Opening scans

    @Test func openingAScanListsItAndShowsIt() async throws {
        let model = try await makeModel()
        let ct = try niftiScan("ct")
        model.open(ct)
        #expect(model.recents.scans.map(\.id) == [ct.id])
        #expect(model.selectedID == ct.id)
        #expect(await waitUntil(20) { model.viewer.status == .ready })
        #expect(model.viewer.loadedScan?.id == ct.id)

        // The same files again: shown, not listed twice.
        model.select(nil)
        #expect(model.viewer.loadedScan == nil)
        model.open(Scan(name: "Again", format: .nifti, modality: "", summary: "", imageFiles: ct.imageFiles, contentID: ct.contentID))
        #expect(model.recents.scans.count == 1)
        #expect(model.selectedID == ct.id)
        #expect(await waitUntil(20) { model.viewer.status == .ready })
    }

    @Test func otherFilesSavedOverAListedScanAreAnotherScan() async throws {
        let model = try await makeModel()
        let first = try niftiScan("ct")
        model.open(first)
        #expect(await waitUntil(20) { model.viewer.status == .ready })
        let replaced = try folder.write(TestNifti.file { x, y, z in x == 8 ? 900 : -950 }, to: "ct.nii")
        model.open(Scan(name: "ct", format: .nifti, modality: "", summary: "", imageFiles: [replaced], contentID: ScanContent.id(nifti: replaced)))
        #expect(model.recents.scans.count == 1)
        #expect(model.recents.scans.first?.contentID == ScanContent.id(nifti: replaced))
        #expect(await waitUntil(20) { model.viewer.status == .ready && model.viewer.valueRange?.upperBound == 900 })
    }

    @Test func openingASegmentedScansFilesShowsItsResults() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let model = try await makeModel(jobs: [job])
        model.open(chest)
        #expect(model.selectedID == job.id)
        #expect(model.recents.scans.map(\.id) == [chest.id]) // still listed, to show it again from the results

        #expect(model.localScan(for: job)?.id == chest.id)
        model.showOriginalScan(of: job)
        #expect(model.selectedID == chest.id)
        model.showOriginalScan(of: job) // already shown: opened again
        #expect(model.selectedID == chest.id)
    }

    @Test func aScanWhoseFilesAreGoneShowsAsNotFoundUntilTheyAreOpenedAgain() async throws {
        let model = try await makeModel()
        let chest = try dicomScan("Chest")
        model.addAllToRecents([chest])
        try FileManager.default.removeItem(at: folder.url.appending(path: "Chest"))
        model.select(chest.id)
        #expect(await waitUntil { model.notFoundScanID == chest.id })
        #expect(model.recents.isMissing(chest.id))
        #expect(model.localScan(for: ServerJob.make(state: .done, for: chest)) == nil)

        // The same scan, found somewhere else.
        let found = try dicomScan("Found/Chest")
        model.open(found)
        #expect(model.recents.scans.count == 1)
        #expect(model.recents.scans.first?.id == chest.id)
        #expect(model.recents.scans.first?.imageFiles.first?.path().contains("/Found/") == true)
        #expect(await waitUntil { model.notFoundScanID == nil && !model.recents.isMissing(chest.id) })
    }

    @Test func aScanMovedWhileTheAppIsOpenIsFollowed() async throws {
        let model = try await makeModel()
        let chest = try dicomScan("Chest")
        model.addAllToRecents([chest])
        let moved = folder.url.appending(path: "Moved")
        try FileManager.default.moveItem(at: folder.url.appending(path: "Chest"), to: moved)
        let files = try (1...3).map { moved.appending(path: "\($0).dcm") }
        model.open(Scan(name: "CT · Chest", format: .dicom, modality: "CT", summary: "", imageFiles: files, contentID: chest.contentID))
        #expect(model.recents.scans.count == 1)
        #expect(model.selectedID == chest.id)
    }

    @Test func openingAPickedNiftiScanReadsWhatItHoldsFirst() async throws {
        let model = try await makeModel()
        var ct = try niftiScan("ct")
        ct.contentID = nil
        model.openPicked(ct)
        #expect(await waitUntil { model.selectedScan != nil })
        #expect(model.selectedScan?.contentID == ScanContent.id(nifti: ct.imageFiles[0]))
        model.openPicked(try dicomScan("Chest")) // a DICOM scan already knows its series
        #expect(model.recents.scans.count == 2)
    }

    // MARK: - Importing files

    @Test func importingOneSeriesOpensIt() async throws {
        let model = try await makeModel()
        try folder.write(TestDicom.file(series: "4.4"), to: "Import/1.dcm")
        try folder.write(TestDicom.file(series: "4.4"), to: "Import/2.dcm")
        model.importItems([folder.url.appending(path: "Import")])
        #expect(!model.canImport) // one import at a time
        #expect(await waitUntil { model.selectedScan != nil })
        #expect(model.canImport)
        #expect(model.recents.scans.count == 1)
        #expect(model.message == nil)
    }

    @Test func filesDroppedOnTheViewerAreImported() async throws {
        let model = try await makeModel()
        try folder.write(TestDicom.file(series: "4.4"), to: "Dropped/1.dcm")
        model.viewer.onDropFiles?([folder.url.appending(path: "Dropped")])
        #expect(await waitUntil { model.selectedScan != nil })
        #expect(model.recents.scans.count == 1)
    }

    @Test func importingSeveralSeriesAsksWhichToOpen() async throws {
        let model = try await makeModel()
        try folder.write(TestDicom.file(series: "4.4"), to: "Import/a.dcm")
        try folder.write(TestDicom.file(series: "5.5", description: "Abdomen"), to: "Import/b.dcm")
        model.importItems([folder.url.appending(path: "Import")])
        #expect(await waitUntil { model.importChoice != nil })
        let choice = try #require(model.importChoice)
        #expect(choice.scans.count == 2)
        #expect(!model.canImport)
        model.importItems([folder.url.appending(path: "Import")]) // ignored while choosing
        model.openPicked(choice.scans[0])
        model.finishChoice()
        model.importChoice = nil
        #expect(model.canImport)
        #expect(model.recents.scans.count == 1)
    }

    @Test func importingNothingUsefulSaysWhy() async throws {
        let model = try await makeModel()
        model.importItems([try folder.folder("Empty")])
        #expect(await waitUntil { model.message != nil })
        #expect(model.message?.title == "No scans found")

        model.message = nil
        try folder.write(TestDicom.file(series: "6.6", modality: "SR"), to: "Disc/report.dcm")
        model.importItems([folder.url.appending(path: "Disc")])
        #expect(await waitUntil { model.message != nil })
        #expect(model.message?.title == "No scans could be opened")
        #expect(model.recents.scans.isEmpty)
    }

    @Test func importingAScanWithSomethingElseWarns() async throws {
        let model = try await makeModel()
        try folder.write(TestDicom.file(series: "4.4"), to: "Import/1.dcm")
        try folder.write(Data(), to: "Import/empty.dcm")
        model.importItems([folder.url.appending(path: "Import")])
        #expect(await waitUntil { model.message != nil })
        #expect(model.message?.title == "Opened with warnings")
        #expect(model.recents.scans.count == 1)
    }

    // MARK: - The list of scans

    @Test func addingScansWithoutOpeningThem() async throws {
        let model = try await makeModel()
        let chest = try dicomScan("Chest", series: "1.1")
        let liver = try dicomScan("Liver", series: "1.2")
        model.addAllToRecents([chest, liver])
        model.addAllToRecents([chest])
        #expect(model.recents.scans.count == 2)
        #expect(model.selectedID == nil)
    }

    @Test func renamingAScanShowsTheNewNameEverywhere() async throws {
        let model = try await makeModel()
        let chest = try dicomScan("Chest")
        model.addAllToRecents([chest])
        model.select(chest.id)
        model.rename(chest, to: "Before surgery")
        #expect(model.recents.scans.first?.name == "Before surgery")
        #expect(model.viewer.loadedScan?.name == "Before surgery")
    }

    @Test func removingTheShownScan() async throws {
        let model = try await makeModel()
        let chest = try dicomScan("Chest")
        model.addAllToRecents([chest])
        model.select(chest.id)
        model.removeFromRecents(chest)
        #expect(model.recents.scans.isEmpty)
        #expect(model.selectedID == nil)
        #expect(model.viewer.loadedScan == nil)
    }

    @Test func aScanBeingSentCanNotBeRemoved() async throws {
        let chest = try dicomScan("Chest")
        try await PretendServer.run({ _ in .json(#"{"id": "srv1"}"#, delay: 5) }) {
            let model = try await makeModel()
            model.addAllToRecents([chest])
            model.serverJobs.send(chest, to: ServerClient(baseURL: PretendServer.address), addons: [])
            model.removeFromRecents(chest)
            #expect(model.message?.title == "This scan is being sent to the server")
            #expect(model.recents.scans.count == 1)
            let job = try #require(model.serverJobs.jobs.first)
            #expect(model.serverJobs.cancelUpload(job))
            #expect(await waitUntil { model.serverJobs.jobs.isEmpty })
            model.removeFromRecents(chest)
            #expect(model.recents.scans.isEmpty)
        }
    }

    @Test func theOldestSegmentedScansAreForgottenPastTheLimit() async throws {
        let scans = try (0..<AppModel.maxKeptScans).map { index in
            let file = try folder.write(Data.pattern(400, seed: UInt8(index % 250)) + Data("\(index)".utf8), to: "many/\(index).nii")
            return Scan(name: "Scan \(index)", format: .nifti, modality: "", summary: "", imageFiles: [file], contentID: ScanContent.id(nifti: file))
        }
        let segmented = scans.prefix(3).enumerated().map { ServerJob.make(serverID: "srv\($0.offset)", state: .done, files: true, for: $0.element) }
        let model = try await makeModel(jobs: segmented)
        model.addAllToRecents(scans)
        #expect(model.recents.scans.count == AppModel.maxKeptScans)

        model.addAllToRecents([try dicomScan("Chest", series: "1.1"), try dicomScan("Liver", series: "1.2")])
        let listed = Set(model.recents.scans.map(\.id))
        #expect(listed.count == AppModel.maxKeptScans)
        #expect(!listed.contains(scans[0].id) && !listed.contains(scans[1].id)) // the two oldest segmented ones
        #expect(listed.contains(scans[2].id))
        #expect(listed.contains(scans[3].id)) // never segmented: never forgotten
    }

    // MARK: - Jobs

    @Test func droppingAJobForgetsItsScanUnlessToldNotTo() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        let liver = try dicomScan("Liver", series: "1.2")
        let head = try dicomScan("Head", series: "1.3")
        let chestJob = ServerJob.make(serverID: "a", state: .done, files: true, for: chest)
        let liverJob = ServerJob.make(serverID: "b", state: .done, files: true, for: liver)
        let headJob = ServerJob.make(serverID: "c", state: .done, files: true, for: head)
        let headAgain = ServerJob.make(serverID: "d", state: .failed("Server stopped"), for: head)
        let model = try await makeModel(jobs: [chestJob, liverJob, headJob, headAgain])
        model.addAllToRecents([chest, liver, head])
        model.select(chestJob.id)

        model.dropJob(chestJob)
        #expect(model.selectedID == nil)
        model.dropJob(liverJob, forgettingScan: false)
        model.dropJob(headJob) // another job is still for the head scan
        #expect(Set(model.recents.scans.map(\.id)) == [liver.id, head.id])
        #expect(model.serverJobs.jobs.map(\.serverID) == ["d"])
    }

    @Test func deletingAJobFromTheServerForgetsItsScan() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let requests = try await PretendServer.run({ request in
            request.method == "DELETE" ? .json("{}") : .notFound
        }) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.select(job.id)
            model.deleteJobFromServer(job)
            #expect(await waitUntil { model.serverJobs.jobs.isEmpty })
            #expect(model.selectedID == nil) // its files can't be deleted while they're shown
            #expect(model.recents.scans.isEmpty)
            #expect(model.undeletedJob == nil)
        }
        #expect(requests.contains { $0.method == "DELETE" && $0.url.path == "/records/srv1" })
    }

    @Test func aJobThatCanNotBeDeletedIsOfferedForRemovalFromTheList() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        try await PretendServer.run({ request in
            request.method == "DELETE" ? .json(#"{"detail": "The disk is full."}"#, status: 500) : .notFound
        }) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.deleteJobFromServer(job)
            #expect(await waitUntil { model.undeletedJob != nil })
            #expect(model.undeletedJob?.reason == "The disk is full.")
            #expect(model.undeletedJob?.job.id == job.id)
            #expect(model.serverJobs.jobs.count == 1)
        }
    }

    @Test func renamingAJob() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let renames = Shared(true)
        let name = Shared<String?>(nil)
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", _):
                guard renames.value else { return .notFound } // an older server
                name.value = (try? JSONDecoder().decode([String: String].self, from: request.body))?["name"]
                return .json("{}")
            case ("GET", "/records"):
                let named = name.value.map { #""name": "\#($0)", "# } ?? ""
                return .json(#"[{"id": "srv1", \#(named)"files": [{"id": "ct1", "file_type": "nifti"}]}]"#)
            default: return .notFound
            }
        }) {
            let model = try await makeModel(jobs: [job])
            model.select(job.id)
            model.renameJob(job, to: "Liver")
            #expect(await waitUntil { model.serverJobs.jobs.first?.name == "Liver" })
            #expect(model.viewer.loadedResult?.displayName == "Liver")

            renames.value = false
            model.renameJob(job, to: "Chest")
            #expect(await waitUntil { model.message != nil })
            #expect(model.message?.title == "Couldn't rename the job")
            #expect(model.message?.detail == "This server can't rename jobs. It may be an older version of the server.")
        }
    }

    @Test func resultsThatFailBecauseTheJobWasDeletedTakeItOffTheList() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        try await PretendServer.run({ request in request.url.path == "/records" ? .json("[]") : .notFound }) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.select(job.id)
            await model.resultsFailed(job)
            #expect(model.serverJobs.jobs.isEmpty)
            #expect(model.message?.title == "The server no longer has “CT · Chest”")
            #expect(model.message?.detail.hasSuffix("The scan is back under Unsegmented Scans, so you can send it again.") == true)
            #expect(model.selectedID == chest.id)
            #expect(model.recents.scans.count == 1)
        }
    }

    @Test func resultsThatFailWhileTheJobIsStillThereKeepIt() async throws {
        let job = ServerJob.make(state: .done, files: true, scanID: UUID())
        try await PretendServer.run({ request in
            request.url.path == "/records" ? .json(#"[{"id": "srv1", "files": [{"id": "ct1", "file_type": "nifti"}]}]"#) : .notFound
        }) {
            let model = try await makeModel(jobs: [job])
            model.select(job.id)
            await model.resultsFailed(job)
            #expect(model.serverJobs.jobs.count == 1)
            #expect(model.message == nil)
        }
    }

    // MARK: - Other windows

    @Test func changesMadeInAnotherWindowAreShown() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        var old = ServerJob.make(state: .failed("x"), for: chest)
        old.scanContentID = nil // sent before scans had content ids
        let model = try await makeModel(jobs: [old])
        model.addAllToRecents([chest])
        model.select(chest.id)

        // Renamed in another window (which shares the list).
        model.recents.rename(chest, to: "Renamed")
        model.listsChanged()
        #expect(model.viewer.loadedScan?.name == "Renamed")
        #expect(model.serverJobs.jobs.first?.scanContentID == chest.contentID)

        // Removed in another window.
        model.recents.remove(chest)
        model.listsChanged()
        #expect(model.selectedID == nil)
    }
}
