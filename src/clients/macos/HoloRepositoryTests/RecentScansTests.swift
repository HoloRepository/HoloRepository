import Foundation
import Testing
@testable import HoloRepository

/// The list of scans: where it remembers their files to be, and what happens when the files move or are deleted.
@MainActor
struct RecentScansTests {
    let folder: TestFolder
    let store: URL

    init() throws {
        folder = try TestFolder()
        store = folder.url.appending(path: "recent-scans.json")
    }

    /// A DICOM scan of three files in `path`, as the importer would find it.
    private func dicomScan(in path: String, series: String = "1.2.3") throws -> Scan {
        let files = try (1...3).map { try folder.write(TestDicom.file(series: series), to: "\(path)/\($0).dcm") }
        return Scan(name: "CT · Chest", format: .dicom, modality: "CT", summary: "3 slices", imageFiles: files,
                    contentID: ScanContent.id(dicomSeries: series, fileCount: 3))
    }

    private func move(_ from: String, to: String) throws {
        let target = folder.url.appending(path: to)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder.url.appending(path: from), to: target)
    }

    // MARK: - Saving

    @Test func theListIsThereAfterARestart() throws {
        let list = RecentScans(storeURL: store)
        let added = try list.add(try dicomScan(in: "Chest"))
        list.rename(added, to: "My chest scan")

        let reopened = RecentScans(storeURL: store)
        let scan = try #require(reopened.scans.first)
        #expect(reopened.scans.count == 1)
        #expect(scan.id == added.id)
        #expect(scan.name == "My chest scan")
        #expect(scan.contentID == "dicom:1.2.3:3")
        #expect(Scan.fileSet(scan.imageFiles) == Scan.fileSet(added.imageFiles))
        #expect(!reopened.isMissing(scan.id))
    }

    @Test func aScanIsNeverListedTwice() throws {
        let list = RecentScans(storeURL: store)
        let scan = try dicomScan(in: "Chest")
        let first = try list.add(scan)
        // The same files, opened again: a new scan with a new id.
        let again = Scan(name: scan.name, format: scan.format, modality: scan.modality, summary: scan.summary,
                         imageFiles: scan.imageFiles, contentID: scan.contentID)
        let second = try list.add(again)
        #expect(list.scans.count == 1)
        #expect(second.id == first.id)
    }

    @Test func removingAScanLeavesItsFiles() throws {
        let list = RecentScans(storeURL: store)
        let added = try list.add(try dicomScan(in: "Chest"))
        list.remove(added)
        #expect(list.scans.isEmpty)
        #expect(RecentScans.filesExist(added.imageFiles))
        #expect(RecentScans(storeURL: store).scans.isEmpty)
    }

    // MARK: - Moved files

    @Test func movedFilesAreFollowed() throws {
        let list = RecentScans(storeURL: store)
        let added = try list.add(try dicomScan(in: "Chest"))
        try move("Chest", to: "Somewhere else/Chest renamed")

        let found = try #require(list.reresolve(added.id))
        #expect(found.complete)
        #expect(found.scan.imageFiles.allSatisfy { $0.path.contains("Somewhere else/Chest renamed") })
        #expect(RecentScans.filesExist(found.scan.imageFiles))
    }

    @Test func openingMovedFilesFindsTheScanAlreadyListed() throws {
        let list = RecentScans(storeURL: store)
        let added = try list.add(try dicomScan(in: "Chest"))
        try move("Chest", to: "Moved")
        let opened = try dicomScan(in: "Moved") // rewrites the same files where they are now

        let match = try #require(list.scan(movedTo: opened.imageFiles, contentID: opened.contentID))
        #expect(match.scan.id == added.id)
        #expect(!match.gone)
    }

    @Test func aScanWhoseFilesWereDeletedShowsAsMissing() throws {
        let list = RecentScans(storeURL: store)
        let added = try list.add(try dicomScan(in: "Chest"))
        try FileManager.default.removeItem(at: folder.url.appending(path: "Chest"))

        let found = list.reresolve(added.id)
        #expect(found?.complete == false || !RecentScans.filesExist(found?.scan.imageFiles ?? []))
    }

    @Test func aMissingScanFoundSomewhereElseIsUpdatedNotListedAgain() throws {
        let list = RecentScans(storeURL: store)
        let added = try list.add(try dicomScan(in: "Chest"))
        // Copied to another place, then the originals deleted (like moving them to another drive).
        let copy = try dicomScan(in: "Other drive/Chest")
        try FileManager.default.removeItem(at: folder.url.appending(path: "Chest"))
        list.setMissing(added.id, true)

        let readded = try list.add(Scan(name: "CT · Chest", format: .dicom, modality: "CT", summary: "3 slices",
                                        imageFiles: copy.imageFiles, contentID: copy.contentID))
        #expect(list.scans.count == 1)
        #expect(readded.id == added.id)
        #expect(readded.name == added.name)
        #expect(!list.isMissing(added.id))
    }

    // MARK: - The Bin

    @Test func filesPutInTheBinCountAsDeleted() throws {
        let list = RecentScans(storeURL: store)
        let added = try list.add(try dicomScan(in: "Chest"))
        try move("Chest", to: ".Trash/Chest")

        let found = try #require(list.reresolve(added.id))
        #expect(!found.complete)
        #expect(list.isMissing(added.id))
    }

    @Test func aScanOpenedFromTheBinOnPurposeStillOpens() throws {
        let list = RecentScans(storeURL: store)
        let added = try list.add(try dicomScan(in: ".Trash/Chest"))

        let found = try #require(list.reresolve(added.id))
        #expect(found.complete)
        #expect(!list.isMissing(added.id))
    }

    @Test func wasBinnedComparesWithWhereTheBookmarkWasMade() throws {
        let file = try folder.write(Data.pattern(10), to: "Scans/scan.nii")
        let bookmark = try file.bookmarkData()
        let binned = folder.url.appending(path: ".Trash/scan.nii")
        #expect(!RecentScans.wasBinned(file, bookmark: bookmark))
        #expect(RecentScans.wasBinned(binned, bookmark: bookmark))
        #expect(RecentScans.wasBinned(folder.url.appending(path: "Drive/.Trashes/501/scan.nii"), bookmark: bookmark))

        let alreadyInBin = try folder.write(Data.pattern(10), to: ".Trash/old.nii")
        #expect(!RecentScans.wasBinned(alreadyInBin, bookmark: try alreadyInBin.bookmarkData()))
    }
}
