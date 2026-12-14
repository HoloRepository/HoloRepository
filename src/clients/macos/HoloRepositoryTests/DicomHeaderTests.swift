import Foundation
import Testing
@testable import HoloRepository

/// Reading DICOM headers written in the other ways scanners and old discs write them: without the usual
/// encoding, without the file preamble, with sequences in the way, or with a very long header.
struct DicomHeaderTests {
    /// One attribute: its tag, its type (VR) and its value.
    struct Attribute {
        let group: UInt16, element: UInt16, vr: String, value: Data

        init(_ group: UInt16, _ element: UInt16, _ vr: String, _ text: String) {
            var value = Data(text.utf8)
            if value.count % 2 == 1 { value.append(vr == "UI" ? 0 : 0x20) }
            self.init(group, element, vr, bytes: value)
        }

        init(_ group: UInt16, _ element: UInt16, _ vr: String, bytes: Data) {
            self.group = group; self.element = element; self.vr = vr; value = bytes
        }
    }

    static let implicitVR = "1.2.840.10008.1.2"
    static let explicitVR = "1.2.840.10008.1.2.1"
    static let bigEndian = "1.2.840.10008.1.2.2"

    /// The attributes of a CT series, in tag order.
    static func ct(series: String = "1.2.3", extra: [Attribute] = []) -> [Attribute] {
        ([Attribute(0x0008, 0x0020, "DA", "20020103"), Attribute(0x0008, 0x0060, "CS", "CT"),
          Attribute(0x0008, 0x103E, "LO", "Chest"), Attribute(0x0020, 0x000D, "UI", "1.2.3.4"),
          Attribute(0x0020, 0x000E, "UI", series), Attribute(0x0020, 0x0011, "IS", "3")] + extra)
            .sorted { ($0.group, $0.element) < ($1.group, $1.element) }
    }

    /// A file of `attributes` in an encoding, with or without the preamble and file information.
    static func file(_ attributes: [Attribute], syntax: String = explicitVR, preamble: Bool = true) -> Data {
        var data = Data()
        if preamble {
            data = Data(count: 128) + Data("DICM".utf8)
            data += explicit(Attribute(0x0002, 0x0002, "UI", TestDicom.ctImage))
            data += explicit(Attribute(0x0002, 0x0010, "UI", syntax))
        }
        for attribute in attributes { data += syntax == implicitVR ? implicit(attribute) : explicit(attribute) }
        return data
    }

    static func explicit(_ a: Attribute) -> Data {
        let long: Set<String> = ["OB", "OW", "SQ", "UN", "UT"]
        if long.contains(a.vr) { return tag(a) + Data(a.vr.utf8) + Data(count: 2) + le32(UInt32(a.value.count)) + a.value }
        return tag(a) + Data(a.vr.utf8) + le16(UInt16(a.value.count)) + a.value
    }

    static func implicit(_ a: Attribute) -> Data { tag(a) + le32(UInt32(a.value.count)) + a.value }

    static func tag(_ a: Attribute) -> Data { le16(a.group) + le16(a.element) }
    static func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    static func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    /// A sequence of undefined length, as many scanners write them: one item of undefined length,
    /// one of known length, then the end of the sequence.
    static let sequence: Data = {
        let inner = explicit(Attribute(0x0008, 0x1150, "UI", "1.2.840.10008.5.1.4.1.1.2"))
        var data = le16(0x0008) + le16(0x1140) + Data("SQ".utf8) + Data(count: 2) + le32(0xFFFF_FFFF)
        data += le16(0xFFFE) + le16(0xE000) + le32(0xFFFF_FFFF) + inner + le16(0xFFFE) + le16(0xE00D) + le32(0)
        data += le16(0xFFFE) + le16(0xE000) + le32(UInt32(inner.count)) + inner
        data += le16(0xFFFE) + le16(0xE0DD) + le32(0)
        return data
    }()

    private func header(_ data: Data) throws -> DicomHeader {
        try #require(DicomHeaderReader.parse(data))
    }

    @Test func implicitEncodingIsRead() throws {
        let read = try header(Self.file(Self.ct(), syntax: Self.implicitVR))
        #expect(read.modality == "CT")
        #expect(read.seriesInstanceUID == "1.2.3")
        #expect(read.seriesDescription == "Chest")
        #expect(read.mediaStorageSOPClassUID == TestDicom.ctImage)
    }

    @Test func filesWithoutThePreambleAreRead() throws {
        #expect(try header(Self.file(Self.ct(), preamble: false)).seriesInstanceUID == "1.2.3")
        #expect(try header(Self.file(Self.ct(), syntax: Self.implicitVR, preamble: false)).seriesInstanceUID == "1.2.3")
        #expect(DicomHeaderReader.parse(Data([1, 2, 3])) == nil)
    }

    @Test func bigEndianFilesAreNotRead() {
        #expect(DicomHeaderReader.parse(Self.file(Self.ct(), syntax: Self.bigEndian)) == nil)
    }

