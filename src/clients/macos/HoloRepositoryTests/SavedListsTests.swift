import Foundation
import Testing
@testable import HoloRepository

/// Running the tests must never change the user's own lists of scans and jobs.
struct SavedListsTests {
    @Test func testsUseAThrowawayFolder() {
        #expect(SavedLists.isRunningTests)
        #expect(SavedLists.folder.path.hasPrefix(URL.temporaryDirectory.path))
        #expect(!SavedLists.folder.path.contains("Application Support"))
    }

    @Test func testsAreNoticedHoweverTheyAreRun() {
        #expect(SavedLists.runningTests(["XCTestConfigurationFilePath": "/x"], testingLoaded: false))
        #expect(SavedLists.runningTests(["XCTestBundlePath": "/x"], testingLoaded: false))
        #expect(SavedLists.runningTests([:], testingLoaded: true))
        #expect(!SavedLists.runningTests(["HOME": "/Users/someone"], testingLoaded: false))
    }
}
