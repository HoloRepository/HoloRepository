import Foundation
import Testing
@testable import HoloRepository

/// The list of jobs sent to the server: sending, following each job until it is done, and what happens when
/// the server fails, forgets a job or stops answering.
@MainActor
@Suite(.serialized, .stopsJobLists)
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

            // The upload's answer already makes it waiting: the first status check brings its place and time left.
            #expect(await waitUntil { jobs.jobs.first?.state == .inQueue && jobs.jobs.first?.jobsAhead != nil })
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

    /// The sidebar redraws its list whenever a job changes, and a redraw drops a drag that is under way there. So a
    /// check whose answer changes nothing shown leaves the list alone: the time left counts down on its own.
    @Test func checksThatChangeNothingShownLeaveTheListAlone() async throws {
        let started = Date()
        let eta = Shared(300)
        try await PretendServer.run({ request in
            switch request.url.path {
            case "/new-job": .json(#"{"id": "srv1"}"#)
            // The server counts down as the time passes, as the real one does.
            case "/job-status": .json(#"{"status": "in_progress", "eta_seconds": \#(eta.value - Int(Date().timeIntervalSince(started)))}"#)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            jobs.send(try niftiScan(), to: client, addons: [])
            #expect(await waitUntil { jobs.jobs.first?.state == .inProgress && jobs.jobs.first?.secondsLeft != nil })
            let changed = Shared(false)
            withObservationTracking { _ = jobs.jobs } onChange: { changed.value = true }

            let asked = statusRequests()
            #expect(await waitUntil { statusRequests() >= asked + 5 })
            #expect(!changed.value)

            // An estimate far from the countdown replaces it.
            eta.value = 120
            #expect(await waitUntil { (jobs.jobs.first?.secondsLeft ?? 0) <= 120 })
            #expect(changed.value)
            stopFollowing(jobs)
        }
    }

    @Test func anUploadTheServerRefusesFailsWithItsReason() async throws {
        try await PretendServer.run({ request in
            request.url.path == "/new-job" ? .json(#"{"detail": "The file isn't a CT scan."}"#, status: 400) : .notFound
        }) {
            let jobs = ServerJobs.forTest(store)
            var scan = try niftiScan()
            scan.nameChosen = true
            jobs.send(scan, to: client, addons: [])
            #expect(jobs.jobs.first?.nameToSend == "CT · Chest")
            #expect(await waitUntil { jobs.jobs.first?.isActive == false })
            #expect(jobs.jobs.first?.state == .failed("The file isn't a CT scan."))
            #expect(jobs.jobs.first?.serverID == nil)
            #expect(jobs.jobs.first?.nameToSend == nil) // no job on the server to give it to
            #expect(try saved().first?.state == .failed("The file isn't a CT scan."))
        }
    }

    @Test func aScanRefusedOnceItWasAllSentFailsWithTheServersReason() async throws {
        try await PretendServer.run({ request in
            request.url.path == "/new-job" ? .json(#"{"detail": "The scan has too many voxels."}"#, status: 413, delay: 0.3) : .notFound
        }) {
            let jobs = ServerJobs.forTest(store)
            jobs.send(try niftiScan(), to: client, addons: [])
            #expect(await waitUntil { !PretendServer.requests.isEmpty })
            let id = try #require(jobs.jobs.first?.id)
            jobs.updateUploadProgress(id, 1) // all sent: the server is reading it
            #expect(await waitUntil { jobs.jobs.first?.isActive == false })
            #expect(jobs.jobs.first?.state == .failed("The scan has too many voxels."))
            #expect(jobs.jobs.first?.replyLost == nil)
        }
    }

    @Test func aScanAllSentWhoseReplyIsLostSaysTheServerMayHaveIt() async throws {
        try await PretendServer.run({ request in request.url.path == "/new-job" ? .dropped(delay: 0.3) : .notFound }) {
            let jobs = ServerJobs.forTest(store)
            jobs.send(try niftiScan(), to: client, addons: [])
            #expect(await waitUntil { !PretendServer.requests.isEmpty })
            let id = try #require(jobs.jobs.first?.id)
            jobs.updateUploadProgress(id, 1)
            #expect(await waitUntil { jobs.jobs.first?.isActive == false })
            guard case .failed(let reason) = jobs.jobs.first?.state else {
                Issue.record("Expected failed")
                return
            }
            #expect(reason.hasPrefix("The scan was sent, but the server's reply didn't arrive (Can't reach the server at"))
            #expect(jobs.jobs.first?.replyLost == true)
            #expect(try saved().first?.replyLost == true)
        }
    }

    @Test func addingAServerJobTwiceKeepsOne() throws {
        let jobs = ServerJobs.forTest(store)
        let files = [ServerClient.FileRecord(id: "ct1", fileType: "nifti", meshStyle: nil)]
        let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv9", "name": "Liver Tan", "files": [{"id": "ct1", "file_type": "nifti"}]}"#.utf8))
        let first = try #require(jobs.add(record, on: PretendServer.address))
        let second = try #require(jobs.add(record, on: PretendServer.address))
        #expect(jobs.jobs.count == 1)
        #expect(second.id == first.id)
        #expect(first.addedFromServer == true)
        #expect(first.state == .done)
        #expect(first.serverID == "srv9")
        #expect(first.resultFiles == files)
        #expect(first.scanName == "Liver Tan")
        #expect(first.nameToSend == nil)
        #expect(try saved().count == 1)
        // The same id on another server is another job.
        _ = jobs.add(record, on: URL(string: "http://127.0.0.1:59998")!)
        #expect(jobs.jobs.count == 2)
    }

    @Test func addingAServerJobThisMacIsStillWaitingForShowsItsResults() async throws {
        var waiting = ServerJob.make(serverID: "srv1", state: .inProgress)
        waiting.nameToSend = "Liver"
        let unlisted = ServerJob.make(serverID: "srv2", state: .done) // done, but its files couldn't be fetched
        try save([waiting, unlisted])
        let busy = Shared(true)
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            // The server is busy: this Mac hasn't caught up with the jobs being done.
            case _ where busy.value: .json(#"{"detail": "Busy"}"#, status: 503)
            case ("GET", "/job-status"): .json(#"{"status": "done"}"#)
            case ("GET", "/records"): .json(#"[{"id": "srv1", "name": "Chest", "files": \#(Self.files)}, {"id": "srv2", "files": \#(Self.files)}]"#)
            case ("PATCH", "/records/srv1"): .json("{}")
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv1", "name": "Chest", "files": \#(Self.files)}"#.utf8))
            let added = try #require(jobs.add(record, on: PretendServer.address))
            #expect(added.id == waiting.id)
            #expect(added.hasResults)
            #expect(added.name == "Chest")
            #expect(added.jobsAhead == nil && added.secondsLeft == nil)
            #expect(jobs.jobs.count == 2)
            #expect(try saved().first { $0.id == waiting.id }?.state == .done)

            let record2 = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv2", "files": \#(Self.files)}"#.utf8))
            #expect(jobs.add(record2, on: PretendServer.address)?.hasResults == true)
            #expect(jobs.jobs.first { $0.id == unlisted.id }?.resultFiles.count == 3)

            // Its nickname is still sent, once the server answers.
            busy.value = false
            #expect(await waitUntil { jobs.jobs.first { $0.id == waiting.id }?.nameToSend == nil })
            #expect(jobs.jobs.first { $0.id == waiting.id }?.name == "Liver")
            stopFollowing(jobs)
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 1)
    }

    @Test func anOlderStatusNeverMovesAJobWithResultsBack() async throws {
        try save([ServerJob.make(serverID: "srv1", state: .inProgress)])
        let asked = Shared<ContinuousClock.Instant?>(nil)
        try await PretendServer.run({ request in
            switch request.url.path {
            case "/job-status":
                if asked.value == nil { asked.value = .now }
                return .json(#"{"status": "in_progress"}"#, delay: 0.3) // answered after the job was listed as done
            default: return .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { asked.value != nil })
            let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv1", "files": \#(Self.files)}"#.utf8))
            #expect(jobs.add(record, on: PretendServer.address)?.hasResults == true)
            try await Task.sleep(until: try #require(asked.value) + .milliseconds(600)) // its answer has arrived
            #expect(jobs.jobs.first?.state == .done)
            #expect(jobs.jobs.first?.hasResults == true)
            stopFollowing(jobs)
        }
    }

    @Test func aServerJobWithoutANameIsCalledByItsID() throws {
        let jobs = ServerJobs.forTest(store)
        let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "0123456789abcdef", "files": []}"#.utf8))
        let record2 = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "0123456789abcdef", "files": [{"id": "ct1", "file_type": "nifti"}]}"#.utf8))
        #expect(jobs.add(record, on: PretendServer.address) == nil) // no CT, nothing to show
        #expect(jobs.jobs.isEmpty)
        #expect(jobs.add(record2, on: PretendServer.address)?.scanName == "Job 01234567")
    }

    @Test func aRecordHasResultsOnlyWithACT() throws {
        let none = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "a", "files": [{"id": "m", "file_type": "mz3"}]}"#.utf8))
        let withCT = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "b", "files": [{"id": "ct1", "file_type": "nifti"}]}"#.utf8))
        #expect(!none.hasResults)
        #expect(withCT.hasResults)
    }

    @Test func aListSavedBeforeAddedFromServerStillLoads() throws {
        try save([.make(state: .done)])
        #expect(ServerJobs.forTest(store).jobs.first?.addedFromServer == nil)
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
            case "job_id=srv1": .json(#"{"detail": "No job srv1.", "code": "job_not_found"}"#, status: 404)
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

    @Test func aListFetchedJustBeforeAJobFinishedIsNotUsedForItsResults() async throws {
        try save([ServerJob.make(serverID: "srv1", state: .inProgress)])
        let finished = Shared(false)
        try await PretendServer.run({ request in
            switch request.url.path {
            case "/job-status": .json(finished.value ? #"{"status": "done"}"# : #"{"status": "in_progress"}"#)
            case "/records": .json(finished.value ? #"[{"id": "srv1", "files": \#(Self.files)}]"# : "[]")
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let before = try await jobs.records(on: PretendServer.address, maxAge: .zero) // Browse Server, say
            #expect(before.isEmpty)
            finished.value = true
            // Within the 5 s a list is reused for: the list without the job is not trusted.
            #expect(await waitUntil(2) { jobs.jobs.first?.hasResults == true })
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

    // MARK: - Nicknames

    /// Plays a job that is running, then done, with the server keeping the name it is given. Returns what the
    /// server was asked, once `body` has run.
    private func runJob(nameChosen: Bool, patchStatus: Int = 200,
                        _ body: (ServerJobs) async throws -> Void) async throws -> [PretendServer.Request] {
        let status = Shared(#"{"status": "in_progress"}"#)
        return try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("POST", "/new-job"): return .json(#"{"id": "srv1"}"#)
            case ("GET", "/job-status"): return .json(status.value)
            case ("PATCH", "/records/srv1"): return patchStatus == 200 ? .json("{}") : .json(#"{"detail": "Bad name."}"#, status: patchStatus)
            case ("GET", "/records"): return .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: return .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            var scan = try niftiScan()
            scan.name = "John's liver"
            scan.nameChosen = nameChosen
            jobs.send(scan, to: client, addons: [])
            #expect(await waitUntil { jobs.jobs.first?.state == .inProgress })
            status.value = #"{"status": "done"}"#
            #expect(await waitUntil { jobs.jobs.first?.hasResults == true })
            try await body(jobs)
            stopFollowing(jobs)
        }
    }

    @Test func aNicknameIsSentOnceWhenTheJobFinishes() async throws {
        let requests = try await runJob(nameChosen: true) { jobs in
            #expect(await waitUntil { jobs.jobs.first?.nameToSend == nil && jobs.jobs.first?.name == "John's liver" })
            try await Task.sleep(for: .milliseconds(150))
            #expect(jobs.jobs.first?.name == "John's liver")
            #expect(try saved().first?.nameToSend == nil)
            #expect(try saved().first?.name == "John's liver")
            let reopened = ServerJobs.forTest(store)
            #expect(reopened.jobs.first?.nameToSend == nil)
        }
        let renames = requests.filter { $0.method == "PATCH" }
        #expect(renames.count == 1)
        #expect(renames.first?.url.path == "/records/srv1")
        #expect(String(decoding: renames.first?.body ?? Data(), as: UTF8.self) == #"{"name":"John's liver"}"#)
    }

    @Test func aScanThatWasNeverRenamedSendsNoName() async throws {
        let requests = try await runJob(nameChosen: false) { jobs in
            #expect(jobs.jobs.first?.nameToSend == nil)
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(requests.filter { $0.method == "PATCH" }.isEmpty)
    }

    @Test func aRefusedNicknameIsKeptInTheApp() async throws {
        let requests = try await runJob(nameChosen: true, patchStatus: 422) { jobs in
            #expect(await waitUntil { jobs.jobs.first?.nameToSend == nil })
            try await Task.sleep(for: .milliseconds(150))
            // Not the job's name on the server, and not sent again; the app still calls it by the scan's name.
            #expect(jobs.jobs.first?.name == nil)
            #expect(jobs.jobs.first?.nameToSend == nil)
            #expect(jobs.jobs.first?.scanName == "John's liver")
            #expect(try saved().first?.nameToSend == nil)
            #expect(try saved().first?.name == nil)
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 1)
    }

    @Test func aNicknameWaitsForTheServerToBeBack() async throws {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true, scanName: "Liver")
        job.nameToSend = "Liver"
        try save([job])
        // The server is off: the job is kept with its name still to send, and saved so. (Answered by the pretend
        // server, as nothing at all, so no other suite's test can answer it meanwhile.)
        let serverOn = Shared(false)
        let requests = try await PretendServer.run({ request in
            guard serverOn.value else { return .dropped() }
            switch (request.method, request.url.path) {
            case ("GET", "/job-status"): return .json(#"{"status": "done"}"#)
            case ("PATCH", "/records/srv1"): return .json("{}")
            case ("GET", "/records"): return .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: return .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            try await Task.sleep(for: .milliseconds(150))
            #expect(jobs.jobs.first?.nameToSend == "Liver")
            #expect(try saved().first?.nameToSend == "Liver")
            serverOn.value = true
            #expect(await waitUntil { jobs.jobs.first?.nameToSend == nil })
            #expect(jobs.jobs.first?.name == "Liver")
            stopFollowing(jobs)
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 1)
    }

    @Test func aNameTheUserGivesTheJobBeatsAWaitingNickname() async throws {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true, scanName: "Liver")
        job.nameToSend = "Old nickname"
        try save([job])
        let nicknameAsked = Shared<ContinuousClock.Instant?>(nil)
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("GET", "/job-status"): return .json(#"{"status": "done"}"#)
            case ("PATCH", "/records/srv1"):
                // The nickname is slow to be answered, so the user's rename happens while it is on its way.
                let slow = String(decoding: request.body, as: UTF8.self).contains("Old nickname")
                if slow { nicknameAsked.value = .now }
                return .json("{}", delay: slow ? 0.4 : 0)
            case ("GET", "/records"): return .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: return .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            var named: [String?] = []
            jobs.recordChanged = { _, _, name in named.append(name) }
            #expect(await waitUntil { nicknameAsked.value != nil })
            try await jobs.rename(jobs.jobs[0], to: "Mine")
            #expect(jobs.jobs.first?.nameToSend == nil)
            // Wait for the nickname's answer, 0.4 s after it was asked.
            try await Task.sleep(until: try #require(nicknameAsked.value) + .milliseconds(600))
            #expect(jobs.jobs.first?.name == "Mine")
            #expect(jobs.jobs.first?.nameToSend == nil)
            #expect(named == ["Mine"]) // Browse Server is never told the old nickname
            stopFollowing(jobs)
        }
        let bodies = requests.filter { $0.method == "PATCH" }.map { String(decoding: $0.body, as: UTF8.self) }
        #expect(bodies.filter { $0.contains("Old nickname") }.count == 1) // never sent again
        #expect(bodies.last == #"{"name":"Mine"}"#)
    }

    @Test func aWaitingNicknameIsNotSentWhileTheUserRenamesTheJob() async throws {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true, scanName: "Liver")
        job.nameToSend = "Old nickname"
        try save([job])
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("GET", "/job-status"): .json(#"{"status": "done"}"#)
            case ("PATCH", "/records/srv1"): .json("{}", delay: 0.3) // the user's rename is slow to be answered
            case ("GET", "/records"): .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let rename = Task { try await jobs.rename(jobs.jobs[0], to: "Mine") }
            #expect(await waitUntil { jobs.jobs.first?.nameToSend == nil })
            try await rename.value
            #expect(jobs.jobs.first?.name == "Mine")
            #expect(try saved().first?.nameToSend == nil)
            stopFollowing(jobs)
        }
        let bodies = requests.filter { $0.method == "PATCH" }.map { String(decoding: $0.body, as: UTF8.self) }
        #expect(bodies == [#"{"name":"Mine"}"#])
    }

    @Test func aRenameThatFailsKeepsTheWaitingNickname() async throws {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true, scanName: "Liver")
        job.nameToSend = "Old nickname"
        try save([job])
        _ = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("GET", "/job-status"): .json(#"{"status": "done"}"#)
            case ("PATCH", "/records/srv1"):
                String(decoding: request.body, as: UTF8.self).contains("Mine")
                    ? .json(#"{"detail": "The disk is full."}"#, status: 500) : .json("{}")
            case ("GET", "/records"): .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let error = await #expect(throws: ServerError.self) { try await jobs.rename(jobs.jobs[0], to: "Mine") }
            #expect(error?.message == "The disk is full.")
            // Still sent once the server takes names again.
            #expect(await waitUntil { jobs.jobs.first?.name == "Old nickname" && jobs.jobs.first?.nameToSend == nil })
            stopFollowing(jobs)
        }
    }

    @Test func aNameBeingGivenIsSavedToSendUntilTheServerHasIt() async throws {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true, scanName: "Liver")
        job.nameToSend = "Old nickname"
        try save([job])
        let asked = Shared(false)
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", _):
                asked.value = true
                return .json("{}", delay: 0.4)
            case ("GET", "/records"): return .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: return .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let rename = Task { try await jobs.rename(jobs.jobs[0], to: "Mine") }
            #expect(await waitUntil { asked.value })
            // Quitting now would still send the user's name next time.
            #expect(try saved().first?.nameToSend == "Mine")
            try await rename.value
            #expect(try saved().first?.nameToSend == nil)
            #expect(try saved().first?.name == "Mine")
            stopFollowing(jobs)
        }
    }

    @Test func renamingAJobDeletedOnTheServerSaysSo() async throws {
        let done = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([done])
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", "/records/srv1"): .json(#"{"detail": "No record srv1.", "code": "record_not_found"}"#, status: 404)
            case ("GET", "/records"): .json("[]")
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let error = await #expect(throws: ServerError.self) { try await jobs.rename(done, to: "Liver") }
            #expect(error?.message == "The server no longer has this job. It may have been deleted from another computer.")
            #expect(jobs.jobs.first?.name == nil)
        }
    }

    @Test func aGoneRecordIsToldByItsCodeNotItsWords() async throws {
        let done = ServerJob.make(serverID: "srv1", state: .done, files: true)
        let other = ServerJob.make(serverID: "srv2", state: .done, files: true)
        try save([done, other])
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", "/records/srv1"): .json(#"{"detail": "Record vanished", "code": "record_not_found"}"#, status: 404)
            case ("DELETE", "/records/srv2"): .json(#"{"detail": "Record vanished", "code": "record_not_found"}"#, status: 404)
            case ("GET", "/records"): .json("[]")
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let error = await #expect(throws: ServerError.self) { try await jobs.rename(done, to: "Liver") }
            #expect(error?.message == ServerJobs.goneMessage)
            #expect(error?.code == ErrorCode.recordNotFound)
            try await jobs.deleteFromServer(other)
            #expect(!jobs.jobs.contains { $0.serverID == "srv2" })
            stopFollowing(jobs)
        }
    }

    @Test func aJobGoneIsToldByItsCodeNotItsWords() async throws {
        try save([ServerJob.make(serverID: "srv1", state: .inQueue)])
        try await PretendServer.run({ _ in .json(#"{"detail": "Vanished", "code": "job_not_found"}"#, status: 404) }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { jobs.jobs.first?.isActive == false })
            #expect(jobs.jobs[0].state == .failed("The server no longer has this job. Its data may have been cleared."))
        }
    }

    @Test func aNotFoundWithoutACodeDoesNotDropTheJob() async throws {
        let done = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([done])
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", "/records/srv1"), ("DELETE", "/records/srv1"): .json(#"{"detail": "No record srv1."}"#, status: 404)
            case ("GET", "/records"): .json("[]")
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let error = await #expect(throws: ServerError.self) { try await jobs.rename(done, to: "Liver") }
            #expect(error?.message == "No record srv1.")
            let deleting = await #expect(throws: ServerError.self) { try await jobs.deleteFromServer(done) }
            #expect(deleting?.message == "No record srv1.")
            #expect(jobs.jobs.map(\.serverID) == ["srv1"])
            stopFollowing(jobs)
        }
    }

    @Test(arguments: ["upload_too_large", "scan_too_large"])
    func aTooLargeUploadSaysWhichLimit(code: String) async throws {
        try await PretendServer.run({ request in
            request.url.path == "/new-job" ? .json(#"{"detail": "Over the limit.", "code": "\#(code)"}"#, status: 413) : .notFound
        }) {
            let jobs = ServerJobs.forTest(store)
            jobs.send(try niftiScan(), to: client, addons: [])
            #expect(await waitUntil { jobs.jobs.first?.isActive == false })
            #expect(jobs.jobs.first?.state == .failed("The scan is too large for this server. Over the limit."))
        }
    }

    @Test func addonsAreListedSeparatedBySemicolons() {
        func job(_ addons: [ServerClient.Addon]) -> ServerJob {
            ServerJob(id: UUID(), serverID: "srv1", server: PretendServer.address, scanName: "Scan", scanID: UUID(),
                      addons: addons, sentAt: .now, state: .done)
        }
        #expect(job([.larynx, .headGlands]).addonList == "Larynx, hyoid and cartilages; Eyes, optic nerves, glands and cavities")
        #expect(job([.kidney, .coronaryArteries]).addonList == "\(ServerClient.Addon.kidney.title); \(ServerClient.Addon.coronaryArteries.title) *")
    }

    @Test func namesAreCountedAsTheServerCountsThem() async throws {
        let done = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([done])
        let requests = try await PretendServer.run({ _ in .json("[]") }) {
            let jobs = ServerJobs.forTest(store)
            // A flag is one character on screen, but two for the server: 60 of them are 120.
            let flags = String(repeating: "🇬🇧", count: 60)
            #expect(flags.count == 60)
            let long = await #expect(throws: ServerError.self) { try await jobs.rename(done, to: flags) }
            #expect(long?.message == "The name is too long. Use at most 100 characters.")
            #expect(ServerJobs.fitsOnServer(String(repeating: "🇬🇧", count: 50)))
            #expect(!ServerJobs.fitsOnServer(flags))
        }
        #expect(!requests.contains { $0.method == "PATCH" })
    }

    @Test func aNameGivenWhileNamesAreRefreshedIsKept() async throws {
        var done = ServerJob.make(serverID: "srv1", state: .done, files: true)
        done.name = "Old"
        try save([done])
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            // The list (asked for at launch) is slow, and has the name from before the rename, and more files.
            case ("GET", "/records"): .json(#"[{"id": "srv1", "name": "Old", "files": \#(Self.files)}]"#, delay: 0.3)
            case ("PATCH", "/records/srv1"): .json("{}")
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { PretendServer.requests.contains { $0.url.path == "/records" } })
            try await jobs.rename(done, to: "New")
            #expect(await waitUntil { jobs.jobs.first?.resultFiles.count == 3 }) // the list has arrived
            #expect(jobs.jobs.first?.name == "New")
            #expect(try saved().first?.name == "New")
        }
    }

    @Test func aRenameIsNotUndoneByAListFetchedBefore() async throws {
        let done = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([done])
        let name = Shared<String?>(nil)
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", "/records/srv1"):
                name.value = (try? JSONDecoder().decode([String: String].self, from: request.body))?["name"]
                return .json("{}")
            case ("GET", "/records"):
                let named = name.value.map { #""name": "\#($0)", "# } ?? ""
                return .json(#"[{"id": "srv1", \#(named)"files": \#(Self.files)}]"#)
            default: return .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            _ = try await jobs.records(on: PretendServer.address, maxAge: .seconds(60)) // kept for a minute
            try await jobs.rename(done, to: "New")
            let list = try await jobs.records(on: PretendServer.address, maxAge: .seconds(60))
            #expect(list.first?.name == "New") // asked again, not the list from before
        }
        #expect(requests.filter { $0.url.path == "/records" }.count >= 2)
    }

    @Test func aNicknameIsSentAgainAfterAServerError() async throws {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true, scanName: "Liver")
        job.nameToSend = "Liver"
        try save([job])
        let patches = Shared(0)
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("GET", "/job-status"): return .json(#"{"status": "done"}"#)
            case ("PATCH", "/records/srv1"):
                patches.value += 1
                return patches.value == 1 ? .json(#"{"detail": "Bad gateway."}"#, status: 503) : .json("{}")
            case ("GET", "/records"): return .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: return .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { jobs.jobs.first?.nameToSend == nil })
            #expect(jobs.jobs.first?.name == "Liver")
            stopFollowing(jobs)
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 2)
    }

    @Test func aFinishedJobTheServerNoLongerHasIsTakenOffTheList() async throws {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true, scanName: "Liver")
        job.nameToSend = "Liver"
        try save([job])
        _ = try await PretendServer.run({ request in
            request.url.path == "/job-status" ? .json(#"{"detail": "No job srv1.", "code": "job_not_found"}"#, status: 404) : .notFound
        }) {
            let jobs = ServerJobs.forTest(store)
            var changed: [(String, String?)] = []
            jobs.recordChanged = { _, id, name in changed.append((id, name)) }
            var gone: [ServerJob] = []
            jobs.jobGone = { gone.append($0) }
            #expect(await waitUntil { jobs.jobs.isEmpty })
            // Deleted on the server, as when its results can't be shown: not kept as a failed job.
            let left = try saved()
            #expect(left.isEmpty)
            #expect(changed.map(\.0) == ["srv1"] && changed.first?.1 == nil)
            #expect(gone.map(\.id) == [job.id])
        }
    }

    @Test func aServerNameOfNilNeverWipesTheNickname() async throws {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true, scanName: "Liver")
        job.name = "Liver"
        try save([job])
        _ = try await PretendServer.run({ request in
            request.url.path == "/records" ? .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#) : .notFound
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await stillOnServer(jobs, jobs.jobs[0]))
            #expect(jobs.jobs.first?.name == "Liver")
            stopFollowing(jobs)
        }
    }

    private func stillOnServer(_ jobs: ServerJobs, _ job: ServerJob) async -> Bool {
        await jobs.stillOnServer(job) == true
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
            case ("DELETE", "/records/srv2"): .json(#"{"detail": "No record srv2.", "code": "record_not_found"}"#, status: 404) // gone already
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

    @Test func aJobFromAnotherComputerIsNeverDeletedFromTheServer() async throws {
        var added = ServerJob.make(serverID: "srv1", state: .done, files: true)
        added.addedFromServer = true
        try save([added])
        let requests = try await PretendServer.run({ request in request.method == "DELETE" ? .json("{}") : .json("[]") }) {
            let jobs = ServerJobs.forTest(store)
            let refused = await #expect(throws: ServerError.self) { try await jobs.deleteFromServer(added) }
            #expect(refused?.message == ServerJobs.notYoursMessage)
            #expect(jobs.jobs.count == 1)
            stopFollowing(jobs)
        }
        #expect(!requests.contains { $0.method == "DELETE" })
    }

    @Test func aJobNotFinishedIsRenamedInTheAppAndSendsTheNameIfItWillBeOnTheServer() async throws {
        let running = ServerJob.make(serverID: "srv1", state: .inProgress)
        let failed = ServerJob.make(serverID: "srv2", state: .failed("The server couldn't segment this scan."))
        let done = ServerJob.make(serverID: "srv3", state: .done, files: true)
        try save([running, failed, done])
        let requests = try await PretendServer.run({ request in
            request.url.path == "/job-status" ? .json(#"{"status": "in_progress"}"#) : .json("[]")
        }) {
            let jobs = ServerJobs.forTest(store)
            try jobs.renameUnfinished(running, to: " Liver ")
            try jobs.renameUnfinished(failed, to: "Head")
            #expect(jobs.jobs[0].displayName == "Liver")
            #expect(jobs.jobs[0].nameToSend == "Liver")
            #expect(jobs.jobs[1].displayName == "Head")
            #expect(jobs.jobs[1].nameToSend == nil) // the server has nothing to give it to
            #expect(try saved().map(\.displayName) == ["Liver", "Head", "CT · Chest"])
            let empty = #expect(throws: ServerError.self) { try jobs.renameUnfinished(running, to: "  ") }
            #expect(empty?.message == "Type a name for the job.")
            let long = #expect(throws: ServerError.self) { try jobs.renameUnfinished(running, to: String(repeating: "a", count: 101)) }
            #expect(long?.message == "The name is too long. Use at most 100 characters.")
            let finished = #expect(throws: ServerError.self) { try jobs.renameUnfinished(done, to: "Chest") }
            #expect(finished?.message == "A finished job is renamed on the server.")
            stopFollowing(jobs)
        }
        #expect(!requests.contains { $0.method == "PATCH" })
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

    @Test func aJobThisVersionCantReadIsSkippedAndKept() throws {
        let kept = ServerJob.make(serverID: "srv1", state: .failed("x"))
        let newer = ServerJob.make(serverID: "srv2", state: .failed("x"))
        try save([kept, newer])
        // An add-on from a newer version of the app.
        var list = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
        list[1]["addons"] = ["future"]
        try JSONSerialization.data(withJSONObject: list).write(to: store)

        let jobs = ServerJobs.forTest(store)
        #expect(jobs.jobs.map(\.id) == [kept.id])
        jobs.fillContentIDs(from: [Scan(id: kept.scanID, name: "CT", format: .dicom, modality: "CT", summary: "",
                                        imageFiles: [], contentID: "dicom:1.2:4")]) // saves the list
        let written = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
        #expect(written.count == 2)
        #expect(written.contains { $0["addons"] as? [String] == ["future"] })
        #expect(ServerJobs.forTest(store).jobs.first?.scanContentID == "dicom:1.2:4")
    }

    @Test func aJobSavedByANewerVersionIsNotAddedTwice() throws {
        let newer = ServerJob.make(serverID: "srv1", state: .done, files: true)
        let kept = ServerJob.make(serverID: "srv2", state: .failed("x"))
        try save([newer, kept])
        var list = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
        list[0]["addons"] = ["future"]
        try JSONSerialization.data(withJSONObject: list).write(to: store)

        let jobs = ServerJobs.forTest(store)
        #expect(jobs.hasUnreadableCopy(of: "srv1", on: URL(string: "http://localhost:59999")!)) // the same server
        #expect(!jobs.hasUnreadableCopy(of: "srv1", on: URL(string: "http://127.0.0.1:59998")!))
        let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv1", "files": \#(Self.files)}"#.utf8))
        #expect(jobs.add(record, on: PretendServer.address) == nil)
        #expect(jobs.jobs.map(\.id) == [kept.id])

        // Saving keeps it where it was: first.
        let other = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv3", "files": \#(Self.files)}"#.utf8))
        let added = try #require(jobs.add(other, on: PretendServer.address)) // listed first, and saves the list
        let written = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
        #expect(written.map { $0["serverID"] as? String } == ["srv1", "srv3", "srv2"])
        #expect(written.first?["addons"] as? [String] == ["future"])
        #expect(jobs.jobs.map(\.id) == [added.id, kept.id])
    }

    @Test func aMissingOrUnreadableListStartsEmpty() throws {
        #expect(ServerJobs.forTest(store).jobs.isEmpty)
        try Data("not a list".utf8).write(to: store)
        #expect(ServerJobs.forTest(store).jobs.isEmpty)
    }

    @Test func aListThatCanNotBeReadIsKeptAsideBeforeTheNextSave() throws {
        let unreadable = Data(#"{"jobs": ["from a newer version"]}"#.utf8)
        try unreadable.write(to: store)
        let jobs = ServerJobs.forTest(store)
        #expect(jobs.jobs.isEmpty)
        let record = try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "srv9", "files": [{"id": "ct1", "file_type": "nifti"}]}"#.utf8))
        jobs.add(record, on: PretendServer.address) // saves the list
        #expect(try saved().map(\.serverID) == ["srv9"])
        let aside = folder.url.appending(path: "server-jobs.unreadable.json")
        #expect(try Data(contentsOf: aside) == unreadable)

        // Another one later doesn't write over the first.
        try Data("[broken".utf8).write(to: store)
        _ = ServerJobs.forTest(store)
        #expect(try Data(contentsOf: aside) == unreadable)
        #expect(try Data(contentsOf: folder.url.appending(path: "server-jobs.unreadable-2.json")) == Data("[broken".utf8))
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

    // MARK: - Order

    @Test func aMovedJobKeepsItsPlaceAfterARestart() throws {
        let first = ServerJob.make(serverID: "srv1", state: .failed("x"))
        let second = ServerJob.make(serverID: "srv2", state: .failed("x"))
        let third = ServerJob.make(serverID: "srv3", state: .failed("x"))
        try save([first, second, third])
        let jobs = ServerJobs.forTest(store)
        jobs.move(fromOffsets: [0], toOffset: 3) // the first dragged to the bottom
        #expect(jobs.jobs.map(\.id) == [second.id, third.id, first.id])
        #expect(try saved().map(\.id) == [second.id, third.id, first.id])
        #expect(ServerJobs.forTest(store).jobs.map(\.id) == [second.id, third.id, first.id])
        jobs.move(fromOffsets: [1, 2], toOffset: 0) // two at once, to the top
        #expect(ServerJobs.forTest(store).jobs.map(\.id) == [third.id, first.id, second.id])
    }

    @Test func droppingAJobWhereItWasChangesNothing() throws {
        try save([.make(serverID: "srv1", state: .failed("x")), .make(serverID: "srv2", state: .failed("x"))])
        let jobs = ServerJobs.forTest(store)
        let before = jobs.jobs.map(\.id)
        let file = try Data(contentsOf: store)
        jobs.move(fromOffsets: [0], toOffset: 0)
        jobs.move(fromOffsets: [0], toOffset: 1)
        jobs.move(fromOffsets: [], toOffset: 2)
        #expect(jobs.jobs.map(\.id) == before)
        #expect(try Data(contentsOf: store) == file) // not saved again
    }

    @Test func aNewJobGoesOnTopOfAMovedList() throws {
        let mine = ServerJob.make(serverID: "srv1", state: .done, files: true)
        let failed = ServerJob.make(serverID: "srv2", state: .failed("x"))
        try save([mine, failed])
        let jobs = ServerJobs.forTest(store)
        jobs.move(fromOffsets: [0], toOffset: 2)
        #expect(jobs.jobs.map(\.id) == [failed.id, mine.id])
        // One from Browse Server.
        let added = try #require(jobs.add(try record("srv3"), on: PretendServer.address))
        #expect(jobs.jobs.map(\.id) == [added.id, failed.id, mine.id])
        // One taken off the list and brought back from the server goes on top, not back where it was.
        jobs.removeFromList(mine)
        let back = try #require(jobs.add(try record("srv1"), on: PretendServer.address))
        #expect(jobs.jobs.map(\.id) == [back.id, added.id, failed.id])
        #expect(ServerJobs.forTest(store).jobs.map(\.id) == [back.id, added.id, failed.id])
    }

    @Test func aListSavedBeforeJobsCouldBeMovedLoadsInItsOrder() throws {
        let jobs = [ServerJob.make(serverID: "srv1", state: .failed("x")), .make(serverID: "srv2", state: .failed("x")),
                    .make(serverID: "srv3", state: .failed("x"))]
        try save(jobs)
        let keys = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
            .reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        let list = ServerJobs.forTest(store)
        #expect(list.jobs.map(\.id) == jobs.map(\.id))
        // A move saves nothing new with each job, so an older version still reads the list.
        list.move(fromOffsets: [2], toOffset: 0)
        let written = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
        #expect(written.reduce(into: Set<String>()) { $0.formUnion($1.keys) } == keys)
        #expect(written.map { $0["serverID"] as? String } == ["srv3", "srv1", "srv2"])
    }

    // MARK: - One job

    // MARK: - One name everywhere

    @Test func aNameWaitingToBeSentIsTheNameShown() {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true, scanName: "Old")
        job.name = "Old"
        job.nameToSend = "New" // its server didn't answer yet
        #expect(job.displayName == "New")
    }

    @Test func aRenamedJobsScanHasTheNameToo() async throws {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true, scanName: "Old")
        job.nameToSend = "Nickname"
        let other = ServerJob.make(serverID: "srv2", state: .done, files: true, scanName: "Old")
        let later = ServerJob.make(serverID: "srv3", state: .done, files: true, scanName: "Old", server: URL(string: "http://127.0.0.1:59998")!)
        try save([job, other, later])
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("GET", "/job-status"): .json(#"{"status": "done"}"#)
            case ("PATCH", _): .json("{}")
            case ("GET", "/records"): .json(#"[{"id": "srv1", "files": \#(Self.files)}, {"id": "srv2", "files": \#(Self.files)}]"#)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            #expect(await waitUntil { jobs.jobs[0].nameToSend == nil })
            #expect(jobs.jobs[0].scanName == "Nickname") // the nickname sent
            try await jobs.rename(jobs.jobs[1], to: "Renamed")
            #expect(jobs.jobs[1].scanName == "Renamed")
            jobs.renameLater(jobs.jobs[2], to: "Later")
            #expect(jobs.jobs[2].scanName == "Later")
            #expect(jobs.jobs[2].displayName == "Later")
            stopFollowing(jobs)
        }
    }

    @Test func anOlderRenameThatFailsAfterANewerOneIsLeft() async throws {
        let job = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([job])
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", _):
                // The first name is slow and then fails; the second goes through at once.
                String(decoding: request.body, as: UTF8.self).contains("First")
                    ? .json(#"{"detail": "Restarting."}"#, status: 503, delay: 0.3) : .json("{}")
            case ("GET", "/records"): .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let first = Task { try await jobs.rename(job, to: "First") }
            #expect(await waitUntil { PretendServer.requests.contains { $0.method == "PATCH" } })
            try await jobs.rename(job, to: "Second")
            // The first one's failure doesn't count: a newer name was given meanwhile.
            await #expect(throws: CancellationError.self) { try await first.value }
            #expect(jobs.jobs.first?.name == "Second")
            #expect(jobs.jobs.first?.nameToSend == nil)
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 2)
    }

    @Test func anOlderRenameThatSucceedsAfterANewerOneDoesNotBringItsNameBack() async throws {
        let job = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([job])
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", _):
                // The first name is slow; the server takes it after the second.
                .json("{}", delay: String(decoding: request.body, as: UTF8.self).contains("First") ? 0.3 : 0)
            case ("GET", "/job-status"): .json(#"{"status": "done"}"#)
            case ("GET", "/records"): .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let first = Task { try await jobs.rename(job, to: "First") }
            #expect(await waitUntil { PretendServer.requests.contains { $0.method == "PATCH" } })
            try await jobs.rename(job, to: "Second")
            await #expect(throws: CancellationError.self) { try await first.value }
            // The newest name is sent again, so the server ends with it too.
            #expect(await waitUntil { jobs.jobs.first?.nameToSend == nil && jobs.jobs.first?.name == "Second" })
            stopFollowing(jobs)
        }
        let bodies = requests.filter { $0.method == "PATCH" }.map { String(decoding: $0.body, as: UTF8.self) }
        #expect(bodies.last == #"{"name":"Second"}"#)
        #expect(bodies.count == 3)
    }

    @Test func anOlderRenameThatSucceedsAfterANewerOneFailedKeepsItsName() async throws {
        let job = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([job])
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("PATCH", _):
                // The first name is slow but taken; the second is refused at once.
                String(decoding: request.body, as: UTF8.self).contains("First")
                    ? .json("{}", delay: 0.3) : .json(#"{"detail": "Bad name."}"#, status: 422)
            case ("GET", "/job-status"): .json(#"{"status": "done"}"#)
            case ("GET", "/records"): .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let first = Task { try await jobs.rename(job, to: "First") }
            #expect(await waitUntil { PretendServer.requests.contains { $0.method == "PATCH" } })
            await #expect(throws: ServerError.self) { try await jobs.rename(job, to: "Second") }
            try await first.value // the server has it, so it is the name
            #expect(jobs.jobs.first?.name == "First")
            #expect(jobs.jobs.first?.displayName == "First")
            #expect(jobs.jobs.first?.nameToSend == nil)
            try await Task.sleep(for: .milliseconds(200))
            stopFollowing(jobs)
        }
        #expect(requests.filter { $0.method == "PATCH" }.count == 2) // nothing sent again
    }

    @Test func aWaitingNicknameIsNotSentWhileAnyRenameIsOnItsWay() async throws {
        var job = ServerJob.make(serverID: "srv1", state: .done, files: true)
        job.nameToSend = "Old nickname"
        try save([job])
        let requests = try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            // The first rename is answered quickly, the second slowly: checks run in between.
            case ("PATCH", _): .json("{}", delay: String(decoding: request.body, as: UTF8.self).contains("Second") ? 0.4 : 0.1)
            case ("GET", "/job-status"): .json(#"{"status": "done"}"#)
            case ("GET", "/records"): .json(#"[{"id": "srv1", "files": \#(Self.files)}]"#)
            default: .notFound
            }
        }) {
            let jobs = ServerJobs.forTest(store)
            let first = Task { try await jobs.rename(jobs.jobs[0], to: "First") }
            let second = Task { try await jobs.rename(jobs.jobs[0], to: "Second") }
            _ = try? await first.value
            try await second.value
            #expect(jobs.jobs.first?.name == "Second")
            #expect(jobs.jobs.first?.nameToSend == nil)
            try await Task.sleep(for: .milliseconds(200))
            stopFollowing(jobs)
        }
        let bodies = requests.filter { $0.method == "PATCH" }.map { String(decoding: $0.body, as: UTF8.self) }
        #expect(bodies == [#"{"name":"First"}"#, #"{"name":"Second"}"#]) // no copy sent by the checks meanwhile
    }

    // MARK: - Jobs removed from the list

    private func record(_ id: String, name: String? = nil) throws -> ServerClient.Record {
        let named = name.map { #""name": "\#($0)", "# } ?? ""
        return try JSONDecoder().decode(ServerClient.Record.self, from: Data(#"{"id": "\#(id)", \#(named)"files": \#(Self.files)}"#.utf8))
    }

    @Test func aFinishedJobRemovedFromTheListIsThisMacsAgainWhenOpenedFromTheServer() throws {
        var mine = ServerJob.make(serverID: "srv1", state: .done, files: true, contentID: "nifti:abc", scanName: "CT · Chest")
        mine.name = "Liver"
        try save([mine])
        let jobs = ServerJobs.forTest(store)
        jobs.removeFromList(mine)
        #expect(jobs.jobs.isEmpty)
        // Still known after the app starts again.
        let reopened = ServerJobs.forTest(store)
        let back = try #require(reopened.add(try record("srv1"), on: PretendServer.address))
        #expect(back.addedFromServer == nil)
        #expect(back.scanID == mine.scanID)
        #expect(back.scanContentID == "nifti:abc")
        #expect(back.scanName == "CT · Chest")
        #expect(back.displayName == "Liver")
        #expect(back.sentAt.timeIntervalSince(mine.sentAt).magnitude < 1)
        // Saved as this Mac's job: the list read again has it, once.
        #expect(ServerJobs.forTest(store).add(try record("srv1"), on: PretendServer.address)?.id == back.id)
    }

    @Test func onlyFinishedJobsThisMacSentAreNotedWhenRemoved() throws {
        var added = ServerJob.make(serverID: "srv1", state: .done, files: true)
        added.addedFromServer = true
        let failed = ServerJob.make(serverID: "srv2", state: .failed("x"))
        try save([added, failed])
        let jobs = ServerJobs.forTest(store)
        jobs.removeFromList(added)
        jobs.removeFromList(failed)
        #expect(jobs.add(try record("srv1"), on: PretendServer.address)?.addedFromServer == true)
        #expect(jobs.add(try record("srv2"), on: PretendServer.address)?.addedFromServer == true)
    }

    @Test func aJobDeletedFromTheServerIsNoLongerNoted() async throws {
        let mine = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([mine])
        try await PretendServer.run({ request in request.method == "DELETE" ? .json("{}") : .notFound }) {
            let jobs = ServerJobs.forTest(store)
            jobs.removeFromList(mine)
            let back = try #require(jobs.add(try record("srv1"), on: PretendServer.address))
            try await jobs.deleteFromServer(back)
            // Someone sends a job the server happens to give the same id: it isn't this Mac's.
            #expect(jobs.add(try record("srv1"), on: PretendServer.address)?.addedFromServer == true)
        }
    }

    @Test func removedJobsANewerVersionNotedAreKept() throws {
        let newer = #"{"serverID": "srv9", "server": "http://127.0.0.1:59999", "fromTheFuture": true}"#
        let removedFile = folder.url.appending(path: "removed-jobs.json")
        try Data("[\(newer)]".utf8).write(to: removedFile)
        let mine = ServerJob.make(serverID: "srv1", state: .done, files: true)
        try save([mine])
        let jobs = ServerJobs.forTest(store)
        jobs.removeFromList(mine)
        let kept = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: removedFile)) as? [[String: Any]])
        #expect(kept.count == 2)
        #expect(kept.contains { $0["fromTheFuture"] as? Bool == true })
        #expect(kept.contains { $0["serverID"] as? String == "srv1" && $0["scanName"] != nil })
    }

    @Test func aListOfRemovedJobsIsNeverNeededToLoad() throws {
        try save([.make(state: .done, files: true)])
        let jobs = ServerJobs.forTest(store) // saved before removed jobs were noted: no such file
        #expect(jobs.jobs.count == 1)
        try Data("not a list".utf8).write(to: folder.url.appending(path: "removed-jobs.json"))
        #expect(ServerJobs.forTest(store).jobs.count == 1)
    }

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

    @Test func removingAJobSaysWhatItDoes() {
        var lost = ServerJob.make(serverID: nil, state: .failed("The scan was sent, but the server's reply didn't arrive"))
        lost.replyLost = true
        #expect(SidebarView.removeHelp(lost) == "Take this job off the list. The server may still have it: check Browse Server… before sending the scan again.")
        #expect(SidebarView.removeHelp(ServerJob.make(serverID: nil, state: .failed("Can't reach the server"))) == "Take this job off the list. The server never got it.")
        #expect(SidebarView.removeHelp(ServerJob.make(state: .failed("x"))) == "Deletes the job and all its results from the server")
        #expect(SidebarView.removeHelp(ServerJob.make(state: .done)) == "Take this job off this Mac's list, or delete it from the server")
        var added = ServerJob.make(state: .done, files: true)
        added.addedFromServer = true
        #expect(SidebarView.removeHelp(added) == "Take this job off this Mac's list. The server keeps it, and Browse Server… brings it back.")
        #expect(SidebarView.removeTitle(ServerJob.make(serverID: nil, state: .uploading(progress: 0.2))) == "Stop Sending")
        #expect(SidebarView.removeTitle(ServerJob.make(state: .inQueue)) == "Remove…")
        #expect(SidebarView.removeTitle(lost) == "Remove")
        #expect(SidebarView.removeTitle(ServerJob.make(state: .failed("x"))) == "Delete")
        #expect(SidebarView.removeTitle(ServerJob.make(state: .done)) == "Remove…") // asks how
        #expect(SidebarView.removeTitle(added) == "Remove")
    }

    @Test func theRemoveDialogNamesItsButtonsAsTheyAre() {
        #expect(SidebarView.removeDialogMessage == "Remove from List only takes it off this Mac's list: the server keeps it, and Browse Server… can bring it back. Delete from Server… deletes it and its results on the server, for everyone.")
    }

    @Test func removingAJobAsksHowOnlyWhenItCanBeDeletedFromTheServer() {
        var added = ServerJob.make(state: .done, files: true)
        added.addedFromServer = true
        #expect(SidebarView.removal(of: ServerJob.make(serverID: nil, state: .uploading(progress: 0.2))) == .stopSending)
        #expect(SidebarView.removal(of: ServerJob.make(state: .inProgress)) == .askToForget)
        #expect(SidebarView.removal(of: ServerJob.make(serverID: nil, state: .failed("x"))) == .removeFromList)
        #expect(SidebarView.removal(of: ServerJob.make(state: .failed("x"))) == .askToDelete)
        #expect(SidebarView.removal(of: ServerJob.make(state: .done, files: true)) == .askHow)
        #expect(SidebarView.removal(of: added) == .removeFromList) // someone else's: never deleted from here
    }

    @Test func theRenameSheetSaysWhatRenamingDoes() {
        var added = ServerJob.make(state: .done, files: true)
        added.addedFromServer = true
        #expect(SidebarView.renameMessage(for: added).hasPrefix("This renames it on the server for everyone."))
        #expect(SidebarView.renameMessage(for: ServerJob.make(state: .done)).hasPrefix("Renames the job on the server"))
        #expect(SidebarView.renameMessage(for: ServerJob.make(state: .inQueue)).contains("once the job is done"))
        #expect(SidebarView.renameMessage(for: ServerJob.make(serverID: nil, state: .failed("x"))).hasPrefix("Renames the job and its scan in this app only"))
        for job in [added, ServerJob.make(state: .done), ServerJob.make(state: .inQueue)] {
            #expect(SidebarView.renameMessage(for: job).hasSuffix("Up to \(ServerJobs.maxNameLength) characters."))
        }
    }

    @Test func whichOfAJobsFilesAreShown() {
        func file(_ id: String, _ type: String, _ style: String? = nil) -> ServerClient.FileRecord {
            ServerClient.FileRecord(id: id, fileType: type, meshStyle: style)
        }
        var job = ServerJob.make(state: .done)
        job.resultFiles = [file("t", "label_table"), file("c", "mz3", "coloured"), file("x", "mz3", "textured")]
        #expect(job.labelTableFile?.id == "t")
        #expect(job.meshPartsFile == nil)
        job.resultFiles.append(file("p", "mesh_parts"))
        #expect(job.meshPartsFile?.id == "p")
        job.resultFiles.removeLast()
        #expect(job.shownMesh?.id == "x")
        job.resultFiles = [file("c", "mz3")]
        #expect(job.shownMesh == nil) // a model without a style isn't shown
    }

    @Test func onlyTheTexturedMeshIsShown() {
        var job = ServerJob.make(state: .done)
        job.resultFiles = [ServerClient.FileRecord(id: "c", fileType: "mz3", meshStyle: "coloured"),
                           ServerClient.FileRecord(id: "x", fileType: "mz3", meshStyle: "textured")]
        #expect(job.shownMesh?.id == "x")
        job.resultFiles.removeLast()
        #expect(job.shownMesh == nil) // a coloured model alone isn't shown
    }
}

extension ServerJobs {
    /// The job lists the tests have made, by the file of the suite that made them. A list keeps checking on its
    /// waiting jobs for as long as it has any, even after its test is over, so each test starts by stopping the
    /// last ones (`stopTestLists`). Each suite stops only its own: the suites are `.serialized` within themselves,
    /// but if Swift Testing ever ran suites side by side, one suite must not stop another's lists mid-test.
    private static var testLists: [String: [ServerJobs]] = [:]

    /// A job list for a test, saved at `store`, that the next test of the same suite stops.
    static func forTest(_ store: URL, suite: String = #fileID) -> ServerJobs {
        let jobs = ServerJobs(storeURL: store)
        testLists[suite, default: []].append(jobs)
        return jobs
    }

    /// Takes every job off the lists the calling suite's tests made, so none of them is still checked on.
    static func stopTestLists(suite: String = #fileID) {
        for list in testLists.removeValue(forKey: suite) ?? [] {
            for job in list.jobs { list.remove(job) }
        }
    }
}

/// Stops the job lists a suite's tests made as each test ends (see `ServerJobs.forTest`), so none keeps asking the
/// pretend server about its jobs while a test of another suite is using it. Suites that make job lists use it.
nonisolated struct StopsJobLists: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    @concurrent func provideScope(for test: Test, testCase: Test.Case?,
                                  performing function: @concurrent @Sendable () async throws -> Void) async throws {
        let suite = test.sourceLocation.fileID
        do {
            try await function()
        } catch {
            await MainActor.run { ServerJobs.stopTestLists(suite: suite) }
            throw error
        }
        await MainActor.run { ServerJobs.stopTestLists(suite: suite) }
    }
}

extension Trait where Self == StopsJobLists {
    static var stopsJobLists: Self { Self() }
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
