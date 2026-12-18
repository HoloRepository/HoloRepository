import Foundation
import Testing
@testable import HoloRepository

/// Talking to the server: the requests the app sends, and how it reads the replies (with a pretend server).
@Suite(.serialized)
struct ServerClientTests {
    let client = ServerClient(baseURL: PretendServer.address)

    // MARK: - Add-ons

    private static let licenceAddons: Set<String> = ["heart_chambers", "coronary_arteries", "abdominal_arteries",
                                                     "venous_sinuses", "brain_regions"]

    @Test func theAddonsAreTheServersTwelve() {
        #expect(ServerClient.Addon.allCases.map(\.rawValue) == [
            "kidney", "liver", "heart_chambers", "lung_vessels", "airway_wall", "neck_vessels", "larynx",
            "coronary_arteries", "abdominal_arteries", "venous_sinuses", "brain_regions", "head_glands"])
        #expect(ServerClient.Addon.allCases.allSatisfy { !$0.title.isEmpty && !$0.help.isEmpty })
        #expect(Set(ServerClient.Addon.allCases.map(\.title)).count == 12)
    }

    @Test func fiveAddonsNeedALicence() {
        let needing = Set(ServerClient.Addon.allCases.filter(\.needsLicence).map(\.rawValue))
        #expect(needing == Self.licenceAddons)
    }

    @Test func everyAddonIsInOneGroup() {
        #expect(ServerClient.Addon.Group.allCases.map(\.title) == ["Blood vessels and heart", "Other structures"])
        let grouped = ServerClient.Addon.Group.allCases.flatMap { group in ServerClient.Addon.allCases.filter { $0.group == group } }
        #expect(Set(grouped).count == 12)
        #expect(ServerClient.Addon.kidney.group == .structures)
        #expect(ServerClient.Addon.liver.group == .circulatory)
        #expect(ServerClient.Addon.heartChambers.group == .circulatory)
    }

    @Test func aJobSavedWithTheOldTwoAddonsStillLoads() throws {
        let job = ServerJob(id: UUID(), serverID: "job1", server: PretendServer.address, scanName: "Scan", scanID: UUID(),
                            addons: [.kidney], sentAt: .now, state: .done)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var saved = try #require(JSONSerialization.jsonObject(with: encoder.encode(job)) as? [String: Any])
        saved["addons"] = ["kidney"]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let loaded = try decoder.decode(ServerJob.self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(loaded.addons == [.kidney])
    }

    // MARK: - Server addresses

    @Test func addressesAreTidiedUp() {
        #expect(ServerClient(address: "127.0.0.1:8000")?.baseURL.absoluteString == "http://127.0.0.1:8000")
        #expect(ServerClient(address: "  http://server:8000/// ")?.baseURL.absoluteString == "http://server:8000")
        #expect(ServerClient(address: "https://holo.example.org")?.baseURL.absoluteString == "https://holo.example.org")
    }

    @Test func unusableAddressesAreRefused() {
        #expect(ServerClient(address: "") == nil)
        #expect(ServerClient(address: "   ") == nil)
        #expect(ServerClient(address: "ftp://server:21") == nil)
    }

    @Test func twoWaysOfWritingOneServerAreTheSame() {
        let local = URL(string: "http://127.0.0.1:8000")!
        #expect(ServerClient.sameServer(local, URL(string: "http://localhost:8000/")))
        #expect(ServerClient.sameServer(URL(string: "http://server")!, URL(string: "http://SERVER:80")))
        #expect(ServerClient.sameServer(URL(string: "https://server")!, URL(string: "https://server:443")))
        #expect(!ServerClient.sameServer(local, URL(string: "http://127.0.0.1:8001")))
        #expect(!ServerClient.sameServer(local, URL(string: "https://127.0.0.1:8000")))
        #expect(!ServerClient.sameServer(local, nil))
    }

    // MARK: - Connecting

    @Test func aHoloRepositoryServerIsRecognised() async throws {
        let requests = try await PretendServer.run({ _ in
            .json(#"{"paths": {"/new-job": {}, "/job-status": {}, "/records": {}, "/files/{file_id}": {}, "/other": {}}}"#)
        }) {
            try await client.checkConnection()
        }
        #expect(requests.map(\.url.path) == ["/openapi.json"])
    }

    @Test func anotherServerIsNotTakenForOne() async throws {
        try await PretendServer.run({ _ in .json(#"{"paths": {"/records": {}}}"#) }) {
            let error = await #expect(throws: ServerError.self) { try await client.checkConnection() }
            #expect(error?.message == "That address answered, but it isn't a HoloRepository server.")
        }
    }

    @Test func anAddressWithAPathOrAnotherWebServerSaysItIsNotOne() async throws {
        try await PretendServer.run({ _ in .notFound }) {
            let docs = try #require(ServerClient(address: "http://127.0.0.1:59999/docs"))
            let error = await #expect(throws: ServerError.self) { try await docs.checkConnection() }
            #expect(error?.message == "That address answered, but it isn't a HoloRepository server. Use just the server's host and port, like \(ServerClient.defaultAddress).")
        }
        try await PretendServer.run({ _ in PretendServer.Reply(status: 404, body: Data("<html>Not here</html>".utf8), contentType: "text/html") }) {
            let error = await #expect(throws: ServerError.self) { try await client.checkConnection() }
            #expect(error?.message.hasPrefix("That address answered, but it isn't a HoloRepository server.") == true)
        }
    }

    @Test func aServerFaultWhileCheckingKeepsItsOwnMessage() async throws {
        try await PretendServer.run({ _ in .json(#"{"detail": "The database is locked."}"#, status: 500) }) {
            let error = await #expect(throws: ServerError.self) { try await client.checkConnection() }
            #expect(error?.message == "The database is locked.")
        }
        try await PretendServer.run({ _ in PretendServer.Reply(status: 502, body: Data("<html>Bad gateway</html>".utf8), contentType: "text/html") }) {
            let error = await #expect(throws: ServerError.self) { try await client.checkConnection() }
            #expect(error?.message == "The server returned an error (502).")
        }
    }

    // MARK: - Jobs

    @Test func aWaitingJobsPlaceAndTimeLeftAreRead() async throws {
        var status: ServerClient.JobStatus?
        let requests = try await PretendServer.run({ _ in
            .json(#"{"status": "in_queue", "msg": "Waiting", "queue_position": 2, "eta_seconds": 95}"#)
        }) {
            status = try await client.jobStatus("abc123")
        }
        #expect(status?.status == .inQueue)
        #expect(status?.queuePosition == 2)
        #expect(status?.etaSeconds == 95)
        #expect(requests.first?.url.path == "/job-status")
        #expect(requests.first?.url.query == "job_id=abc123")
    }

    @Test func aFailedJobsReasonIsRead() async throws {
        var status: ServerClient.JobStatus?
        try await PretendServer.run({ _ in .json(#"{"status": "error", "msg": "The scan has no CT in it."}"#) }) {
            status = try await client.jobStatus("abc123")
        }
        #expect(status?.status == .error)
        #expect(status?.msg == "The scan has no CT in it.")
        #expect(status?.queuePosition == nil)
    }

    @Test func aJobTheServerDoesntHaveIsAnError() async throws {
        try await PretendServer.run({ _ in .json(#"{"detail": "No job abc123.", "code": "job_not_found"}"#, status: 404) }) {
            let error = await #expect(throws: ServerError.self) { try await client.jobStatus("abc123") }
            #expect(error?.message == "No job abc123.")
            #expect(error?.status == 404)
        }
    }

    @Test func anErrorReplysCodeIsRead() async throws {
        try await PretendServer.run({ _ in .json(#"{"detail":"Anything","code":"record_not_found"}"#, status: 404) }) {
            let error = await #expect(throws: ServerError.self) { try await client.jobStatus("abc123") }
            #expect(error?.code == "record_not_found")
            #expect(error?.message == "Anything")
        }
        #expect(ServerError(status: 404, body: Data(#"{"detail":"No record x."}"#.utf8)).code == nil)
    }

    // MARK: - Finished jobs

    @Test func finishedJobsAndTheirFilesAreRead() async throws {
        var records: [ServerClient.Record] = []
        try await PretendServer.run({ _ in
            .json("""
            [{"id": "job1", "name": "Liver", "files": [
                {"id": "f1", "file_type": "nifti"},
                {"id": "f2", "file_type": "nifti_segmented"},
                {"id": "f3", "file_type": "mz3", "mesh_style": "textured"},
                {"id": "f4", "file_type": "something_new"}]},
             {"id": "job2", "files": []}]
            """)
        }) {
            records = try await client.records()
        }
        #expect(records.map(\.id) == ["job1", "job2"])
        #expect(records[0].name == "Liver")
        #expect(records[1].name == nil) // not renamed, or an older server
        #expect(records[0].files.count == 4)

        var job = ServerJob(id: UUID(), serverID: "job1", server: PretendServer.address, scanName: "Scan", scanID: UUID(),
                            addons: [], sentAt: .now, state: .done)
        job.resultFiles = records[0].files
        #expect(job.ctFile?.id == "f1")
        #expect(job.labelsFile?.id == "f2")
        #expect(job.shownMesh?.id == "f3")
        #expect(job.labelTableFile == nil)
        #expect(job.hasResults)
    }

    @Test func aReplyFromAnotherVersionOfTheServerIsExplained() async throws {
        try await PretendServer.run({ _ in .json(#"{"something": "else"}"#) }) {
            let error = await #expect(throws: ServerError.self) { try await client.records() }
            #expect(error?.message == "The server's reply couldn't be read. It may be a different version of the server.")
        }
    }

    @Test func renamingSendsTheNewName() async throws {
        let requests = try await PretendServer.run({ _ in Reply(status: 204) }) {
            try await client.renameRecord("job1", to: "Chest, 3 Jan")
        }
        let request = try #require(requests.first)
        #expect(request.method == "PATCH")
        #expect(request.url.path == "/records/job1")
        let body = try JSONSerialization.jsonObject(with: request.body) as? [String: String]
        #expect(body == ["name": "Chest, 3 Jan"])
    }

    @Test func anOlderServerThatCantRenameSaysSo() async throws {
        try await PretendServer.run({ _ in .json(#"{"detail": "Not Found"}"#, status: 404) }) {
            let error = await #expect(throws: ServerError.self) { try await client.renameRecord("job1", to: "Chest") }
            #expect(error?.message == "This server can't rename jobs. It may be an older version of the server.")
        }
    }

    @Test func deletingAJobStillRunningIsRefused() async throws {
        let requests = try await PretendServer.run({ _ in .json(#"{"detail": "Job job1 is queued or running."}"#, status: 409) }) {
            let error = await #expect(throws: ServerError.self) { try await client.deleteRecord("job1") }
            #expect(error?.message == "Job job1 is queued or running.")
            #expect(error?.status == 409)
        }
        #expect(requests.first?.method == "DELETE")
        #expect(requests.first?.url.path == "/records/job1")
    }

    // MARK: - Error messages

    @Test func theServersReasonsAreShown() {
        let validation = Data(#"{"detail": [{"msg": "Field required"}, {"msg": "Name too long"}]}"#.utf8)
        #expect(ServerError(status: 422, body: validation).message == "Field required; Name too long")
        #expect(ServerError(status: 500, body: Data()).message == "The server returned an error (500).")
        #expect(ServerError(status: 404, body: Data("<html>".utf8)).message
            == "The server couldn't find that. It may be a different version of the server.")
    }

    @Test func aServerThatIsntRunningIsExplained() {
        let address = URL(string: "http://127.0.0.1:8000")!
        let refused = ServerError(describing: URLError(.cannotConnectToHost), address: address)
        #expect(refused.message == "Can't reach the server at http://127.0.0.1:8000. Check that it's running, and that the address in Settings is right.")
        #expect(ServerError(describing: URLError(.notConnectedToInternet), address: address).message.hasPrefix("This Mac isn't connected"))
    }

    private typealias Reply = PretendServer.Reply
}
