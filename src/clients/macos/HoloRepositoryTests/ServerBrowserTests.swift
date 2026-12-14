import Foundation
import Testing
@testable import HoloRepository

/// The Browse Server list: what it fetches, its order, searching it, and which jobs came from this Mac.
@MainActor @Suite(.serialized, .stopsJobLists)
struct ServerBrowserTests {
    let folder: TestFolder
    private static let offServer = "http://127.0.0.1:59998"

    init() throws {
        ServerJobs.stopTestLists()
        ServerJobs.useTestTimings()
        ServerBrowser.addressPause = .milliseconds(50)
        folder = try TestFolder()
    }

    private nonisolated static let records = """
    [{"id": "b1b1b1b1-0000", "name": "Liver Tan", "files": []},
     {"id": "a2a2a2a2-0000", "name": "Chest", "files": []},
     {"id": "c3c3c3c3-0000", "files": []}]
    """

    private func browser(_ address: String = PretendServer.address.absoluteString, jobs: [ServerJob] = []) throws -> ServerBrowser {
        let store = folder.url.appending(path: "server-jobs.json")
        if !jobs.isEmpty { try saveJobs(jobs, to: store) }
        return ServerBrowser(serverJobs: ServerJobs.forTest(store), address: { address })
    }

    @Test func jobsAreListedInTheServersOrder() async throws {
        try await PretendServer.run({ _ in .json(#"[{"id": "b", "files": []}, {"id": "a", "files": []}]"#) }) {
            let browser = try browser()
            #expect(browser.state == .loading)
            await browser.refresh()
            #expect(browser.records.map(\.id) == ["b", "a"])
            #expect(browser.state == .loaded)
        }
    }

    @Test func searchFindsJobsByNameOrID() async throws {
        try await PretendServer.run({ _ in .json(Self.records) }) {
            let browser = try browser()
            await browser.refresh()
            #expect(browser.shown.count == 3)
            browser.search = "liver"
            #expect(browser.shown.map(\.id) == ["b1b1b1b1-0000"])
            browser.search = "a2a2"
            #expect(browser.shown.map(\.id) == ["a2a2a2a2-0000"])
            browser.search = "zzz"
            #expect(browser.shown.isEmpty)
            browser.search = ""
            #expect(browser.shown.count == 3)
        }
    }

    @Test func searchIgnoresCaseAndAccents() async throws {
        try await PretendServer.run({ _ in .json(#"[{"id": "x", "name": "Café Scan", "files": []}]"#) }) {
            let browser = try browser()
            await browser.refresh()
            browser.search = "CAFE"
            #expect(browser.shown.count == 1)
        }
    }

    @Test func jobsSentFromThisMacAreMarked() async throws {
        try await PretendServer.run({ _ in .json(Self.records) }) {
            let mine = ServerJob.make(serverID: "a2a2a2a2-0000", state: .done)
            let elsewhere = ServerJob.make(serverID: "b1b1b1b1-0000", state: .done, server: URL(string: "http://127.0.0.1:59998")!)
            let browser = try browser(jobs: [mine, elsewhere])
            await browser.refresh()
            let byID = Dictionary(uniqueKeysWithValues: browser.records.map { ($0.id, $0) })
            #expect(browser.isFromThisMac(byID["a2a2a2a2-0000"]!))
            #expect(!browser.isFromThisMac(byID["c3c3c3c3-0000"]!))
            #expect(!browser.isFromThisMac(byID["b1b1b1b1-0000"]!)) // same id, other server
        }
    }

    @Test func jobsOpenedFromTheServerAreNotMarkedAsFromThisMac() async throws {
        try await PretendServer.run({ _ in .json(Self.records) }) {
            var added = ServerJob.make(serverID: "a2a2a2a2-0000", state: .done, files: true)
            added.addedFromServer = true
            let browser = try browser(jobs: [added])
            await browser.refresh()
            let chest = try #require(browser.records.first { $0.id == "a2a2a2a2-0000" })
            #expect(!browser.isFromThisMac(chest))
        }
    }

    @Test func aJobFromThisMacWithNoNameOnTheServerShowsThisMacsName() async throws {
        try await PretendServer.run({ _ in .json(Self.records) }) {
            let mine = ServerJob.make(serverID: "c3c3c3c3-0000", state: .done, scanName: "Liver CT with tumour")
            let browser = try browser(jobs: [mine])
            await browser.refresh()
            let byID = Dictionary(uniqueKeysWithValues: browser.records.map { ($0.id, $0) })
            #expect(browser.name(of: byID["c3c3c3c3-0000"]!) == "Liver CT with tumour")
            #expect(browser.name(of: byID["a2a2a2a2-0000"]!) == "Chest") // the server's name when it has one
            browser.search = "tumour" // found by the name shown
            #expect(browser.shown.map(\.id) == ["c3c3c3c3-0000"])
        }
    }

    @Test func aJobFromAnotherComputerWithNoNameHasNone() async throws {
        try await PretendServer.run({ _ in .json(Self.records) }) {
            var added = ServerJob.make(serverID: "c3c3c3c3-0000", state: .done, scanName: "Job c3c3c3c3")
            added.addedFromServer = true
            let browser = try browser(jobs: [added])
            await browser.refresh()
            let unnamed = try #require(browser.records.first { $0.id == "c3c3c3c3-0000" })
            #expect(browser.name(of: unnamed) == nil)
        }
    }

    @Test func aListFromAnotherServerIsDroppedWhenTheAddressChanges() async throws {
        try await PretendServer.run({ _ in .json(Self.records) }) {
            let address = Shared(PretendServer.address.absoluteString)
            let store = folder.url.appending(path: "server-jobs.json")
            let browser = ServerBrowser(serverJobs: ServerJobs.forTest(store), address: { address.value })
            await browser.refresh()
            #expect(browser.records.count == 3)
            address.value = Self.offServer
            await browser.refresh()
            #expect(browser.records.isEmpty)
            #expect(browser.server.map { ServerClient.sameServer($0, URL(string: Self.offServer)!) } == true)
        }
    }

    @Test func theSameServerWrittenAnotherWayKeepsItsList() async throws {
        try await PretendServer.run({ _ in .json(Self.records, delay: 0.2) }) {
            let address = Shared(PretendServer.address.absoluteString)
            let store = folder.url.appending(path: "server-jobs.json")
            let browser = ServerBrowser(serverJobs: ServerJobs.forTest(store), address: { address.value })
            await browser.refresh()
            #expect(browser.records.count == 3)
            address.value = "HTTP://127.0.0.1:59999" // the same server
            let again = Task { await browser.refresh() }
            #expect(await waitUntil { PretendServer.requests.count == 2 })
            #expect(browser.records.count == 3) // still on show while it is asked again
            await again.value
            #expect(browser.records.count == 3)
        }
    }

    @Test func aBadAddressSaysSo() async throws {
        let browser = try browser("ftp://nowhere")
        await browser.refresh()
        if case .failed(let why) = browser.state {
            #expect(why == "The server address “ftp://nowhere” isn't a usable address.")
        } else {
            Issue.record("Expected failed, got \(browser.state)")
        }
    }

    @Test func theListKeepsTheServerItCameFrom() async throws {
        try await PretendServer.run({ _ in .json(Self.records) }) {
            let address = Shared(PretendServer.address.absoluteString)
            let store = folder.url.appending(path: "server-jobs.json")
            let browser = ServerBrowser(serverJobs: ServerJobs.forTest(store), address: { address.value })
            await browser.refresh()
            address.value = "http://127.0.0.1:59998" // Settings changed while the window was open
            #expect(browser.server.map { ServerClient.sameServer($0, PretendServer.address) } == true)
        }
    }

    @Test func anEmptyAddressSaysNoServerIsSet() async throws {
        let browser = try browser("  ")
        await browser.refresh()
        #expect(browser.state == .failed("No server address is set. Add one in Settings."))
        #expect(browser.serverName == nil)
    }

    @Test func theWindowNamesTheServerItLists() throws {
        #expect(try browser().serverName == "127.0.0.1:59999")
        #expect(try browser("localhost:8000").serverName == "This Mac")
    }

    @Test func aChangeOfServerInSettingsFetchesTheNewServersList() async throws {
        try await PretendServer.run({ _ in .json(Self.records) }) {
            let address = Shared(Self.offServer)
            let store = folder.url.appending(path: "server-jobs.json")
            let browser = ServerBrowser(serverJobs: ServerJobs.forTest(store), address: { address.value })
            await browser.refresh()
            #expect(browser.records.isEmpty)
            await browser.addressChanged() // the same server: not asked again
            #expect(PretendServer.requests.isEmpty)
            address.value = PretendServer.address.absoluteString
            await browser.addressChanged()
            #expect(browser.records.count == 3)
            #expect(browser.serverName == "127.0.0.1:59999")
            address.value = "HTTP://127.0.0.1:59999/" // the same server written another way
            await browser.addressChanged()
            #expect(PretendServer.requests.count == 1)
        }
    }

    @Test func aJobDeletedOrRenamedFromThisMacChangesInTheList() async throws {
        let files = #"[{"id": "ct1", "file_type": "nifti"}]"#
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            case ("GET", "/records"): .json(#"[{"id": "srv1", "name": "Liver", "files": \#(files)}, {"id": "srv2", "name": "Chest", "files": \#(files)}]"#)
            case ("DELETE", _), ("PATCH", _): .json("{}")
            default: .notFound
            }
        }) {
            let liver = ServerJob.make(serverID: "srv1", state: .done, files: true)
            let chest = ServerJob.make(serverID: "srv2", state: .done, files: true)
            let store = folder.url.appending(path: "server-jobs.json")
            try saveJobs([liver, chest], to: store)
            let jobs = ServerJobs.forTest(store)
            let browser = ServerBrowser(serverJobs: jobs, address: { PretendServer.address.absoluteString })
            await browser.refresh()
            #expect(PretendServer.requests.filter { $0.url.path == "/records" }.count == 1) // shared with the names asked for at launch
            try await jobs.deleteFromServer(liver)
            #expect(browser.records.map(\.id) == ["srv2"])
            try await jobs.rename(chest, to: "Head")
            #expect(browser.records.first?.name == "Head")
            browser.search = "head"
            #expect(browser.shown.map(\.id) == ["srv2"])
            #expect(PretendServer.requests.filter { $0.url.path == "/records" }.count == 1) // not asked again
        }
    }

    @Test func aListOnItsWayKeepsWhatThisMacChangedMeanwhile() async throws {
        let files = #"[{"id": "ct1", "file_type": "nifti"}]"#
        try await PretendServer.run({ request in
            switch (request.method, request.url.path) {
            // Slow, and from before the changes below.
            case ("GET", "/records"): .json(#"[{"id": "srv1", "name": "Liver", "files": \#(files)}, {"id": "srv2", "name": "Chest", "files": \#(files)}]"#, delay: 0.4)
            case ("DELETE", _), ("PATCH", _): .json("{}")
            default: .notFound
            }
        }) {
            let liver = ServerJob.make(serverID: "srv1", state: .done, files: true)
            let chest = ServerJob.make(serverID: "srv2", state: .done, files: true)
            let store = folder.url.appending(path: "server-jobs.json")
            try saveJobs([liver, chest], to: store)
            let jobs = ServerJobs.forTest(store)
            let browser = ServerBrowser(serverJobs: jobs, address: { PretendServer.address.absoluteString })
            let refresh = Task { await browser.refresh() }
            #expect(await waitUntil { PretendServer.requests.filter { $0.url.path == "/records" }.count == 2 }) // with the names asked for at launch
            try await jobs.deleteFromServer(liver)
            try await jobs.rename(chest, to: "Head")
            await refresh.value
            #expect(browser.records.map(\.id) == ["srv2"])
            #expect(browser.records.first?.name == "Head")
        }
    }

    @Test func typingAnAddressAsksTheServerOnceTypingStops() async throws {
        try await PretendServer.run({ _ in .json(Self.records) }) {
            let address = Shared(Self.offServer)
            let store = folder.url.appending(path: "server-jobs.json")
            let browser = ServerBrowser(serverJobs: ServerJobs.forTest(store), address: { address.value })
            await browser.refresh()
            var typing: [Task<Void, Never>] = []
            // Each of these, asked about as it was typed, would be asked for its list.
            for typed in [PretendServer.address.absoluteString, "http://127.0.0.1:5999", PretendServer.address.absoluteString] {
                address.value = typed
                typing.append(Task { await browser.addressChanged() })
                try await Task.sleep(for: .milliseconds(10))
            }
            for task in typing { await task.value }
            #expect(browser.records.count == 3)
            #expect(PretendServer.requests.count == 1)
        }
    }

    @Test func anOffServerSaysWhy() async throws {
        let browser = try browser(Self.offServer)
        await browser.refresh()
        if case .failed(let why) = browser.state {
            #expect(why.hasPrefix("Can't reach the server at"))
        } else {
            Issue.record("Expected failed, got \(browser.state)")
        }
        #expect(browser.records.isEmpty)
    }
}
