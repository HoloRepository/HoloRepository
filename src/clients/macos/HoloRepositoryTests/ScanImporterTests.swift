import Foundation
import Testing
@testable import HoloRepository

/// Reading DICOM headers, and turning the files the user picks into scans.
struct ScanImporterTests {
    // MARK: - DICOM headers

    @Test func readsTheAttributesTheAppUses() throws {
        let header = try #require(DicomHeaderReader.parse(TestDicom.file(series: "1.2.3.4.5", description: "Thorax")))
        #expect(header.modality == "CT")
        #expect(header.seriesInstanceUID == "1.2.3.4.5")
        #expect(header.studyInstanceUID == "1.2.3.4")
        #expect(header.seriesDescription == "Thorax")
        #expect(header.seriesNumber == "3")
        #expect(header.studyDate == "20020103")
        #expect(header.mediaStorageSOPClassUID == TestDicom.ctImage)
    }

    @Test func somethingThatIsntDICOMIsntRead() {
        #expect(DicomHeaderReader.parse(Data()) == nil)
        #expect(DicomHeaderReader.parse(Data("not a scan".utf8)) == nil)
    }

    @Test func dicomFilesAreKnownByTheirMarker() throws {
        let folder = try TestFolder()
        #expect(DicomHeaderReader.hasDicomMagic(try folder.write(TestDicom.file(series: "1"), to: "1.2.840.971")))
        #expect(!DicomHeaderReader.hasDicomMagic(try folder.write(Data.pattern(500), to: "notes.txt")))
    }

    // MARK: - Grouping files into scans

    @Test func filesAreGroupedIntoTheirSeries() throws {
        let folder = try TestFolder()
        for index in 1...4 { try folder.write(TestDicom.file(series: "1.1", description: "Chest"), to: "export/a\(index).dcm") }
        for index in 1...2 { try folder.write(TestDicom.file(series: "2.2", description: "Abdomen"), to: "export/b\(index).dcm") }

        let result = ScanImporter.importItems(at: [folder.url])
        #expect(result.warnings.isEmpty)
        #expect(result.scans.map(\.name) == ["CT · Abdomen", "CT · Chest"])
        let chest = try #require(result.scans.last)
        #expect(chest.format == .dicom)
        #expect(chest.imageFiles.count == 4)
        #expect(chest.contentID == "dicom:1.1:4")
        #expect(chest.summary.hasPrefix("4 slices"))
    }

    @Test func filesWithoutDcmAreFoundByTheirMarker() throws {
        let folder = try TestFolder()
        for index in 1...3 { try folder.write(TestDicom.file(series: "3.3"), to: "IMAGES/IM\(index)") }
        let result = ScanImporter.importItems(at: [folder.url])
        #expect(result.scans.count == 1)
        #expect(result.scans.first?.imageFiles.count == 3)
    }

    @Test func segmentationFilesAreSkippedWithoutAWord() throws {
        let folder = try TestFolder()
        for index in 1...3 { try folder.write(TestDicom.file(series: "4.4"), to: "ct/\(index).dcm") }
        try folder.write(TestDicom.file(series: "5.5", modality: "SEG", sopClass: TestDicom.segmentation), to: "seg/1.dcm")

        let result = ScanImporter.importItems(at: [folder.url])
        #expect(result.scans.count == 1)
        #expect(result.scans.first?.modality == "CT")
        #expect(result.warnings.isEmpty)
    }

    @Test func reportsAndIndexesAreNotScans() throws {
        let folder = try TestFolder()
        try folder.write(TestDicom.file(series: "6.6", modality: "SR"), to: "report.dcm")
        try folder.write(TestDicom.file(series: "7.7"), to: "DICOMDIR")
        let result = ScanImporter.importItems(at: [folder.url])
        #expect(result.scans.isEmpty)
        #expect(result.warnings == ["1 DICOM item has no images (for example a report) and wasn't opened."])
    }

    @Test func emptyFilesAreSkippedWithAWarning() throws {
        let folder = try TestFolder()
        try folder.write(TestDicom.file(series: "8.8"), to: "1.dcm")
        try folder.write(Data(), to: "2.dcm")
        let result = ScanImporter.importItems(at: [folder.url])
        #expect(result.scans.count == 1)
        #expect(result.warnings.contains { $0.hasPrefix("1 file is empty") })
    }

    @Test func niftiFilesAreOneScanEach() throws {
        let folder = try TestFolder()
        try folder.write(Data.pattern(100), to: "liver.nii.gz")
        try folder.write(Data.pattern(100), to: "lungs.nii")
        let result = ScanImporter.importItems(at: [folder.url])
        #expect(result.scans.map(\.name) == ["liver", "lungs"])
        #expect(result.scans.allSatisfy { $0.format == .nifti && $0.imageFiles.count == 1 })
    }

    @Test func aSeriesWithoutADescriptionIsNamedByItsNumber() throws {
        let folder = try TestFolder()
        try folder.write(TestDicom.file(series: "9.9", description: nil, seriesNumber: "12"), to: "1.dcm")
        #expect(ScanImporter.importItems(at: [folder.url]).scans.first?.name == "CT · series 12")
    }
}
