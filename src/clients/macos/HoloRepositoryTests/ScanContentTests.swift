import Foundation
import Testing
@testable import HoloRepository

/// How the app tells that two scans are the same scan, wherever their files are and whatever they're called.
struct ScanContentTests {
    // MARK: - DICOM

    @Test func dicomIsTheSeriesAndItsNumberOfFiles() {
        #expect(ScanContent.id(dicomSeries: "1.2.3", fileCount: 129) == "dicom:1.2.3:129")
        #expect(ScanContent.id(dicomSeries: " 1.2.3 ", fileCount: 129) == "dicom:1.2.3:129")
    }

    @Test func partOfASeriesIsAnotherScan() {
        #expect(ScanContent.id(dicomSeries: "1.2.3", fileCount: 129) != ScanContent.id(dicomSeries: "1.2.3", fileCount: 128))
    }

    @Test func aSeriesWithoutAnIDHasNone() {
        #expect(ScanContent.id(dicomSeries: nil, fileCount: 10) == nil)
        #expect(ScanContent.id(dicomSeries: "  ", fileCount: 10) == nil)
    }

    // MARK: - NIfTI

    @Test func niftiIsTheSameWhereverTheFileIs() throws {
        let folder = try TestFolder()
        let contents = Data.pattern(3_000_000)
        let first = try folder.write(contents, to: "a/scan.nii")
        let copy = try folder.write(contents, to: "b/renamed.nii")
        let id = try #require(ScanContent.id(nifti: first))
        #expect(ScanContent.id(nifti: copy) == id)
        #expect(id.hasPrefix("nifti2:3000000:"))
    }

    /// Files resampled to the same grid can share a header and their first slices: the middle and end count too.
    @Test func niftiFilesDifferingOnlyInTheMiddleAreDifferent() throws {
        let folder = try TestFolder()
        var contents = Data.pattern(5_000_000)
        let first = try folder.write(contents, to: "first.nii")
        contents[2_500_000] &+= 1
        let second = try folder.write(contents, to: "second.nii")
        #expect(ScanContent.id(nifti: first) != ScanContent.id(nifti: second))
    }

    @Test func smallNiftiFilesWork() throws {
        let folder = try TestFolder()
        let file = try folder.write(Data.pattern(1000), to: "small.nii.gz")
        #expect(ScanContent.id(nifti: file) != nil)
    }

    @Test func emptyOrMissingNiftiFilesHaveNoID() throws {
        let folder = try TestFolder()
        let empty = try folder.write(Data(), to: "empty.nii")
        #expect(ScanContent.id(nifti: empty) == nil)
        #expect(ScanContent.id(nifti: folder.url.appending(path: "missing.nii")) == nil)
    }

    @Test func onlyIDsMadeTheSameWayAreCompared() {
        #expect(ScanContent.comparable("dicom:1.2.3:10", "dicom:4.5:3"))
        #expect(ScanContent.comparable("nifti2:10:ab", "nifti2:20:cd"))
        #expect(!ScanContent.comparable("dicom:1.2.3:10", "nifti2:10:ab"))
        #expect(!ScanContent.comparable("nifti:10:ab", "nifti2:10:ab")) // an older way of reading NIfTI files
    }

    @Test func aScanSavedWithoutAnIDGetsOneFromItsFiles() throws {
        let folder = try TestFolder()
        let files = try (1...3).map { try folder.write(TestDicom.file(series: "9.8.7"), to: "series/\($0).dcm") }
        let scan = Scan(name: "Chest", format: .dicom, modality: "CT", summary: "", imageFiles: files)
        #expect(ScanContent.id(of: scan) == "dicom:9.8.7:3")
    }

    // MARK: - Matching scans with their jobs

    private func job(scanID: UUID, contentID: String?) -> ServerJob {
        ServerJob(id: UUID(), server: URL(string: "http://127.0.0.1:8000")!, scanName: "Chest", scanID: scanID,
                  scanContentID: contentID, addons: [], sentAt: .now, state: .done)
    }

    private func scan(id: UUID = UUID(), contentID: String?) -> Scan {
        Scan(id: id, name: "Chest", format: .dicom, modality: "CT", summary: "", imageFiles: [], contentID: contentID)
    }

    @Test func aJobIsFoundForItsScanAfterTheScanWasOpenedAgain() {
        let sent = job(scanID: UUID(), contentID: "dicom:1.2.3:10")
        #expect(sent.isFor(scan(contentID: "dicom:1.2.3:10"))) // a new id in the list, the same files
    }

    @Test func otherFilesSavedWhereTheScanWasDontGetItsJob() {
        let id = UUID()
        let sent = job(scanID: id, contentID: "dicom:1.2.3:10")
        #expect(!sent.isFor(scan(id: id, contentID: "dicom:4.5.6:10")))
    }

    @Test func withoutBothIDsTheListEntryDecides() {
        let id = UUID()
        #expect(job(scanID: id, contentID: nil).isFor(scan(id: id, contentID: "dicom:1.2.3:10")))
        #expect(job(scanID: id, contentID: "dicom:1.2.3:10").isFor(scan(id: id, contentID: nil)))
        #expect(!job(scanID: id, contentID: nil).isFor(scan(contentID: nil)))
        // IDs made in different ways can't be compared, so the list entry decides.
        #expect(job(scanID: id, contentID: "nifti:10:ab").isFor(scan(id: id, contentID: "nifti2:10:cd")))
    }

    @Test func formatsAndAddOnsHaveNames() {
        #expect(ScanFormat.dicom.title == "DICOM" && ScanFormat.nifti.title == "NIfTI")
        let scan = Scan(name: "CT", format: .dicom, modality: "CT", summary: "", imageFiles: [])
        #expect(scan.symbol == "square.stack.3d.up")
        #expect(Scan(name: "CT", format: .nifti, modality: "", summary: "", imageFiles: []).symbol == "cube")
        #expect(ServerClient.Addon.allCases.map(\.title).prefix(2) == ["Kidney cysts", "Liver vessels"])
        #expect(ServerClient.Addon.allCases.allSatisfy { !$0.help.isEmpty && $0.id == $0.rawValue })
    }
}
