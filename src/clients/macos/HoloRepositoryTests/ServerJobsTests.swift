import Foundation
import Testing
@testable import HoloRepository

/// The list of jobs sent to the server: sending, following each job until it is done, and what happens when
/// the server fails, forgets a job or stops answering.
@MainActor
@Suite(.serialized)
struct ServerJobsTests {
    let folder: TestFolder
    let store: URL
    let client = ServerClient(baseURL: PretendServer.address)

    init() throws {
        ServerJobs.stopTestLists()
        ServerJobs.useTestTimings()
        folder = try TestFolder()
        store = folder.url.appending(path: "server-jobs.json")
    }

    /// A finished job's files on the server: the CT, its label map and a textured model.
    nonisolated static let files = #"[{"id": "ct1", "file_type": "nifti"}, {"id": "lab1", "file_type": "nifti_segmented"}, {"id": "mesh1", "file_type": "mz3", "mesh_style": "textured"}]"#

    private func niftiScan() throws -> Scan {
        let file = try folder.write(Data.pattern(4000), to: "scan.nii.gz")
        return Scan(name: "CT · Chest", format: .nifti, modality: "CT", summary: "", imageFiles: [file])
    }

    /// Saves a list as if the app had made it earlier.
    private func save(_ jobs: [ServerJob]) throws {
        try saveJobs(jobs, to: store)
    }

