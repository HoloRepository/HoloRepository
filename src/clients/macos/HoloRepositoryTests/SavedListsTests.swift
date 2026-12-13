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
}
