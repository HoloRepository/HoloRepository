import Foundation
import Observation

/// Whether the server answers right now. One is shared by every window (like `ServerJobs`): it checks when
/// the app starts, again every `checkInterval`, and at once when the server address in Settings changes.
@Observable final class ServerStatus {
    enum State: Equatable {
        case checking
        case connected
        /// The reason, as `ServerClient.checkConnection` words it.
        case unreachable(String)
    }

    private(set) var state: State = .checking
    /// The address last checked.
    private(set) var server: URL?

    /// The server address from Settings, nil when none has been set.
    @ObservationIgnored var address: () -> String? = { UserDefaults.standard.string(forKey: ServerSettings.addressKey) }

    /// How often the server is checked. The tests shorten it.
    static var checkInterval: Duration = .seconds(30)

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var lastAddress: String?
    /// Counts the checks, so only the latest one writes `state`.
    @ObservationIgnored private var latestCheck = 0

    /// "This Mac" for the server on this Mac, otherwise its host and port. An address that can't be used is
    /// shown as typed, or "No server set" when the field in Settings is empty.
    var serverName: String {
        let text = address()
        let url = server ?? ServerClient(address: text ?? ServerClient.defaultAddress)?.baseURL
        guard let url else {
            let typed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return typed.isEmpty ? "No server set" : typed
        }
        return Self.name(of: url)
    }

    /// "This Mac" for the server on this Mac, otherwise its host and port.
    static func name(of url: URL) -> String {
        if ServerClient.sameServer(url, URL(string: ServerClient.defaultAddress)) { return "This Mac" }
        let host = url.host(percentEncoded: false) ?? ""
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// Checks now, then every `checkInterval`, and again at once when the address in Settings changes.
    func start() {
        guard loop == nil else { return }
        lastAddress = address()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkNow()
                try? await Task.sleep(for: Self.checkInterval)
            }
        }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        checking?.cancel()
        checking = nil
        latestCheck += 1 // an answer still on its way is not wanted any more
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func settingsChanged() {
        let now = address()
        guard now != lastAddress else { return }
        lastAddress = now
        // Grey the dot at once: what it showed was about the old address.
        server = ServerClient(address: now ?? ServerClient.defaultAddress)?.baseURL
        state = .checking
        checking?.cancel()
        checking = Task { await checkNow() }
    }

    /// An answer from Settings' Test Connection: the dot shows it too, so the two never disagree. Only for the
    /// address in Settings now; a check of the dot's own still on its way is overtaken by it.
    func record(_ answer: State, for tested: String) {
        guard tested == address() ?? ServerClient.defaultAddress, let client = ServerClient(address: tested) else { return }
        latestCheck += 1
        server = client.baseURL
        state = answer
    }

    /// Asks the server whether it is there, and updates `state`. If another check starts meanwhile,
    /// or this one is cancelled, its answer is dropped.
    func checkNow() async {
        latestCheck += 1
        let mine = latestCheck
        let text = address() ?? ServerClient.defaultAddress
        guard let client = ServerClient(address: text) else {
            server = nil
            let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            state = .unreachable(typed.isEmpty ? "No server address is set. Add one in Settings."
                                               : "The server address “\(typed)” isn't a usable address.")
            return
        }
        server = client.baseURL
        let result: State
        do {
            try await client.checkConnection()
            result = .connected
        } catch {
            result = .unreachable(error.localizedDescription)
        }
        guard mine == latestCheck, !Task.isCancelled else { return }
        state = result
    }
}
