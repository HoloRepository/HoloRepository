import Foundation

/// Where the app keeps its saved lists (`recent-scans.json`, `server-jobs.json`):
///
///     ~/Library/Containers/uk.ac.ucl.holorepository2027.macos/Data/
///         Library/Application Support/HoloRepository2027/
///
/// While the app is running its tests, the lists go in a throwaway folder instead, so running the tests
/// never changes the user's own lists.
nonisolated enum SavedLists {
    /// True when the app was started to run its tests.
    static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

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
}
