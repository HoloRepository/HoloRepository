import AppKit
import Foundation
import Testing
@testable import HoloRepository

/// The app's main steps, as a window does them: opening scans, showing them, sending them to be segmented,
/// and looking after the jobs. The viewer page runs for real; the server is the pretend one.
@MainActor
@Suite(.serialized, .stopsJobLists)
final class AppModelTests {
    let folder: TestFolder
    let other = URL(string: "http://127.0.0.1:59998")! // another server, where nothing answers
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

    @Test func openingAServerJobShowsItInSegmentedScans() async throws {
        let model = try await makeModel()
        let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv9", "name": "Liver Tan", "files": [{"id": "ct1", "file_type": "nifti"}]}"#.utf8))
        model.openServerRecord(record, on: PretendServer.address)
        #expect(model.serverJobs.jobs.count == 1)
        let job = try #require(model.serverJobs.jobs.first)
        #expect(job.hasResults)
        #expect(model.selectedID == job.id)
        #expect(model.selectedJob?.serverID == "srv9")
        model.select(nil)
        model.openServerRecord(record, on: PretendServer.address)
        #expect(model.serverJobs.jobs.count == 1)
        #expect(model.selectedID == job.id)
    }

    @Test func openingAServerJobSavedByANewerVersionSaysSo() async throws {
        let jobsFile = folder.url.appending(path: "server-jobs.json")
        try saveJobs([ServerJob.make(serverID: "srv9", state: .done, files: true)], to: jobsFile)
        var list = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: jobsFile)) as? [[String: Any]])
        list[0]["addons"] = ["future"]
        try JSONSerialization.data(withJSONObject: list).write(to: jobsFile)
        let model = try await makeModel()
        let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv9", "files": [{"id": "ct1", "file_type": "nifti"}]}"#.utf8))
        model.openServerRecord(record, on: PretendServer.address)
        #expect(model.serverJobs.jobs.isEmpty)
        #expect(model.selectedID == nil)
        #expect(model.message?.title == "This job is from a newer version of the app")
    }

    @Test func openingAServerJobWithoutAScanSaysSo() async throws {
        let model = try await makeModel()
        let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv9", "files": []}"#.utf8))
        model.openServerRecord(record, on: PretendServer.address)
        #expect(model.serverJobs.jobs.isEmpty)
        #expect(model.selectedID == nil)
        #expect(model.message?.title == "No results to show")
    }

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

    @Test func movingScansInOneSectionNeverMovesTheOther() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        let liver = try dicomScan("Liver", series: "1.2")
        let head = try dicomScan("Head", series: "1.3")
        let lung = try dicomScan("Lung", series: "1.4")
        let jobs = [
            ServerJob.make(serverID: "a", state: .done, files: true, for: liver),
            ServerJob.make(serverID: "b", state: .done, files: true, for: lung, server: other),
            ServerJob.make(serverID: "c", state: .failed("No CT"), for: head),
        ]
        let model = try await makeModel(jobs: jobs)
        model.addAllToRecents([chest, liver, head, lung])
        #expect(model.recents.scans.map(\.id) == [lung.id, head.id, liver.id, chest.id])
        #expect(model.unsegmentedScans.map(\.id) == [lung.id, head.id, chest.id])

        // Chest dragged to the top of Unsegmented Scans: the segmented Liver isn't listed there, and stays so.
        model.moveUnsegmentedScans(fromOffsets: [2], toOffset: 0)
        #expect(model.unsegmentedScans.map(\.id) == [chest.id, lung.id, head.id])
        #expect(model.serverJobs.jobs.map(\.id) == jobs.map(\.id))
        #expect(model.segmentedJob(for: liver)?.serverID == "a")
        // With the other server chosen in Settings, Liver is listed where it was among the others.
        model.serverAddress = { self.other.absoluteString }
        #expect(model.unsegmentedScans.map(\.id) == [chest.id, liver.id, head.id])
        model.serverAddress = { PretendServer.address.absoluteString }

        // A job dragged under Segmented Scans: no scan moves.
        model.serverJobs.move(fromOffsets: [0], toOffset: 3)
        #expect(model.serverJobs.jobs.map(\.serverID) == ["b", "c", "a"])
        #expect(model.unsegmentedScans.map(\.id) == [chest.id, lung.id, head.id])
        #expect(model.recents.scans.map(\.id) == [chest.id, lung.id, liver.id, head.id])

        // Chest dragged to the bottom, past the hidden Liver: Liver keeps its place.
        model.moveUnsegmentedScans(fromOffsets: [0], toOffset: 3)
        #expect(model.unsegmentedScans.map(\.id) == [lung.id, head.id, chest.id])
        #expect(model.recents.scans.map(\.id) == [lung.id, head.id, liver.id, chest.id])
    }

    @Test func aScanOpensItsNewestJobWhateverTheOrder() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        func job(_ serverID: String, sent: Date) -> ServerJob {
            ServerJob(id: UUID(), serverID: serverID, server: PretendServer.address, scanName: chest.name, scanID: chest.id,
                      scanContentID: chest.contentID, addons: [], sentAt: sent, state: .done,
                      resultFiles: [ServerClient.FileRecord(id: "ct1", fileType: "nifti", meshStyle: nil)])
        }
        let model = try await makeModel(jobs: [job("new", sent: .now), job("old", sent: .now - 3600)])
        model.addAllToRecents([chest])
        #expect(model.segmentedJob(for: chest)?.serverID == "new")
        // The older job dragged above the newer one.
        model.serverJobs.move(fromOffsets: [1], toOffset: 0)
        #expect(model.serverJobs.jobs.map(\.serverID) == ["old", "new"])
        #expect(model.segmentedJob(for: chest)?.serverID == "new")
        #expect(model.existingJob(for: chest)?.serverID == "new")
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

    @Test func showingResultsDoesNotMoveTheSelectionOnceTheUserHasMovedOn() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let lastAsked = Shared<ContinuousClock.Instant?>(nil)
        try await PretendServer.run({ request in
            guard request.url.path == "/records" else { return .notFound }
            lastAsked.value = .now
            return .json(#"[{"id": "srv1", "files": [{"id": "ct1", "file_type": "nifti"}]}]"#, delay: 0.3)
        }) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.select(chest.id)
            #expect(await waitUntil { lastAsked.value != nil }) // the list asked for at launch
            let launch = try #require(lastAsked.value)
            model.segmentSelectedScan()
            model.select(nil) // the user picks something else while the server is asked
            #expect(await waitUntil { lastAsked.value != launch })
            try await Task.sleep(until: try #require(lastAsked.value) + .milliseconds(500)) // its answer has arrived
            #expect(model.selectedID == nil)
            #expect(model.message == nil)
        }
    }

    @Test func openingAServerJobThisMacHasNotCaughtUpWithShowsItsResults() async throws {
        let model = try await makeModel(jobs: [ServerJob.make(serverID: "srv9", state: .inProgress, scanID: UUID())])
        let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv9", "files": [{"id": "ct1", "file_type": "nifti"}]}"#.utf8))
        model.openServerRecord(record, on: PretendServer.address)
        #expect(model.serverJobs.jobs.count == 1)
        #expect(model.selectedJob?.hasResults == true)
        #expect(model.viewer.loadedResult?.serverID == "srv9")
        model.serverJobs.jobs.forEach(model.serverJobs.remove)
    }

    @Test func segmentingAScanDeletedFromTheServerSendsItAgain() async throws {
        let chest = try dicomScan("Chest")
        try await PretendServer.run({ request in request.url.path == "/records" ? .json("[]") : .notFound }) {
            let model = try await makeModel(jobs: [ServerJob.make(state: .done, files: true, for: chest)])
            var gone: [String] = []
            model.serverJobs.recordChanged = { _, id, name in if name == nil { gone.append(id) } }
            model.addAllToRecents([chest])
            model.select(chest.id)
            model.segmentSelectedScan()
            #expect(await waitUntil { model.scanToSegment != nil })
            #expect(model.scanToSegment?.id == chest.id)
            #expect(model.serverJobs.jobs.isEmpty)
            #expect(gone == ["srv1"]) // and out of Browse Server's list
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
        let files = (1...3).map { moved.appending(path: "\($0).dcm") }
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

    @Test func scansFoundAgainByAddAllAreNotLeftOpen() async throws {
        let model = try await makeModel()
        let chest = try dicomScan("Chest", series: "1.1")
        model.addAllToRecents([chest])
        model.recents.setMissing(chest.id, true) // its drive was unplugged, say
        let found = try dicomScan("Copy", series: "1.1") // the same scan somewhere else
        model.addAllToRecents([found])
        #expect(model.recents.scans.count == 1)
        #expect(!model.recents.isMissing(chest.id))
        #expect(!model.recents.isOpen(chest.id)) // not shown, so not open
        model.select(chest.id)
        #expect(model.recents.isOpen(chest.id))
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

    @Test func aScansFilesAreClosedWhenAnotherIsShown() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        let head = try dicomScan("Head", series: "1.2")
        let model = try await makeModel()
        model.addAllToRecents([chest, head])
        #expect(!model.recents.isOpen(chest.id)) // listed, not opened
        model.select(chest.id)
        #expect(model.recents.isOpen(chest.id))
        model.select(head.id)
        #expect(!model.recents.isOpen(chest.id))
        #expect(model.recents.isOpen(head.id))
        model.select(nil)
        #expect(!model.recents.isOpen(head.id))
    }

    @Test func closingAWindowClosesItsScanUnlessAnotherWindowShowsIt() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        let model = try await makeModel()
        let other = AppModel(recents: model.recents, serverJobs: model.serverJobs) // a second window
        AppModel.windowOpened(model)
        AppModel.windowOpened(other)
        defer { AppModel.windowClosed(other) }
        model.addAllToRecents([chest])
        model.select(chest.id)
        other.select(chest.id)
        AppModel.windowClosed(model)
        #expect(model.recents.isOpen(chest.id)) // still shown in the other window
        #expect(!AppModel.openModels.contains { $0.value === model })

        AppModel.windowOpened(model)
        other.select(nil) // shown only in the first window now
        #expect(model.recents.isOpen(chest.id))
        AppModel.windowClosed(model)
        #expect(!model.recents.isOpen(chest.id))
    }

    @Test func aScanBeingSentKeepsItsFilesOpenUntilItIsSent() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        let head = try dicomScan("Head", series: "1.2")
        try await PretendServer.run({ request in
            switch request.url.path {
            case "/new-job": .json(#"{"id": "srv1"}"#, delay: 0.5)
            case "/job-status": .json(#"{"status": "in_queue"}"#)
            default: .notFound
            }
        }) {
            let model = try await makeModel()
            model.addAllToRecents([chest, head])
            model.select(chest.id)
            model.serverJobs.send(try #require(model.selectedScan), to: ServerClient(baseURL: PretendServer.address), addons: [])
            model.select(head.id)
            #expect(model.recents.isOpen(chest.id)) // still being read
            #expect(await waitUntil { model.serverJobs.jobs.first?.state == .inQueue })
            #expect(!model.recents.isOpen(chest.id))
            #expect(model.recents.isOpen(head.id))
            model.serverJobs.jobs.forEach(model.serverJobs.remove)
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
        let headAgain = ServerJob.make(serverID: "d", state: .inQueue, for: head)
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

    @Test func aFailedJobDoesNotKeepTheScanOfAJobRemoved() async throws {
        let chest = try dicomScan("Chest")
        let done = ServerJob.make(serverID: "a", state: .done, files: true, for: chest)
        let failedBefore = ServerJob.make(serverID: "b", state: .failed("The server couldn't segment this scan."), for: chest)
        let model = try await makeModel(jobs: [done, failedBefore])
        model.addAllToRecents([chest])
        model.dropJob(done)
        #expect(model.recents.scans.isEmpty) // not back under Unsegmented Scans
    }

    @Test func aJobRemovedFromTheListIsThisMacsAgainWhenOpenedFromBrowseServer() async throws {
        let chest = try dicomScan("Chest")
        var job = ServerJob.make(state: .done, files: true, for: chest)
        job.name = "Liver"
        let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv1", "name": "Liver", "files": [{"id": "ct1", "file_type": "nifti"}]}"#.utf8))
        let model = try await makeModel(jobs: [job])
        model.addAllToRecents([chest])
        model.dropJob(job)
        #expect(model.serverJobs.jobs.isEmpty)
        model.openServerRecord(record, on: PretendServer.address)
        let back = try #require(model.selectedJob)
        #expect(back.addedFromServer == nil) // so it can still be deleted from the server
        #expect(back.displayName == "Liver")
        #expect(model.existingJob(for: chest)?.id == back.id) // its scan, opened again, finds it
        #expect(SidebarView.removal(of: back) == .askHow)
    }

    @Test func removingAFailedJobKeepsItsScanToSendAgain() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        let liver = try dicomScan("Liver", series: "1.2")
        let neverSent = ServerJob.make(serverID: nil, state: .failed("Can't reach the server"), for: chest)
        let refused = ServerJob.make(serverID: "srv2", state: .failed("The server couldn't segment this scan."), for: liver)
        try await PretendServer.run({ request in request.method == "DELETE" ? .json("{}") : .notFound }) {
            let model = try await makeModel(jobs: [neverSent, refused])
            model.addAllToRecents([chest, liver])
            model.rename(try #require(model.recents.scan(withID: chest.id)), to: "Patient A chest")
            model.dropJob(neverSent)
            model.deleteJobFromServer(refused)
            #expect(await waitUntil { model.serverJobs.jobs.isEmpty })
            #expect(Set(model.unsegmentedScans.map(\.id)) == [chest.id, liver.id])
            #expect(model.recents.scan(withID: chest.id)?.name == "Patient A chest")
        }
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
            model.select(job.id)
            model.deleteJobFromServer(job)
            #expect(await waitUntil { model.undeletedJob != nil })
            #expect(model.undeletedJob?.reason == "The disk is full.")
            #expect(model.undeletedJob?.job.id == job.id)
            #expect(model.serverJobs.jobs.count == 1)
            #expect(model.selectedID == job.id) // its results are shown again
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

    @Test func renamingAJobDeletedOnTheServerTakesItOffTheList() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", _): .json(#"{"detail": "No record srv1.", "code": "record_not_found"}"#, status: 404)
            case ("GET", "/records"): .json("[]")
            default: .notFound
            }
        }) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.select(job.id)
            model.renameJob(job, to: "Liver")
            #expect(await waitUntil { model.message != nil })
            #expect(model.message?.title == "Couldn't rename the job")
            #expect(model.message?.detail == "The server no longer has this job. It may have been deleted from another computer. It has been taken off the list.")
            #expect(model.serverJobs.jobs.isEmpty)
            #expect(model.selectedID == nil)
            #expect(model.unsegmentedScans.map(\.id) == [chest.id]) // its scan can be sent again
        }
    }

    @Test func renamingAScanRenamesEveryJobItWasSentIn() async throws {
        let chest = try dicomScan("Chest")
        let other = ServerJob.make(serverID: "srv2", state: .done, files: true, scanID: UUID(), scanName: "CT · Head")
        let waiting = ServerJob.make(serverID: "srv1", state: .inQueue, for: chest)
        let earlier = ServerJob.make(serverID: "srv3", state: .done, files: true, for: chest)
        let neverSent = ServerJob.make(serverID: nil, state: .failed("Can't reach the server"), for: chest)
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", "/records/srv3"): .json("{}")
            case ("GET", "/job-status"): .json(#"{"status": "in_queue"}"#)
            default: .notFound
            }
        }) {
            let model = try await makeModel(jobs: [waiting, other, earlier, neverSent])
            model.addAllToRecents([chest])
            let listed = try #require(model.recents.scan(withID: chest.id))
            model.rename(listed, to: "Liver")
            let renamed = try #require(model.serverJobs.jobs.first { $0.id == waiting.id })
            #expect(renamed.displayName == "Liver")
            #expect(renamed.nameToSend == "Liver") // sent once it's done
            #expect(model.serverJobs.jobs.first { $0.id == neverSent.id }?.displayName == "Liver")
            // The finished one is renamed on the server, as Rename… on the job does.
            #expect(await waitUntil { model.serverJobs.jobs.first { $0.id == earlier.id }?.name == "Liver" })
            let untouched = try #require(model.serverJobs.jobs.first { $0.id == other.id })
            #expect(untouched.displayName == "CT · Head")
            #expect(untouched.nameToSend == nil)
            #expect(model.message == nil)
        }
        #expect(requests.filter { $0.method == "PATCH" }.map(\.url.path) == ["/records/srv3"])
    }

    /// Answers as a server holding one finished job, srv1, that keeps the name it is given. Its status says
    /// "in_progress" until `done` is set.
    private func serverKeepingNames(done: Shared<Bool> = Shared(true)) -> @Sendable (PretendServer.Request) -> PretendServer.Reply {
        let name = Shared<String?>(nil)
        return { request in
            switch (request.method, request.url.path) {
            case ("PATCH", "/records/srv1"):
                name.value = (try? JSONDecoder().decode([String: String].self, from: request.body))?["name"]
                return .json("{}")
            case ("GET", "/records"):
                let named = name.value.map { #""name": "\#($0)", "# } ?? ""
                return .json(#"[{"id": "srv1", \#(named)"files": [{"id": "ct1", "file_type": "nifti"}]}]"#)
            case ("GET", "/job-status"):
                return .json(done.value ? #"{"status": "done"}"# : #"{"status": "in_progress"}"#)
            default: return .notFound
            }
        }
    }

    @Test func renamingAFinishedJobRenamesItsScanToo() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let requests = try await PretendServer.run(serverKeepingNames()) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.renameJob(job, to: " Liver ")
            #expect(await waitUntil { model.recents.scan(withID: chest.id)?.name == "Liver" })
            #expect(model.serverJobs.jobs.first?.name == "Liver")
            #expect(model.serverJobs.jobs.first?.scanName == "Liver") // the panel's Scan says it too
            #expect(model.recents.scan(withID: chest.id)?.nameChosen == true)
            // Shown on its own, the scan has the same name.
            model.showOriginalScan(of: try #require(model.serverJobs.jobs.first))
            #expect(model.selectedScan?.name == "Liver")
            // And so it has once the job has gone, back under Unsegmented Scans.
            model.dropJob(try #require(model.serverJobs.jobs.first), forgettingScan: false)
            #expect(model.unsegmentedScans.map(\.name) == ["Liver"])
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 1)
    }

    @Test func aJobThatFinishedWhileItsRenameBoxWasOpenIsRenamedOnTheServer() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        var stale = job
        stale.state = .inProgress // as the box saw it when it opened
        let requests = try await PretendServer.run(serverKeepingNames()) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.renameJob(stale, to: "Liver")
            #expect(await waitUntil { model.serverJobs.jobs.first?.name == "Liver" })
            #expect(model.message == nil)
            #expect(model.recents.scan(withID: chest.id)?.name == "Liver")
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 1)
    }

    @Test func aScanRenamedWhileItsJobCanNotBeRenamedGivesTheJobTheNameLater() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let down = Shared(true)
        let names = serverKeepingNames()
        let requests = try await PretendServer.run({ request in
            if request.method == "PATCH" && down.value { return .json(#"{"detail": "Restarting."}"#, status: 503) }
            return names(request)
        }) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.rename(try #require(model.recents.scan(withID: chest.id)), to: "Liver")
            #expect(await waitUntil { model.message != nil })
            #expect(model.message?.title == "Couldn't rename the job")
            #expect(model.message?.detail.hasPrefix("“Liver” was renamed on this Mac, and its job will be renamed when the server answers.") == true)
            #expect(model.serverJobs.jobs.first?.nameToSend == "Liver")
            #expect(model.serverJobs.jobs.first?.displayName == "Liver") // shown everywhere while it waits
            down.value = false
            #expect(await waitUntil { model.serverJobs.jobs.first?.name == "Liver" && model.serverJobs.jobs.first?.nameToSend == nil })
        }
        #expect(requests.filter { $0.method == "PATCH" }.count >= 2)
    }

    @Test func aScanRenamedTwiceQuicklyKeepsTheNewerName() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let names = serverKeepingNames()
        let requests = try await PretendServer.run({ request in
            // The first name is slow, then fails as the server restarts; the second goes through at once.
            if request.method == "PATCH" && String(decoding: request.body, as: UTF8.self).contains("First") {
                return .json(#"{"detail": "Restarting."}"#, status: 503, delay: 0.3)
            }
            return names(request)
        }) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.rename(try #require(model.recents.scan(withID: chest.id)), to: "First")
            #expect(await waitUntil { PretendServer.requests.contains { $0.method == "PATCH" } })
            model.rename(try #require(model.recents.scan(withID: chest.id)), to: "Second")
            #expect(await waitUntil { model.serverJobs.jobs.first?.name == "Second" })
            try await Task.sleep(for: .milliseconds(500)) // the first one's answer has come, and checks have run
            #expect(model.serverJobs.jobs.first?.name == "Second")
            #expect(model.serverJobs.jobs.first?.nameToSend == nil)
            #expect(model.message == nil)
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 2)
    }

    @Test func aProblemAnsweredAfterItsWindowClosedIsShownInAnother() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        try await PretendServer.run({ request in
            switch request.method {
            case "PATCH": .json(#"{"detail": "Bad name."}"#, status: 422, delay: 0.3)
            case "DELETE": .json(#"{"detail": "The disk is full."}"#, status: 500, delay: 0.3)
            default: .notFound
            }
        }) {
            let model = try await makeModel(jobs: [job])
            let other = AppModel(recents: model.recents, serverJobs: model.serverJobs)
            AppModel.windowOpened(other)
            AppModel.windowOpened(model)
            let before = AppModel.frontmost
            defer {
                AppModel.windowClosed(other)
                AppModel.frontmost = before
            }
            model.renameJob(job, to: "Liver")
            model.deleteJobFromServer(job)
            AppModel.windowClosed(model)
            AppModel.frontmost = other // the window in front now
            #expect(await waitUntil { other.message != nil && other.undeletedJob != nil })
            #expect(other.message?.detail == "Bad name.")
            #expect(other.undeletedJob?.reason == "The disk is full.")
        }
    }

    @Test func aProblemAnsweredWithNoWindowOpenIsShownInTheNextOne() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        try await PretendServer.run({ request in
            switch request.method {
            case "PATCH": .json(#"{"detail": "Bad name."}"#, status: 422, delay: 0.3)
            case "DELETE": .json(#"{"detail": "The disk is full."}"#, status: 500, delay: 0.3)
            default: .notFound
            }
        }) {
            let model = try await makeModel(jobs: [job])
            // No main window open (the tests' own host window is set aside meanwhile).
            let (openBefore, frontBefore) = (AppModel.openModels, AppModel.frontmost)
            AppModel.openModels = []
            AppModel.frontmost = nil
            defer {
                AppModel.openModels = openBefore
                AppModel.frontmost = frontBefore
                AppModel.messagesForNextWindow = []
                AppModel.undeletedJobsForNextWindow = []
            }
            AppModel.windowOpened(model)
            model.renameJob(job, to: "Liver")
            model.deleteJobFromServer(job)
            AppModel.windowClosed(model)
            #expect(await waitUntil { AppModel.messagesForNextWindow.count == 1 && AppModel.undeletedJobsForNextWindow.count == 1 })
            let next = AppModel(recents: model.recents, serverJobs: model.serverJobs)
            next.showWaitingMessage()
            #expect(next.message?.detail == "Bad name.")
            next.showWaitingMessage() // nothing more while it is on show
            #expect(next.undeletedJob == nil)
            next.message = nil
            next.showWaitingMessage()
            #expect(next.undeletedJob?.reason == "The disk is full.")
            #expect(AppModel.messagesForNextWindow.isEmpty && AppModel.undeletedJobsForNextWindow.isEmpty)
        }
    }

    @Test func aJobFoundGoneLeavesBrowseServersList() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let renamed = ServerJob.make(serverID: "srv2", state: .done, files: true, scanID: UUID())
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("GET", "/records"): .json("[]")
            case ("PATCH", _): .json(#"{"detail": "No record srv2.", "code": "record_not_found"}"#, status: 404)
            default: .notFound
            }
        }) {
            let model = try await makeModel(jobs: [job, renamed])
            var gone: [String] = []
            model.serverJobs.recordChanged = { _, id, name in if name == nil { gone.append(id) } }
            model.addAllToRecents([chest])
            model.select(job.id)
            await model.resultsFailed(job)
            model.renameJob(renamed, to: "Liver")
            #expect(await waitUntil { model.serverJobs.jobs.isEmpty })
            #expect(gone == ["srv1", "srv2"])
        }
    }

    @Test func aFinishedJobTheServerNoLongerHasIsTakenOffTheListAndSaysSo() async throws {
        let chest = try dicomScan("Chest")
        var job = ServerJob.make(state: .done, files: true, for: chest)
        job.nameToSend = "Liver" // so it is still checked on
        let deleted = Shared(false)
        try await PretendServer.run({ request in
            guard deleted.value else { return .json(#"{"detail": "Busy"}"#, status: 503) }
            return request.url.path == "/job-status" ? .json(#"{"detail": "No job srv1.", "code": "job_not_found"}"#, status: 404) : .notFound
        }) {
            let model = try await makeModel(jobs: [job])
            let before = AppModel.frontmost
            AppModel.frontmost = model // told in the window in front
            defer { AppModel.frontmost = before }
            deleted.value = true
            model.addAllToRecents([chest])
            #expect(await waitUntil { model.message != nil })
            #expect(model.serverJobs.jobs.isEmpty)
            #expect(model.message?.title == "The server no longer has “Liver”")
            #expect(model.message?.detail == ServerJobs.goneMessage + " It has been taken off the list.")
            #expect(model.unsegmentedScans.map(\.id) == [chest.id]) // to send again
        }
    }

    @Test func jobsOpenedFromBrowseServerBeforeAWindowIsThereAreAllShown() async throws {
        let model = try await makeModel()
        let files = #"[{"id": "ct1", "file_type": "nifti"}]"#
        for id in ["srv1", "srv2"] {
            let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "\#(id)", "files": \#(files)}"#.utf8))
            AppModel.recordsToOpenInNextWindow.append((record, PretendServer.address))
        }
        model.openWaitingRecords()
        #expect(Set(model.serverJobs.jobs.compactMap(\.serverID)) == ["srv1", "srv2"])
        #expect(AppModel.recordsToOpenInNextWindow.isEmpty)
    }

    @Test func aNameTheServerRefusesForAScansJobIsNotTriedAgain() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let names = serverKeepingNames()
        let requests = try await PretendServer.run({ request in
            request.method == "PATCH" ? .json(#"{"detail": "Bad name."}"#, status: 422) : names(request)
        }) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.rename(try #require(model.recents.scan(withID: chest.id)), to: "Liver")
            #expect(await waitUntil { model.message != nil })
            #expect(model.message?.title == "Couldn't rename the job")
            #expect(model.message?.detail == "Bad name.") // no promise of a later rename
            #expect(model.serverJobs.jobs.first?.nameToSend == nil)
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 1)
    }

    @Test func renamingAJobRemovedWhileItsRenameBoxWasOpenDoesNothing() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let requests = try await PretendServer.run(serverKeepingNames()) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.dropJob(job, forgettingScan: false) // removed in another window, say
            model.renameJob(job, to: "Liver")
            try await Task.sleep(for: .milliseconds(100))
            #expect(model.message == nil)
            #expect(model.serverJobs.jobs.isEmpty)
            #expect(model.recents.scan(withID: chest.id)?.name == "CT · Chest")
        }
        #expect(!requests.contains { $0.method == "PATCH" })
    }

    @Test func renamingAScanRenamesItsJobsOnOtherServersWhenTheyAnswer() async throws {
        let chest = try dicomScan("Chest")
        let here = ServerJob.make(state: .done, files: true, for: chest)
        let elsewhere = ServerJob.make(serverID: "srv2", state: .done, files: true, for: chest, server: other)
        let requests = try await PretendServer.run(serverKeepingNames()) {
            let model = try await makeModel(jobs: [here, elsewhere])
            model.addAllToRecents([chest])
            model.rename(try #require(model.recents.scan(withID: chest.id)), to: "Liver")
            #expect(await waitUntil { model.serverJobs.jobs.first { $0.id == here.id }?.name == "Liver" })
            // The other server (which doesn't answer) isn't asked now: the name waits for it, and nothing is said.
            let waiting = try #require(model.serverJobs.jobs.first { $0.id == elsewhere.id })
            #expect(waiting.nameToSend == "Liver")
            #expect(waiting.displayName == "Liver")
            try await Task.sleep(for: .milliseconds(200))
            #expect(model.message == nil)
            #expect(model.serverJobs.jobs.count == 2)
            // Renamed on its own, a job on another server says which server couldn't rename it.
            model.renameJob(waiting, to: "Head")
            #expect(await waitUntil { model.message != nil })
            #expect(model.message?.title == "Couldn't rename the job on 127.0.0.1:59998")
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 1)
    }

    @Test func renamingAJobToItsScansOwnNameChoosesIt() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let waiting = ServerJob.make(serverID: "srv2", state: .inQueue, for: chest)
        try await PretendServer.run(serverKeepingNames(done: Shared(false))) {
            let model = try await makeModel(jobs: [job, waiting])
            model.addAllToRecents([chest])
            model.renameJob(job, to: "CT · Chest") // the name the app gave the scan
            #expect(await waitUntil { model.recents.scan(withID: chest.id)?.nameChosen == true })
            #expect(model.serverJobs.jobs.first { $0.id == waiting.id }?.nameToSend == "CT · Chest")
        }
    }

    @Test func renamingARunningJobSendsTheNameOnceItIsDone() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .inProgress, for: chest)
        let done = Shared(false)
        let requests = try await PretendServer.run(serverKeepingNames(done: done)) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.renameJob(job, to: "Liver")
            #expect(model.serverJobs.jobs.first?.displayName == "Liver")
            #expect(model.serverJobs.jobs.first?.nameToSend == "Liver")
            #expect(model.recents.scan(withID: chest.id)?.name == "Liver")
            try await Task.sleep(for: .milliseconds(100))
            #expect(!PretendServer.requests.contains { $0.method == "PATCH" }) // not on the server yet
            done.value = true
            #expect(await waitUntil { model.serverJobs.jobs.first?.name == "Liver" && model.serverJobs.jobs.first?.nameToSend == nil })
        }
        let renames = requests.filter { $0.method == "PATCH" }
        #expect(renames.count == 1)
        #expect(String(decoding: renames.first?.body ?? Data(), as: UTF8.self) == #"{"name":"Liver"}"#)
    }

    @Test func renamingAJobTheServerNeverGotRenamesItOnlyInTheApp() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(serverID: nil, state: .failed("Can't reach the server"), for: chest)
        let requests = try await PretendServer.run(serverKeepingNames()) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.renameJob(job, to: "Liver")
            #expect(model.serverJobs.jobs.first?.displayName == "Liver")
            #expect(model.serverJobs.jobs.first?.nameToSend == nil)
            #expect(model.unsegmentedScans.map(\.name) == ["Liver"])
            model.renameJob(job, to: String(repeating: "a", count: ServerJobs.maxNameLength + 1))
            #expect(model.message?.title == "Couldn't rename the job")
            #expect(model.serverJobs.jobs.first?.displayName == "Liver")
        }
        #expect(!requests.contains { $0.method == "PATCH" })
    }

    @Test func renamingAJobFromAnotherComputerRenamesItOnTheServer() async throws {
        var job = ServerJob.make(state: .done, files: true, scanID: UUID(), scanName: "Liver Tan")
        job.addedFromServer = true
        let requests = try await PretendServer.run(serverKeepingNames()) {
            let model = try await makeModel(jobs: [job])
            model.renameJob(job, to: "Liver")
            #expect(await waitUntil { model.serverJobs.jobs.first?.name == "Liver" })
            #expect(model.recents.scans.isEmpty)
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 1)
    }

    @Test func removingAFinishedJobFromTheListDoesNotAskTheServer() async throws {
        let chest = try dicomScan("Chest")
        let job = ServerJob.make(state: .done, files: true, for: chest)
        let requests = try await PretendServer.run(serverKeepingNames()) {
            let model = try await makeModel(jobs: [job])
            model.addAllToRecents([chest])
            model.select(job.id)
            model.dropJob(job)
            #expect(model.serverJobs.jobs.isEmpty)
            #expect(model.recents.scans.isEmpty) // its scan goes with it; its files are left alone
            #expect(model.selectedID == nil)
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!requests.contains { $0.method == "DELETE" })
        #expect(FileManager.default.fileExists(atPath: chest.imageFiles[0].path))
    }

    @Test func aJobFromAnotherComputerCanNotBeDeletedFromTheServer() async throws {
        var job = ServerJob.make(state: .done, files: true, scanID: UUID(), scanName: "Liver Tan")
        job.addedFromServer = true
        let requests = try await PretendServer.run({ request in request.method == "DELETE" ? .json("{}") : .notFound }) {
            let model = try await makeModel(jobs: [job])
            model.select(job.id)
            model.deleteJobFromServer(job)
            #expect(await waitUntil { model.undeletedJob != nil })
            #expect(model.undeletedJob?.reason == ServerJobs.notYoursMessage)
            #expect(model.serverJobs.jobs.count == 1)
            #expect(model.selectedID == job.id)
        }
        #expect(!requests.contains { $0.method == "DELETE" })
    }

    @Test func renamingAScanToItsOwnNameSendsNoNickname() async throws {
        let chest = try dicomScan("Chest")
        let waiting = ServerJob.make(serverID: "srv1", state: .inQueue, for: chest)
        let model = try await makeModel(jobs: [waiting])
        model.addAllToRecents([chest])
        let listed = try #require(model.recents.scan(withID: chest.id))
        model.rename(listed, to: listed.name)
        #expect(model.recents.scan(withID: chest.id)?.nameChosen == false)
        #expect(model.serverJobs.jobs.first { $0.id == waiting.id }?.nameToSend == nil)
    }

    @Test func aScanNameTheServerWouldRefuseIsNotAccepted() async throws {
        let chest = try dicomScan("Chest")
        let model = try await makeModel()
        model.addAllToRecents([chest])
        let listed = try #require(model.recents.scan(withID: chest.id))
        model.rename(listed, to: String(repeating: "a", count: ServerJobs.maxNameLength + 1))
        #expect(model.message?.title == "Couldn't rename the scan")
        #expect(model.message?.detail == "The name is too long. Use at most \(ServerJobs.maxNameLength) characters.")
        #expect(model.recents.scan(withID: chest.id)?.name == listed.name)
        model.message = nil
        model.rename(listed, to: String(repeating: "a", count: ServerJobs.maxNameLength))
        #expect(model.message == nil)
        #expect(model.recents.scan(withID: chest.id)?.name.count == ServerJobs.maxNameLength)
        // Counted as the server counts: 60 flags are 120 characters there.
        model.rename(listed, to: String(repeating: "🇬🇧", count: 60))
        #expect(model.message?.title == "Couldn't rename the scan")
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

    @Test func aJobCanBeSelectedBeforeItHasResultsAndShowsThemOnceItHas() async throws {
        let waiting = ServerJob.make(serverID: "srv1", state: .inProgress, scanID: UUID())
        let done = Shared(false)
        try await PretendServer.run({ request in
            switch request.url.path {
            case "/job-status": .json(done.value ? #"{"status": "done"}"# : #"{"status": "in_progress"}"#)
            case "/records": .json(#"[{"id": "srv1", "files": [{"id": "ct1", "file_type": "nifti"}]}]"#)
            default: .notFound
            }
        }) {
            let model = try await makeModel(jobs: [waiting])
            model.select(waiting.id)
            #expect(model.selectedJob?.id == waiting.id)
            #expect(model.viewer.loadedResult == nil)
            done.value = true
            #expect(await waitUntil { model.serverJobs.jobs.first?.hasResults == true })
            model.listsChanged() // as the window does when the list changes
            #expect(model.viewer.loadedResult?.id == waiting.id)
        }
    }

    @Test func theFileMenuSaysShowResultsForASegmentedScan() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        let liver = try dicomScan("Liver", series: "1.2")
        let model = try await makeModel(jobs: [ServerJob.make(state: .done, files: true, for: chest)])
        model.addAllToRecents([chest, liver])
        model.select(liver.id)
        #expect(model.segmentTitle == "Segment on Server…")
        model.showOriginalScan(of: try #require(model.serverJobs.jobs.first))
        #expect(model.selectedID == chest.id)
        #expect(model.segmentTitle == "Show Results")
    }

    // MARK: - The Segment on Server sheet

    @Test func sendingFromTheSheetOpensTheScansFilesAgain() async throws {
        let chest = try dicomScan("Chest", series: "1.1")
        let head = try dicomScan("Head", series: "1.2")
        try await PretendServer.run({ request in
            switch request.url.path {
            case "/new-job": .json(#"{"id": "srv1"}"#, delay: 0.3)
            case "/job-status": .json(#"{"status": "in_queue"}"#)
            default: .notFound
            }
        }) {
            let model = try await makeModel()
            model.addAllToRecents([chest, head])
            model.select(chest.id)
            model.segmentSelectedScan()
            let sheet = try #require(model.scanToSegment)
            model.select(head.id) // the selection changes behind the sheet (Browse Server, say)
            #expect(!model.recents.isOpen(chest.id))
            model.recents.rename(sheet, to: "Renamed meanwhile")
            model.send(sheet, to: ServerClient(baseURL: PretendServer.address), addons: [])
            #expect(model.recents.isOpen(chest.id)) // readable while it is sent
            #expect(model.serverJobs.jobs.first?.scanName == "Renamed meanwhile")
            #expect(await waitUntil { model.serverJobs.jobs.first?.state == .inQueue })
            #expect(!model.recents.isOpen(chest.id))
            model.serverJobs.jobs.forEach(model.serverJobs.remove)
        }
    }

    @Test func theSheetDoesNotSendAScanSentFromAnotherWindowMeanwhile() async throws {
        let chest = try dicomScan("Chest")
        try await PretendServer.run({ _ in .json(#"{"id": "srv1"}"#, delay: 5) }) {
            let model = try await makeModel()
            model.addAllToRecents([chest])
            model.select(chest.id)
            model.segmentSelectedScan()
            let sheet = try #require(model.scanToSegment)
            // Sent from another window while this sheet was open.
            let other = AppModel(recents: model.recents, serverJobs: model.serverJobs)
            other.serverAddress = model.serverAddress
            other.send(sheet, to: ServerClient(baseURL: PretendServer.address), addons: [])
            #expect(model.serverJobs.jobs.count == 1)
            model.send(sheet, to: ServerClient(baseURL: PretendServer.address), addons: [])
            #expect(model.serverJobs.jobs.count == 1)
            #expect(model.message?.title == "This scan is already being segmented")
            model.serverJobs.jobs.forEach(model.serverJobs.remove)
        }
    }

    @Test func theSheetClosesAndSendsNothingOnceItsScanIsRemoved() async throws {
        let chest = try dicomScan("Chest")
        let model = try await makeModel()
        model.addAllToRecents([chest])
        model.select(chest.id)
        model.segmentSelectedScan()
        let sheet = try #require(model.scanToSegment)
        model.recents.remove(chest) // in another window
        model.listsChanged()
        #expect(model.scanToSegment == nil)
        model.send(sheet, to: ServerClient(baseURL: PretendServer.address), addons: [])
        #expect(model.serverJobs.jobs.isEmpty)
        #expect(model.message?.title == "The scan wasn't sent")
    }

    // MARK: - Other windows

    @Test func browseServerOpensJobsInTheWindowInFrontLast() async throws {
        let model = try await makeModel()
        let other = AppModel(recents: model.recents, serverJobs: model.serverJobs)
        AppModel.windowOpened(model)
        AppModel.windowOpened(other)
        defer {
            AppModel.windowClosed(model)
            AppModel.windowClosed(other)
        }
        AppModel.frontmost = model
        #expect(AppModel.browseTarget === model)
        AppModel.windowClosed(model) // no longer in front: the last one opened that is still open
        #expect(AppModel.frontmost == nil)
        #expect(AppModel.browseTarget === other)
        AppModel.windowOpened(model)
        AppModel.windowOpened(model) // counted once
        #expect(AppModel.openModels.filter { $0.value === model }.count == 1)
    }

    @Test func aWindowThatIsGoneIsNotOpenedIn() async throws {
        let model = try await makeModel()
        do {
            let gone = AppModel(recents: model.recents, serverJobs: model.serverJobs)
            AppModel.windowOpened(gone)
        }
        let before = AppModel.frontmost
        AppModel.frontmost = nil
        defer { AppModel.frontmost = before }
        #expect(AppModel.openModels.contains { $0.value == nil })
        _ = AppModel.browseTarget
        #expect(AppModel.openModels.allSatisfy { $0.value != nil }) // dropped once it was gone
    }

    @Test func quittingAsksOnlyWhileScansAreBeingSent() {
        // The decision on its own, so no test can ever show the real alert.
        var asked: [Int] = []
        #expect(AppDelegate.terminateReply(sending: 0) { asked.append($0); return false } == .terminateNow)
        #expect(asked.isEmpty)
        #expect(AppDelegate.terminateReply(sending: 2) { asked.append($0); return false } == .terminateCancel)
        #expect(AppDelegate.terminateReply(sending: 1) { asked.append($0); return true } == .terminateNow)
        #expect(asked == [2, 1])
    }

    @Test func aDoneJobOnAnotherServerKeepsItsScanWhenRemoved() async throws {
        let chest = try dicomScan("Chest")
        let elsewhere = ServerJob.make(serverID: "srv1", state: .done, files: true, for: chest, server: other)
        let model = try await makeModel(jobs: [elsewhere])
        model.addAllToRecents([chest])
        #expect(model.unsegmentedScans.map(\.id) == [chest.id]) // listed: its job isn't on the server in Settings
        model.dropJob(elsewhere)
        #expect(model.recents.scans.map(\.id) == [chest.id])
    }

    @Test func aScanWhoseFilesCanNotAllBeFoundIsNotSentAndNotLeftOpen() async throws {
        let model = try await makeModel()
        let chest = try dicomScan("Chest", series: "1.1")
        model.addAllToRecents([chest])
        // One bookmarked file's place can't be found (its drive was unplugged, say): only some locations resolve.
        let listed = try #require(model.recents.scan(withID: chest.id))
        try FileManager.default.removeItem(at: listed.imageFiles[0].deletingLastPathComponent())
        model.send(listed, to: ServerClient(baseURL: PretendServer.address), addons: [])
        #expect(model.serverJobs.jobs.isEmpty)
        #expect(model.message?.title == "The scan wasn't sent")
        #expect(!model.recents.isOpen(chest.id))
    }

    @Test func aJobNotFinishedYetSaysWhatItIsDoing() {
        #expect(JobStatusView.title(for: ServerJob.make(serverID: nil, state: .uploading(progress: 0.5))) == "Sending to the server")
        #expect(JobStatusView.title(for: ServerJob.make(state: .inQueue)) == "Waiting in the server's queue")
        #expect(JobStatusView.title(for: ServerJob.make(state: .inProgress)) == "Being segmented")
        #expect(JobStatusView.title(for: ServerJob.make(state: .failed("x"))) == "Couldn't be segmented")
        #expect(JobStatusView.title(for: ServerJob.make(state: .done)) == "Getting the results")
    }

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