    @Test func sequencesAreSkipped() throws {
        let data = Self.file(Self.ct()).inserting(Self.sequence, after: Attribute(0x0008, 0x103E, "LO", "Chest"))
        let read = try header(data)
        #expect(read.seriesDescription == "Chest")
        #expect(read.seriesInstanceUID == "1.2.3") // read after the sequence
    }

    @Test func aPrivateSequenceOfUnknownTypeIsSkipped() throws {
        // A private sequence written as UN with undefined length (as some archives keep sequences they don't know).
        // What it holds is always written implicitly, even in an explicit file.
        let inner = Self.implicit(Attribute(0x0009, 0x1011, "LO", "Private text"))
        var unknown = Self.le16(0x0009) + Self.le16(0x1010) + Data("UN".utf8) + Data(count: 2) + Self.le32(0xFFFF_FFFF)
        unknown += Self.le16(0xFFFE) + Self.le16(0xE000) + Self.le32(0xFFFF_FFFF) + inner + Self.le16(0xFFFE) + Self.le16(0xE00D) + Self.le32(0)
        unknown += Self.le16(0xFFFE) + Self.le16(0xE0DD) + Self.le32(0)
        let read = try header(Self.file(Self.ct()).inserting(unknown, after: Attribute(0x0008, 0x103E, "LO", "Chest")))
        #expect(read.modality == "CT")
        #expect(read.seriesInstanceUID == "1.2.3") // read after the sequence
        #expect(read.seriesNumber == "3")
    }

    @Test func aBrokenSequenceStopsTheReading() throws {
        let broken = Self.le16(0x0008) + Self.le16(0x1140) + Data("SQ".utf8) + Data(count: 2) + Self.le32(0xFFFF_FFFF) + Data([9, 9, 9, 9])
        let data = Self.file(Self.ct()).inserting(broken, after: Attribute(0x0008, 0x103E, "LO", "Chest"))
        let read = try header(data)
        #expect(read.modality == "CT") // what came before it
        #expect(read.seriesInstanceUID == nil)
    }

    @Test func aCutOffFileGivesWhatWasRead() throws {
        let whole = Self.file(Self.ct())
        let read = try header(whole.prefix(whole.count - 4))
        #expect(read.modality == "CT")
        #expect(read.seriesNumber == nil)
    }

    @Test func framesAndTheFrameOfReferenceAreRead() throws {
        let read = try header(Self.file(Self.ct(extra: [Attribute(0x0020, 0x0052, "UI", "5.6.7"), Attribute(0x0028, 0x0008, "IS", "40")])))
        #expect(read.frameOfReferenceUID == "5.6.7")
        #expect(read.numberOfFrames == 40)
    }

    @Test func aLongHeaderIsReadInTwoGoes() throws {
        let folder = try TestFolder()
        let privateData = Attribute(0x0009, 0x0010, "OB", bytes: Data.pattern(40_000)) // past the first 32 KB
        let file = try folder.write(Self.file(Self.ct(extra: [privateData])), to: "long.dcm")
        let read = try #require(DicomHeaderReader.read(file))
        #expect(read.seriesInstanceUID == "1.2.3")
        #expect(DicomHeaderReader.read(folder.url.appending(path: "missing.dcm")) == nil)
    }

    @Test func shortFilesHaveNoMarker() throws {
        let folder = try TestFolder()
        #expect(!DicomHeaderReader.hasDicomMagic(try folder.write(Data("DICM".utf8), to: "short")))
        #expect(!DicomHeaderReader.hasDicomMagic(folder.url.appending(path: "missing")))
    }

    // MARK: - What the importer makes of them

    @Test func filesInAnUnsupportedEncodingAreCountedInAWarning() throws {
        let folder = try TestFolder()
        try folder.write(TestDicom.file(series: "1.1"), to: "good.dcm")
        try folder.write(Self.file(Self.ct(), syntax: Self.bigEndian), to: "old.dcm")
        let result = ScanImporter.importItems(at: [folder.url])
        #expect(result.scans.count == 1)
        #expect(result.warnings == ["1 DICOM file couldn't be read (unsupported encoding)."])
    }

    @Test func aMultiFrameFileSaysHowManyFrames() throws {
        let folder = try TestFolder()
        let file = try folder.write(Self.file(Self.ct(extra: [Attribute(0x0028, 0x0008, "IS", "40")])), to: "cine.dcm")
        let result = ScanImporter.importItems(at: [file]) // a file picked on its own
        #expect(result.scans.count == 1)
        #expect(result.scans.first?.summary.contains("40 frames") == true)
    }
}

private extension Data {
    /// This data with `more` put straight after the first `attribute` (written explicitly).
    func inserting(_ more: Data, after attribute: DicomHeaderTests.Attribute) -> Data {
        let written = DicomHeaderTests.explicit(attribute)
        guard let range = range(of: written) else { return self }
        var data = self
        data.insert(contentsOf: more, at: range.upperBound)
        return data
    }
}
