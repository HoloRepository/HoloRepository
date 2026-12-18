import Foundation
import Testing
@testable import HoloRepository

/// Whether the server is up: the check, the name shown for it, and checking again when the address changes.
@MainActor @Suite(.serialized)
struct ServerStatusTests {
    private nonisolated static let openAPI = #"{"paths": {"/new-job": {}, "/job-status": {}, "/records": {}, "/files/{file_id}": {}}}"#
    private static let offServer = "http://127.0.0.1:59998"

    @Test func aServerThatAnswersIsConnected() async throws {
        try await PretendServer.run({ _ in .json(Self.openAPI) }) {
            let status = ServerStatus()
            status.address = { PretendServer.address.absoluteString }
            #expect(status.state == .checking)
            await status.checkNow()
            #expect(status.state == .connected)
            #expect(status.server.map { ServerClient.sameServer($0, PretendServer.address) } == true)
        }
    }

    @Test func aServerThatIsOffIsUnreachableWithTheReason() async {
        let status = ServerStatus()
        status.address = { Self.offServer }
        await status.checkNow()
        if case .unreachable(let why) = status.state {
            #expect(why.hasPrefix("Can't reach the server at http://127.0.0.1:59998"))
        } else {
            Issue.record("Expected unreachable, got \(status.state)")
        }
    }

    @Test func anAddressThatIsNotUsableIsUnreachable() async {
        let status = ServerStatus()
        status.address = { "ftp://nowhere" }
        await status.checkNow()
        #expect(status.state == .unreachable("The server address “ftp://nowhere” isn't a usable address."))
        status.address = { "  " }
        await status.checkNow()
        #expect(status.state == .unreachable("No server address is set. Add one in Settings."))
    }

    @Test func voiceOverSaysWhyTheServerCanNotBeReachedOnce() {
        #expect(SidebarView.spokenStatus(.unreachable("Can't reach the server at http://x:1. Check that it's running.")) == "Can't reach the server at http://x:1. Check that it's running.")
        #expect(SidebarView.spokenStatus(.unreachable("The disk is full.")) == "Can't reach the server: The disk is full.")
        #expect(SidebarView.spokenStatus(.connected) == "Connected")
    }

    @Test func thisMacIsCalledThisMac() {
        let status = ServerStatus()
        status.address = { nil }
        #expect(status.serverName == "This Mac")
        status.address = { "http://localhost:8000" }
        #expect(status.serverName == "This Mac")
        status.address = { "http://10.0.0.5:8000" }
        #expect(status.serverName == "10.0.0.5:8000")
    }

    @Test func anEmptyOrUnusableAddressIsNotThisMac() async {
        let status = ServerStatus()
        status.address = { "" }
        #expect(status.serverName == "No server set")
        await status.checkNow()
        #expect(status.serverName == "No server set")
        status.address = { "  ftp://nowhere " }
        await status.checkNow()
        #expect(status.serverName == "ftp://nowhere")
    }

    @Test func theDotGoesGreyWhileTheNewAddressIsChecked() async throws {
        let before = ServerStatus.checkInterval
        ServerStatus.checkInterval = .seconds(60)
        defer { ServerStatus.checkInterval = before }
        try await PretendServer.run({ _ in .json(Self.openAPI, delay: 0.5) }) {
            let status = ServerStatus()
            status.address = { Self.offServer }
            status.start()
            defer { status.stop() }
            #expect(await waitUntil(3) {
                if case .unreachable = status.state { return true }
                return false
            })
            status.address = { PretendServer.address.absoluteString }
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
            #expect(status.state == .checking)
            #expect(status.serverName == "127.0.0.1:59999")
            #expect(await waitUntil(3) { status.state == .connected })
        }
    }

    @Test func settingsTestConnectionShowsOnTheDotToo() async throws {
        try await PretendServer.run({ _ in .json(Self.openAPI, delay: 0.5) }) {
            let status = ServerStatus()
            let address = PretendServer.address.absoluteString
            status.address = { address }
            // An answer about another address isn't about the server in Settings.
            status.record(.connected, for: Self.offServer)
            #expect(status.state == .checking)

            // Settings answers while the dot's own check is on its way: the newer answer stays.
            let own = Task { await status.checkNow() }
            try await Task.sleep(for: .milliseconds(100))
            status.record(.unreachable("Settings couldn't reach it"), for: address)
            #expect(status.state == .unreachable("Settings couldn't reach it"))
            await own.value
            #expect(status.state == .unreachable("Settings couldn't reach it"))

            status.record(.connected, for: address)
            #expect(status.state == .connected)
        }
        // With no address set, Settings tests the server on this Mac.
        let status = ServerStatus()
        status.address = { nil }
        status.record(.connected, for: ServerClient.defaultAddress)
        #expect(status.state == .connected && status.serverName == "This Mac")
    }

    @Test func aCancelledCheckSaysNothing() async throws {
        try await PretendServer.run({ _ in .json(Self.openAPI, delay: 0.5) }) {
            let status = ServerStatus()
            status.address = { PretendServer.address.absoluteString }
            let task = Task { await status.checkNow() }
            try await Task.sleep(for: .milliseconds(100))
            task.cancel()
            await task.value
            #expect(status.state == .checking)
        }
    }

    @Test func aNewAddressIsCheckedAtOnce() async throws {
        let before = ServerStatus.checkInterval
        ServerStatus.checkInterval = .seconds(60)
        defer { ServerStatus.checkInterval = before }
        try await PretendServer.run({ _ in .json(Self.openAPI) }) {
            let status = ServerStatus()
            status.address = { PretendServer.address.absoluteString }
            status.start()
            defer { status.stop() }
            #expect(await waitUntil(3) { status.state == .connected })
            status.address = { Self.offServer }
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
            #expect(await waitUntil(3) {
                if case .unreachable = status.state { return true }
                return false
            })
        }
    }

    @Test func checksRepeatUntilStopped() async throws {
        let before = ServerStatus.checkInterval
        ServerStatus.checkInterval = .milliseconds(50)
        defer { ServerStatus.checkInterval = before }
        // Only the checks count: a job list left by another suite's test could ask the pretend server about its jobs.
        func checks() -> Int { PretendServer.requests.filter { $0.url.path == "/openapi.json" }.count }
        try await PretendServer.run({ _ in .json(Self.openAPI) }) {
            let status = ServerStatus()
            status.address = { PretendServer.address.absoluteString }
            status.start()
            #expect(await waitUntil(5) { checks() >= 3 })
            status.stop()
            // A check already on its way may still arrive: wait until none has for one check's time.
            var asked = checks()
            while true {
                try await Task.sleep(for: .milliseconds(50))
                if checks() == asked { break }
                asked = checks()
            }
            try await Task.sleep(for: .milliseconds(200)) // four checks' time
            #expect(checks() == asked)
        }
    }
}
