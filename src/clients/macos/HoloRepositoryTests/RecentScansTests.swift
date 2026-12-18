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

    @Test func aRenamedScanRemembersItsNameWasChosen() throws {
        let list = RecentScans(storeURL: store)
        let renamed = try list.add(try dicomScan(in: "Chest"))
        let plain = try list.add(try dicomScan(in: "Head", series: "4.5.6"))
        #expect(!renamed.nameChosen)
        list.rename(renamed, to: "John's liver")
        #expect(list.scan(withID: renamed.id)?.nameChosen == true)

        let reopened = RecentScans(storeURL: store)
        #expect(reopened.scan(withID: renamed.id)?.nameChosen == true)
        #expect(reopened.scan(withID: plain.id)?.nameChosen == false)
    }

    @Test func renamingToTheSameNameDoesNotChooseIt() throws {
        let list = RecentScans(storeURL: store)
        let scan = try list.add(try dicomScan(in: "Chest"))
        list.rename(scan, to: "  CT · Chest ")
        #expect(list.scan(withID: scan.id)?.nameChosen == false)
        #expect(RecentScans(storeURL: store).scan(withID: scan.id)?.nameChosen == false)
    }

    @Test func aNameCanBeChosenEvenIfItIsTheSame() throws {
        let list = RecentScans(storeURL: store)
        let scan = try list.add(try dicomScan(in: "Chest"))
        list.rename(scan, to: "CT · Chest", choosing: true)
        #expect(list.scan(withID: scan.id)?.name == "CT · Chest")
        #expect(list.scan(withID: scan.id)?.nameChosen == true)
        #expect(RecentScans(storeURL: store).scan(withID: scan.id)?.nameChosen == true)
    }

    @Test func listsFromBeforeNicknamesStillLoad() throws {
        let list = RecentScans(storeURL: store)
        let added = try list.add(try dicomScan(in: "Chest"))
        // Take the new field out, as an older version wrote the list.
        var entries = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
        for index in entries.indices { entries[index].removeValue(forKey: "nameChosen") }
        try JSONSerialization.data(withJSONObject: entries).write(to: store)
        #expect(!String(decoding: try Data(contentsOf: store), as: UTF8.self).contains("nameChosen"))

        let reopened = RecentScans(storeURL: store)
        #expect(reopened.scan(withID: added.id)?.nameChosen == false)
    }

    @Test func aScanThisVersionCantReadIsSkippedAndKept() throws {
        let list = RecentScans(storeURL: store)
        let kept = try list.add(try dicomScan(in: "Chest"))
        _ = try list.add(try dicomScan(in: "Head", series: "4.5.6"))
        // A format from a newer version of the app.
        var entries = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
        entries[0]["format"] = "future"
        try JSONSerialization.data(withJSONObject: entries).write(to: store)

        let reopened = RecentScans(storeURL: store)
        #expect(reopened.scans.map(\.id) == [kept.id])
        reopened.rename(kept, to: "Renamed") // saves the list
        let written = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
        #expect(written.count == 2)
        #expect(written.contains { $0["format"] as? String == "future" })
        #expect(RecentScans(storeURL: store).scans.map(\.name) == ["Renamed"])
    }

    @Test func aListThatCanNotBeReadIsKeptAsideBeforeTheNextSave() throws {
        let unreadable = Data(#"{"scans": "from a newer version"}"#.utf8)
        try unreadable.write(to: store)
        let list = RecentScans(storeURL: store)
        #expect(list.scans.isEmpty)
        _ = try list.add(try dicomScan(in: "Chest")) // saves the list
        #expect(RecentScans(storeURL: store).scans.count == 1)
        #expect(try Data(contentsOf: folder.url.appending(path: "recent-scans.unreadable.json")) == unreadable)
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

    // MARK: - Order

    /// Three scans, added Chest, then Head, then Liver, so listed Liver, Head, Chest.
    private func threeScans(in list: RecentScans) throws -> (chest: Scan, head: Scan, liver: Scan) {
        let chest = try list.add(try dicomScan(in: "Chest", series: "1.1"))
        let head = try list.add(try dicomScan(in: "Head", series: "1.2"))
        let liver = try list.add(try dicomScan(in: "Liver", series: "1.3"))
        return (chest, head, liver)
    }

    @Test func aNewScanGoesOnTop() throws {
        let list = RecentScans(storeURL: store)
        let (chest, head, liver) = try threeScans(in: list)
        #expect(list.scans.map(\.id) == [liver.id, head.id, chest.id])
        // Also after the user has put them in an order of their own.
        list.move(list.scans.map(\.id), fromOffsets: [0], toOffset: 3)
        let lung = try list.add(try dicomScan(in: "Lung", series: "1.4"))
        #expect(list.scans.map(\.id) == [lung.id, head.id, chest.id, liver.id])
    }

    @Test func aMovedScanKeepsItsPlaceAfterARestart() throws {
        let list = RecentScans(storeURL: store)
        let (chest, head, liver) = try threeScans(in: list)
        list.move(list.scans.map(\.id), fromOffsets: [2], toOffset: 0) // Chest dragged to the top
        #expect(list.scans.map(\.id) == [chest.id, liver.id, head.id])
        #expect(RecentScans(storeURL: store).scans.map(\.id) == [chest.id, liver.id, head.id])
        list.move(list.scans.map(\.id), fromOffsets: [0, 1], toOffset: 3) // two at once, to the bottom
        #expect(list.scans.map(\.id) == [head.id, chest.id, liver.id])
        #expect(RecentScans(storeURL: store).scans.map(\.id) == [head.id, chest.id, liver.id])
    }

    @Test func movingAmongTheShownScansLeavesTheOthersWhereTheyAre() throws {
        let list = RecentScans(storeURL: store)
        let (chest, head, liver) = try threeScans(in: list)
        // Head isn't shown (it is listed as its job): Chest goes above Liver, and Head stays second.
        list.move([liver.id, chest.id], fromOffsets: [1], toOffset: 0)
        #expect(list.scans.map(\.id) == [chest.id, head.id, liver.id])
        #expect(RecentScans(storeURL: store).scans.map(\.id) == [chest.id, head.id, liver.id])
        // And back down, past Head again: Head still stays second.
        list.move([chest.id, liver.id], fromOffsets: [0], toOffset: 2)
        #expect(list.scans.map(\.id) == [liver.id, head.id, chest.id])
        #expect(RecentScans(storeURL: store).scans.map(\.id) == [liver.id, head.id, chest.id])
    }

    @Test func aScanDraggedDownPastHiddenOnesLandsAmongTheShown() throws {
        let list = RecentScans(storeURL: store)
        let (chest, head, liver) = try threeScans(in: list)
        let lung = try list.add(try dicomScan(in: "Lung", series: "1.4"))
        // Listed Lung, Liver, Head, Chest; Liver and Head aren't shown. Lung dragged below Chest.
        list.move([lung.id, chest.id], fromOffsets: [0], toOffset: 2)
        #expect(list.scans.map(\.id) == [chest.id, liver.id, head.id, lung.id])
        #expect(RecentScans(storeURL: store).scans.map(\.id) == [chest.id, liver.id, head.id, lung.id])
    }

    @Test func droppingAScanWhereItWasChangesNothing() throws {
        let list = RecentScans(storeURL: store)
        let (chest, head, liver) = try threeScans(in: list)
        let before = try Data(contentsOf: store)
        list.move(list.scans.map(\.id), fromOffsets: [1], toOffset: 1)
        list.move(list.scans.map(\.id), fromOffsets: [1], toOffset: 2)
        list.move([], fromOffsets: [0], toOffset: 1) // nothing shown
        #expect(list.scans.map(\.id) == [liver.id, head.id, chest.id])
        #expect(try Data(contentsOf: store) == before)
    }

    @Test func aListSavedBeforeScansCouldBeMovedLoadsInItsOrder() throws {
        let list = RecentScans(storeURL: store)
        let (chest, head, liver) = try threeScans(in: list)
        let keys = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]]).reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        // An older version saved them in this order.
        var entries = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
        entries.swapAt(0, 2)
        try JSONSerialization.data(withJSONObject: entries).write(to: store)

        let reopened = RecentScans(storeURL: store)
        #expect(reopened.scans.map(\.id) == [chest.id, head.id, liver.id])
        // A move saves nothing new with each scan, so an older version still reads the list.
        reopened.move(reopened.scans.map(\.id), fromOffsets: [0], toOffset: 3)
        let written = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [[String: Any]])
        #expect(written.reduce(into: Set<String>()) { $0.formUnion($1.keys) } == keys)
        #expect(written.compactMap { $0["id"] as? String } == [head.id, liver.id, chest.id].map(\.uuidString))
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

    @Test func aScanFoundAgainWhileTheLaunchCheckRunsIsNotMarkedMissing() async throws {
        let list = RecentScans(storeURL: store)
        let found = try list.add(try dicomScan(in: "Chest"))
        let lost = try list.add(try dicomScan(in: "Head", series: "4.5.6"))
        // One file of each is deleted; the chest scan is also somewhere else.
        try FileManager.default.removeItem(at: folder.url.appending(path: "Chest/1.dcm"))
        try FileManager.default.removeItem(at: folder.url.appending(path: "Head/1.dcm"))
        let copy = try dicomScan(in: "Copy")

        // The app starts again, and checks every scan in the background. Meanwhile the user opens the copy.
        let reopened = RecentScans(storeURL: store)
        try reopened.relocate(found.id, to: copy.imageFiles, contentID: copy.contentID)
        #expect(await waitUntil { reopened.isMissing(lost.id) }) // the check is done
        #expect(!reopened.isMissing(found.id))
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