    private func saved() throws -> [ServerJob] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([ServerJob].self, from: Data(contentsOf: store))
    }

    private func statusRequests(for serverID: String? = nil) -> Int {
        PretendServer.requests.filter {
            $0.url.path == "/job-status" && (serverID == nil || $0.url.query == "job_id=\(serverID!)")
        }.count
    }

    /// Takes every job off the list, so nothing is still checked on once the test is over.
    private func stopFollowing(_ jobs: ServerJobs) {
        for job in jobs.jobs { jobs.remove(job) }
    }

    // MARK: - Sending and following a job

    @Test func aSentScanIsFollowedUntilItsResultsAreReady() async throws {
        let status = Shared(#"{"status": "in_queue", "queue_position": 2, "eta_seconds": 90}"#)
        let requests = try await PretendServer.run({ request in
            switch request.url.path {
            case "/new-job": .json(#"{"id": "srv1"}"#)
            case "/job-status": .json(status.value)
            case "/records": .json(#"[{"id": "srv1", "name": "Chest", "files": \#(Self.files)}]"#)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            jobs.send(try niftiScan(), to: client, addons: [.liver])
            let sent = try #require(jobs.jobs.first)
            #expect(sent.state == .uploading(progress: 0))
            #expect(sent.scanName == "CT · Chest")
            #expect(jobs.uploadsInProgress == 1)
            #expect(jobs.hasActiveJobs)

            #expect(await waitUntil { jobs.jobs.first?.state == .inQueue })
            let waiting = try #require(jobs.jobs.first)
            #expect(waiting.serverID == "srv1")
            #expect(waiting.jobsAhead == 2)
            #expect(waiting.secondsLeft == 90)
            #expect(waiting.estimateTime != nil)
            #expect(jobs.uploadsInProgress == 0)

            status.value = #"{"status": "in_progress", "eta_seconds": 30}"#
            #expect(await waitUntil { jobs.jobs.first?.state == .inProgress })
            #expect(jobs.jobs.first?.secondsLeft == 30)

            status.value = #"{"status": "done"}"#
            #expect(await waitUntil { jobs.jobs.first?.hasResults == true })
            let done = try #require(jobs.jobs.first)
            #expect(done.name == "Chest")
            #expect(done.resultFiles.map(\.id) == ["ct1", "lab1", "mesh1"])
            #expect(!jobs.hasActiveJobs)

            // Done: the server isn't asked about it any more.
            let asked = statusRequests()
            try await Task.sleep(for: .milliseconds(150))
            #expect(statusRequests() == asked)

            let reopened = ServerJobs.forTest(store)
            let kept = try #require(reopened.jobs.first)
            #expect(reopened.jobs.count == 1)
            #expect(kept.id == done.id)
            #expect(kept.serverID == "srv1")
            #expect(kept.state == .done)
            #expect(kept.addons == [.liver])
            #expect(kept.resultFiles == done.resultFiles)
        }
        let upload = try #require(requests.first { $0.url.path == "/new-job" })
        #expect(upload.method == "POST")
        let form = String(decoding: upload.body, as: UTF8.self)
        #expect(form.contains("nv-segment-ct"))
        #expect(form.contains("liver"))
        #expect(requests.filter { $0.url.path == "/new-job" }.count == 1)
    }

    @Test func anUploadTheServerRefusesFailsWithItsReason() async throws {
        try await PretendServer.run({ request in
            request.url.path == "/new-job" ? .json(#"{"detail": "The file isn't a CT scan."}"#, status: 400) : .notFound
        }) {
            let jobs = ServerJobs.forTest(store)
            jobs.send(try niftiScan(), to: client, addons: [])
            #expect(await waitUntil { jobs.jobs.first?.isActive == false })
            #expect(jobs.jobs.first?.state == .failed("The file isn't a CT scan."))
            #expect(jobs.jobs.first?.serverID == nil)
            #expect(try saved().first?.state == .failed("The file isn't a CT scan."))
        }
    }

    @Test func anUploadToAServerThatIsOffFails() async throws {
        let jobs = ServerJobs.forTest(store)
        let nobody = ServerClient(baseURL: URL(string: "http://127.0.0.1:59998")!) // nothing answers there
        jobs.send(try niftiScan(), to: nobody, addons: [])
        #expect(await waitUntil { jobs.jobs.first?.isActive == false })
        #expect(jobs.jobs.first?.state == .failed("Can't reach the server at http://127.0.0.1:59998. Check that it's running, and that the address in Settings is right."))
    }

    @Test func anUploadThatIsStoppedIsTakenOffTheList() async throws {
        try await PretendServer.run({ _ in .json(#"{"id": "srv1"}"#, delay: 5) }) {
            let jobs = ServerJobs.forTest(store)
            jobs.send(try niftiScan(), to: client, addons: [])
            let job = try #require(jobs.jobs.first)
            #expect(await waitUntil { PretendServer.requests.contains { $0.url.path == "/new-job" } })
            #expect(jobs.cancelUpload(job))
            #expect(await waitUntil { jobs.jobs.isEmpty })
        }
    }

    @Test func uploadsStillRunningAreNotSaved() async throws {
        let earlier = ServerJob.make(serverID: "old", state: .failed("Earlier"))
        try save([earlier])
        try await PretendServer.run({ _ in .json(#"{"id": "srv1"}"#, delay: 5) }) {
            let jobs = ServerJobs.forTest(store)
            jobs.send(try niftiScan(), to: client, addons: [])
            #expect(jobs.jobs.count == 2)
            jobs.remove(earlier) // saves the list
            #expect(try saved().isEmpty)
            stopFollowing(jobs)
        }
    }

    // MARK: - Jobs that fail

    @Test func aJobTheServerCantSegmentFailsWithItsReason() async throws {
        try save([ServerJob.make(serverID: "srv1", state: .inQueue), ServerJob.make(serverID: "srv2", state: .inProgress)])
        try await PretendServer.run({ request in
            switch request.url.query {
            case "job_id=srv1": .json(#"{"status": "error", "msg": "The scan has no CT in it."}"#)
            case "job_id=srv2": .json(#"{"status": "error"}"#)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { !jobs.hasActiveJobs })
            #expect(jobs.jobs.map(\.state) == [.failed("The scan has no CT in it."), .failed("The server couldn't segment this scan.")])
            #expect(await waitUntil { (try? saved().map(\.state)) == jobs.jobs.map(\.state) })
        }
    }

    @Test func aJobTheServerNoLongerHasFails() async throws {
        try save([ServerJob.make(serverID: "srv1", state: .inQueue), ServerJob.make(serverID: "srv2", state: .inQueue)])
        try await PretendServer.run({ request in
            switch request.url.query {
            case "job_id=srv1": .json(#"{"detail": "No job srv1."}"#, status: 404)
            // Something else answering at the server's address: only a passing problem.
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { jobs.jobs[0].isActive == false && jobs.jobs[1].problem != nil })
            #expect(jobs.jobs[0].state == .failed("The server no longer has this job. Its data may have been cleared."))
            #expect(jobs.jobs[1].state == .inQueue)
            #expect(jobs.jobs[1].problem == "Not Found")
            stopFollowing(jobs)
        }
    }

    @Test func aServerThatStopsAnsweringIsAskedLessOftenUntilItIsBack() async throws {
        try save([ServerJob.make(serverID: "srv1", state: .inQueue)])
        let up = Shared(true)
        try await PretendServer.run({ _ in
            up.value ? .json(#"{"status": "in_progress"}"#) : .json(#"{"detail": "Restarting"}"#, status: 503)
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { jobs.jobs.first?.state == .inProgress })

            up.value = false
            #expect(await waitUntil { jobs.jobs.first?.problem == "Restarting" })
            #expect(jobs.jobs.first?.state == .inProgress) // still running, as far as the app knows
            let before = statusRequests()
            try await Task.sleep(for: .milliseconds(600))
            // Every 20 ms would be 30 asks; waiting longer after each failure (40, 80, 160, then 200 ms) is about 5.
            #expect(statusRequests() - before <= 8)

            up.value = true
            #expect(await waitUntil { jobs.jobs.first?.problem == nil })
            #expect(jobs.jobs.first?.state == .inProgress)
            stopFollowing(jobs)
        }
    }

    @Test func resultsThatCouldNotBeListedAreAskedForAgain() async throws {
        try save([ServerJob.make(serverID: "srv1", state: .inProgress)])
        let listed = Shared(false)
        try await PretendServer.run({ request in
            switch request.url.path {
            case "/job-status": .json(#"{"status": "done"}"#)
            case "/records": listed.value ? .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#) : .json("{}", status: 500)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { jobs.jobs.first?.state == .done })
            #expect(jobs.jobs.first?.needsResults == true)
            #expect(jobs.jobs.first?.hasResults == false)

            listed.value = true
            #expect(await waitUntil { jobs.jobs.first?.hasResults == true })
            #expect(await waitUntil { (try? saved().first?.resultFiles.count) == 3 })
        }
    }

    @Test func jobsFinishingTogetherShareOneListOfResults() async throws {
        try save([ServerJob.make(serverID: "srv1", state: .inProgress), ServerJob.make(serverID: "srv2", state: .inProgress)])
        let requests = try await PretendServer.run({ request in
            switch request.url.path {
            case "/job-status": .json(#"{"status": "done"}"#)
            case "/records": .json(#"[{"id": "srv1", "files": \#(Self.files)}, {"id": "srv2", "files": \#(Self.files)}]"#, delay: 0.1)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { jobs.jobs.allSatisfy(\.hasResults) })
        }
        #expect(requests.filter { $0.url.path == "/records" }.count == 1)
    }

    // MARK: - Renaming, deleting and checking

    @Test func renamingChecksTheNameThenTellsTheServer() async throws {
        let done = ServerJob.make(serverID: "srv1", state: .done, files: true)
        let waiting = ServerJob.make(serverID: "srv2", state: .inQueue)
        try save([done, waiting])
        let name = Shared<String?>(nil)
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", "/records/srv1"):
                name.value = (try? JSONDecoder().decode([String: String].self, from: request.body))?["name"]
                return .json("{}")
            case ("GET", "/records"):
                let named = name.value.map { #""name": "\#($0)", "# } ?? ""
                return .json(#"[{"id": "srv1", \#(named)"files": \#(Self.files)}]"#)
            case ("GET", "/job-status"): return .json(#"{"status": "in_queue"}"#)
            default: return .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            await #expect(throws: ServerError.self) { try await jobs.rename(done, to: "   ") }
            let empty = await #expect(throws: ServerError.self) { try await jobs.rename(done, to: " \n ") }
            #expect(empty?.message == "Type a name for the job.")
            let long = await #expect(throws: ServerError.self) { try await jobs.rename(done, to: String(repeating: "a", count: 101)) }
            #expect(long?.message == "The name is too long. Use at most 100 characters.")
            let early = await #expect(throws: ServerError.self) { try await jobs.rename(waiting, to: "Liver") }
            #expect(early?.message == "Only finished jobs can be renamed.")

            try await jobs.rename(done, to: "  Liver  ")
            #expect(jobs.jobs.first { $0.id == done.id }?.name == "Liver")
            #expect(try saved().first { $0.id == done.id }?.name == "Liver")
            stopFollowing(jobs)
        }
        let renames = requests.filter { $0.method == "PATCH" }
        #expect(renames.count == 1)
        #expect(String(decoding: renames[0].body, as: UTF8.self) == #"{"name":"Liver"}"#)
    }

    @Test func deletingAJobFromTheServer() async throws {
        let done = ServerJob.make(serverID: "srv1", state: .done, files: true)
        let failed = ServerJob.make(serverID: "srv2", state: .failed("No CT"))
        let running = ServerJob.make(serverID: "srv3", state: .inProgress)
        let stuck = ServerJob.make(serverID: "srv4", state: .done, files: true)
        try save([done, failed, running, stuck])
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("DELETE", "/records/srv1"): .json("{}")
            case ("DELETE", "/records/srv2"): .json(#"{"detail": "No record srv2."}"#, status: 404) // gone already
            case ("DELETE", "/records/srv4"): .json(#"{"detail": "The disk is full."}"#, status: 500)
            case ("GET", "/job-status"): .json(#"{"status": "in_progress"}"#)
            case ("GET", "/records"): .json("[]")
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let refused = await #expect(throws: ServerError.self) { try await jobs.deleteFromServer(running) }
            #expect(refused?.message == "A job can't be deleted while it is waiting or running.")

            try await jobs.deleteFromServer(done)
            try await jobs.deleteFromServer(failed)
            let error = await #expect(throws: ServerError.self) { try await jobs.deleteFromServer(stuck) }
            #expect(error?.message == "The disk is full.")
            #expect(jobs.jobs.map(\.serverID) == ["srv3", "srv4"])
            #expect(try saved().map(\.serverID) == ["srv3", "srv4"])
            stopFollowing(jobs)
        }
        #expect(requests.filter { $0.method == "DELETE" }.map(\.url.path) == ["/records/srv1", "/records/srv2", "/records/srv4"])
    }

    @Test func removingAJobDoesNotAskTheServer() async throws {
        let done = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([done])
        let requests = try await PretendServer.run({ _ in .json("[]") }) {
            let jobs = ServerJobs.forTest(store)
            jobs.remove(done)
            #expect(jobs.jobs.isEmpty)
            let list = try saved()
            #expect(list.isEmpty)
        }
        #expect(!requests.contains { $0.method == "DELETE" })
    }

    @Test func askingWhetherTheServerStillHasAJob() async throws {
        let kept = ServerJob.make(serverID: "srv1", state: .done, files: true)
        let gone = ServerJob.make(serverID: "srv2", state: .done, files: true)
        let elsewhere = ServerJob.make(serverID: "srv3", state: .done, files: true, server: URL(string: "http://127.0.0.1:59998")!)
        let neverSent = ServerJob.make(serverID: nil, state: .failed("Not sent"))
        try save([kept, gone, elsewhere, neverSent])
        try await PretendServer.run({ request in
            request.url.path == "/records" ? .json(#"[{"id": "srv1", "name": "Renamed elsewhere", "files": [{"id": "ct9", "file_type": "nifti"}]}]"#) : .notFound
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await jobs.stillOnServer(kept) == true)
            #expect(await jobs.stillOnServer(gone) == false)
            #expect(await jobs.stillOnServer(elsewhere) == nil) // nothing answers there
            #expect(await jobs.stillOnServer(neverSent) == nil)
            let updated = try #require(jobs.jobs.first { $0.id == kept.id })
            #expect(updated.name == "Renamed elsewhere")
            #expect(updated.resultFiles.map(\.id) == ["ct9"])
        }
    }

    @Test func namesGivenElsewhereArePickedUp() async throws {
        let done = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([done])
        try await PretendServer.run({ request in
            request.url.path == "/records" ? .json(#"[{"id": "srv1", "name": "Named on the website", "files": \#(Self.files)}]"#) : .notFound
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { jobs.jobs.first?.name == "Named on the website" })
            #expect(await waitUntil { (try? saved().first?.name) == "Named on the website" })
        }
    }

    // MARK: - The saved list

    @Test func anUploadCutShortByQuittingShowsAsFailed() throws {
        var interrupted = ServerJob.make(serverID: nil, state: .uploading(progress: 0.4))
        interrupted.problem = "Can't reach the server"
        try save([interrupted])
        let jobs = ServerJobs.forTest(store)
        #expect(jobs.jobs.first?.state == .failed("The app was closed before the scan was sent."))
        #expect(jobs.jobs.first?.problem == nil)
    }

    @Test func aMissingOrUnreadableListStartsEmpty() throws {
        #expect(ServerJobs.forTest(store).jobs.isEmpty)
        try Data("not a list".utf8).write(to: store)
        #expect(ServerJobs.forTest(store).jobs.isEmpty)
    }

    @Test func jobsSentBeforeContentIDsGetTheirScansID() throws {
        let scanID = UUID()
        let old = ServerJob.make(serverID: "srv1", state: .failed("x"), scanID: scanID)
        let other = ServerJob.make(serverID: "srv2", state: .failed("x"))
        try save([old, other])
        let jobs = ServerJobs.forTest(store)
        let scan = Scan(id: scanID, name: "CT", format: .dicom, modality: "CT", summary: "", imageFiles: [], contentID: "dicom:1.2:4")
        jobs.fillContentIDs(from: [scan])
        #expect(jobs.jobs.map(\.scanContentID) == ["dicom:1.2:4", nil])
        #expect(try saved().map(\.scanContentID) == ["dicom:1.2:4", nil])
    }

    // MARK: - One job

    @Test func whatAJobSaysAboutItself() {
        #expect(ServerJob.make(state: .uploading(progress: 1)).isFullySent)
        #expect(!ServerJob.make(state: .uploading(progress: 0.99)).isFullySent)
        #expect(!ServerJob.make(state: .done).isFullySent)

        var job = ServerJob.make(serverID: "srv1", state: .done)
        #expect(job.displayName == "CT · Chest")
        job.name = "Liver"
        #expect(job.displayName == "Liver")
        #expect(job.isOnServer)
        #expect(job.needsResults) // done, but its files aren't known yet
        #expect(job.needsChecking)
        #expect(!ServerJob.make(serverID: "srv1", state: .inQueue).isOnServer)
        #expect(!ServerJob.make(serverID: nil, state: .failed("x")).isOnServer)
        #expect(!ServerJob.make(serverID: "srv1", state: .done, files: true).needsChecking)
        #expect(!ServerJob.make(serverID: nil, state: .uploading(progress: 0.5)).needsChecking)
    }

    @Test func whichOfAJobsFilesAreShown() {
        func file(_ id: String, _ type: String, _ style: String? = nil) -> ServerClient.FileRecord {
            ServerClient.FileRecord(id: id, fileType: type, meshStyle: style)
        }
        var job = ServerJob.make(state: .done)
        job.resultFiles = [file("t", "label_table"), file("c", "mz3", "coloured"), file("x", "mz3", "textured")]
        #expect(job.labelTableFile?.id == "t")
        #expect(job.meshFile(.coloured)?.id == "c")
        #expect(job.shownMesh?.file.id == "x") // the textured model when there is one
        #expect(job.shownMesh?.style == .textured)
        job.resultFiles.removeLast()
        #expect(job.shownMesh?.style == .coloured)
        job.resultFiles = [file("c", "mz3")]
        #expect(job.shownMesh == nil) // a model without a style isn't shown
    }
}

extension ServerJobs {
    /// The job lists the tests have made. A list keeps checking on its waiting jobs for as long as it has any,
    /// even after its test is over, so each test starts by stopping the last ones (`stopTestLists`).
    private static var testLists: [ServerJobs] = []

    /// A job list for a test, saved at `store`, that the next test stops.
    static func forTest(_ store: URL) -> ServerJobs {
        let jobs = ServerJobs(storeURL: store)
        testLists.append(jobs)
        return jobs
    }

    /// Takes every job off the lists the tests made, so none of them is still checked on.
    static func stopTestLists() {
        for list in testLists {
            for job in list.jobs { list.remove(job) }
        }
        testLists.removeAll()
    }
}

extension ServerJobs {
    /// Checks every 20 ms rather than every 2 s, so the tests don't wait.
    static func useTestTimings() {
        pollInterval = .milliseconds(20)
        resultsRetryInterval = .milliseconds(100)
        longestRetryInterval = .milliseconds(200)
    }
}

extension ServerJob {
    /// A job on the pretend server, as the saved list would hold it.
    static func make(serverID: String? = "srv1", state: State, files: Bool = false, scanID: UUID = UUID(),
                     contentID: String? = nil, scanName: String = "CT · Chest", server: URL = PretendServer.address) -> ServerJob {
        ServerJob(id: UUID(), serverID: serverID, server: server, scanName: scanName, scanID: scanID, scanContentID: contentID,
                  addons: [], sentAt: .now, state: state,
                  resultFiles: files ? [ServerClient.FileRecord(id: "ct1", fileType: "nifti", meshStyle: nil)] : [])
    }

    /// A job sent for `scan`.
    static func make(serverID: String? = "srv1", state: State, files: Bool = false, for scan: Scan,
                     server: URL = PretendServer.address) -> ServerJob {
        make(serverID: serverID, state: state, files: files, scanID: scan.id, contentID: scan.contentID, scanName: scan.name, server: server)
    }
}

/// Saves a list of jobs as if the app had made it earlier.
func saveJobs(_ jobs: [ServerJob], to store: URL) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(jobs).write(to: store)
}
