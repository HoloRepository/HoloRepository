import Foundation

/// Where the app keeps its saved lists (`recent-scans.json`, `server-jobs.json`, and `removed-jobs.json`, the
/// finished jobs taken off the list, see `RemovedJob`):
///
///     ~/Library/Containers/uk.ac.ucl.holorepository2027.macos/Data/
///         Library/Application Support/HoloRepository2027/
///
/// While the app is running its tests, the lists go in a throwaway folder instead, so running the tests
/// never changes the user's own lists.
nonisolated enum SavedLists {
    /// True when the app was started to run its tests.
    static let isRunningTests = runningTests(ProcessInfo.processInfo.environment, testingLoaded: NSClassFromString("XCTestCase") != nil)

    /// Whether the app runs its tests: Xcode says so in the environment (in more than one way, depending on how the
    /// tests are run), or the testing framework is already loaded.
    static func runningTests(_ environment: [String: String], testingLoaded: Bool) -> Bool {
        testingLoaded || environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
    }

    static let folder: URL = {
        let folder: URL
        if isRunningTests {
            folder = URL.temporaryDirectory.appending(path: "HoloRepositoryTests-lists", directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: folder) // empty lists for every test run
        } else {
            // Still "HoloRepository2027": the folder from before the app was renamed, so saved lists carry over.
            folder = URL.applicationSupportDirectory.appending(path: "HoloRepository2027", directoryHint: .isDirectory)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// Saved entries this version can't read, as they were saved, with where each was in the list.
    typealias Unreadable = [(position: Int, entry: Any)]

    /// Reads a saved list entry by entry. Returns the entries this version can read, and the ones it can't
    /// (written by a newer version of the app, say) as they were saved, so `encode` can keep them. Nil when
    /// the file isn't a list at all.
    static func read<Entry: Decodable>(_ type: Entry.Type, from data: Data,
                                       using decoder: JSONDecoder) -> (entries: [Entry], unreadable: Unreadable)? {
        guard let lossy = try? decoder.decode([Lossy<Entry>].self, from: data) else { return nil }
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [Any] ?? []
        let unreadable = lossy.indices.filter { lossy[$0].value == nil && $0 < raw.count }.map { (position: $0, entry: raw[$0]) }
        return (lossy.compactMap(\.value), unreadable)
    }

    /// Reads a saved list file (see `read`). Nil when there is none, or it isn't a list at all: then, unless it is
    /// empty, it is moved aside (to `server-jobs.unreadable.json`, say) first, so the next save can't write over
    /// it, and it can still be recovered.
    static func load<Entry: Decodable>(_ type: Entry.Type, from url: URL,
                                       using decoder: JSONDecoder) -> (entries: [Entry], unreadable: Unreadable)? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let saved = read(type, from: data, using: decoder) { return saved }
        if !data.isEmpty { setAside(url) }
        return nil
    }

    /// Where a list that couldn't be read is kept: `name.unreadable.json`, or `name.unreadable-2.json` and so on
    /// if that is taken, so an earlier one is never written over.
    static func asideURL(for url: URL) -> URL {
        let name = url.deletingPathExtension().lastPathComponent
        let folder = url.deletingLastPathComponent()
        var aside = folder.appending(path: "\(name).unreadable.json")
        var number = 2
        while FileManager.default.fileExists(atPath: aside.path) {
            aside = folder.appending(path: "\(name).unreadable-\(number).json")
            number += 1
        }
        return aside
    }

    private static func setAside(_ url: URL) {
        try? FileManager.default.moveItem(at: url, to: asideURL(for: url))
    }

    /// Writes a list with the entries `read` couldn't read put back where they were (as near as entries added
    /// or removed since allow), so they aren't lost.
    static func encode<Entry: Encodable>(_ entries: [Entry], keeping unreadable: Unreadable,
                                         using encoder: JSONEncoder) throws -> Data {
        let data = try encoder.encode(entries)
        guard !unreadable.isEmpty, var list = try JSONSerialization.jsonObject(with: data) as? [Any] else { return data }
        for kept in unreadable.sorted(by: { $0.position < $1.position }) {
            list.insert(kept.entry, at: min(kept.position, list.count))
        }
        return try JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys])
    }
}

/// One entry of a saved list, or nil if it can't be read (a value from a newer version of the app, or a
/// hand-edited file). Lists are read entry by entry with it (`SavedLists.read`), so one bad entry never loses the rest.
nonisolated struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
