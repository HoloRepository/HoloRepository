import Foundation
import Observation

/// The finished jobs on the server, for the Browse Server window: every job anyone sent, not only this Mac's.
/// One is shared by every window, like `ServerJobs`.
@Observable final class ServerBrowser {
    enum State: Equatable {
        case loading
        case loaded
        /// The reason, as the server client words it.
        case failed(String)
    }

    private(set) var state: State = .loading
    /// The server's finished jobs, in its order (newest first).
    private(set) var records: [ServerClient.Record] = []
    var search = ""

    @ObservationIgnored private let serverJobs: ServerJobs
    /// The server address from Settings, nil when none has been set.
    @ObservationIgnored private let address: () -> String?
    /// Counts the fetches, so only the latest one writes the list.
    @ObservationIgnored private var latestFetch = 0
    /// How many fetches are on their way.
    @ObservationIgnored private var fetching = 0
    /// What this Mac renamed (a name) or deleted (nil) while a fetch was on its way: the server may have sent
    /// its list before, so these are made again on it.
    @ObservationIgnored private var changedMeanwhile: [(id: String, name: String?)] = []
    /// Counts the changes of address, so only the last one, once typing has stopped, is acted on.
    @ObservationIgnored private var addressChanges = 0
    /// How long the address in Settings must stay the same before the new server is asked. The tests shorten it.
    static var addressPause: Duration = .milliseconds(600)

    init(serverJobs: ServerJobs, address: @escaping () -> String? = { UserDefaults.standard.string(forKey: ServerSettings.addressKey) }) {
        self.serverJobs = serverJobs
        self.address = address
        server = ServerClient(address: address() ?? ServerClient.defaultAddress)?.baseURL
        // A job this Mac renames or deletes changes in the list at once, without asking the server again.
        serverJobs.recordChanged = { [weak self] server, id, name in
            self?.recordChanged(on: server, id: id, name: name)
        }
    }

    private func recordChanged(on server: URL, id: String, name: String?) {
        guard ServerClient.sameServer(server, self.server) else { return }
        if fetching > 0 { changedMeanwhile.append((id, name)) }
        records = Self.changing(records, id: id, name: name)
    }

    /// The list with a job renamed (a name) or taken out (nil).
    private static func changing(_ records: [ServerClient.Record], id: String, name: String?) -> [ServerClient.Record] {
        var records = records
        guard let index = records.firstIndex(where: { $0.id == id }) else { return records }
        if let name {
            let old = records[index]
            records[index] = ServerClient.Record(id: old.id, files: old.files, name: name)
        } else {
            records.remove(at: index)
        }
        return records
    }

    /// The server the list is from, as the sidebar names it ("This Mac", or its host and port). Nil without a usable address.
    var serverName: String? {
        server.map(ServerStatus.name(of:))
    }

    /// Called when the address in Settings changes: a list from another server is replaced by the new server's,
    /// once the address has stayed the same for a moment, so each key typed doesn't ask a server.
    func addressChanged() async {
        addressChanges += 1
        let mine = addressChanges
        try? await Task.sleep(for: Self.addressPause)
        guard mine == addressChanges else { return }
        let now = ServerClient(address: address() ?? ServerClient.defaultAddress)?.baseURL
        guard !Self.same(now, server) || now == nil else { return }
        await refresh()
    }

    /// The server the list was fetched from (before the first fetch, the one set in Settings). Used to tell which
    /// jobs are this Mac's and to open them, so changing Settings meanwhile can't mix up two servers.
    private(set) var server: URL?

    /// The jobs whose name (as shown, see `name(of:)`) or id holds what was typed in the search field, ignoring
    /// case and accents.
    var shown: [ServerClient.Record] {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return records }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return records.filter {
            $0.id.range(of: words, options: options) != nil || name(of: $0)?.range(of: words, options: options) != nil
        }
    }

    /// Whether this Mac sent the job: its list has a job with that id on the same server.
    func isFromThisMac(_ record: ServerClient.Record) -> Bool {
        serverJobs.jobs.contains { $0.serverID == record.id && $0.addedFromServer != true
            && ServerClient.sameServer($0.server, server) }
    }

    /// The name a row shows: a name this Mac is waiting to give the job (shown at once, as everywhere else),
    /// else the server's, else for a job this Mac sent, the name this Mac uses for it (the scan's name, say). Nil
    /// when none of them has one.
    func name(of record: ServerClient.Record) -> String? {
        let listed = serverJobs.jobs.filter { $0.serverID == record.id && ServerClient.sameServer($0.server, server) }
        if let waiting = listed.lazy.compactMap(\.nameToSend).first { return waiting }
        if let name = record.name { return name }
        return listed.first { $0.addedFromServer != true }?.displayName
    }

    /// Asks the server for its list again (never from the cache). The old list stays on show meanwhile.
    func refresh() async {
        latestFetch += 1
        let mine = latestFetch
        let server = ServerClient(address: address() ?? ServerClient.defaultAddress)?.baseURL
        // A list from another server is dropped now, so none of its rows can be opened against this one.
        // (The same server written another way, "localhost" for "127.0.0.1" say, keeps it.)
        if !Self.same(server, self.server) { records = [] }
        self.server = server
        guard let server else {
            records = []
            let typed = (address() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            state = .failed(typed.isEmpty ? "No server address is set. Add one in Settings."
                                          : "The server address “\(typed)” isn't a usable address.")
            return
        }
        if records.isEmpty { state = .loading }
        if fetching == 0 { changedMeanwhile = [] }
        fetching += 1
        defer { fetching -= 1 }
        do {
            var list = try await serverJobs.records(on: server, maxAge: .zero)
            guard mine == latestFetch else { return }
            // A job renamed or deleted here while the list was on its way never comes back as it was.
            for change in changedMeanwhile { list = Self.changing(list, id: change.id, name: change.name) }
            records = list
            state = .loaded
        } catch {
            guard mine == latestFetch else { return }
            records = []
            state = .failed((error as? ServerError)?.message ?? error.localizedDescription)
        }
    }

    private static func same(_ a: URL?, _ b: URL?) -> Bool {
        guard let a else { return b == nil }
        return ServerClient.sameServer(a, b)
    }
}
