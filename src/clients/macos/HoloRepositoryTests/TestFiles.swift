import Foundation

/// A folder of its own for one test, deleted when the test is done with it.
final class TestFolder {
    let url: URL

    init() throws {
        url = URL.temporaryDirectory.appending(path: "HoloRepositoryTests-files-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    /// Writes a file (making its folders) and returns where it is.
    @discardableResult
    func write(_ data: Data, to path: String) throws -> URL {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        return file
    }

    func folder(_ path: String) throws -> URL {
        let folder = url.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// Makes small DICOM files: a header with the attributes the app reads, and a few bytes of pixels.
/// Explicit VR Little Endian, the way most scanners write them.
nonisolated enum TestDicom {
    static let ctImage = "1.2.840.10008.5.1.4.1.1.2"
    static let segmentation = "1.2.840.10008.5.1.4.1.1.66.4"

    static func file(series: String, modality: String = "CT", description: String? = "Chest",
                     date: String? = "20020103", seriesNumber: String? = "3", sopClass: String = ctImage) -> Data {
        var data = Data(count: 128)
        data.append(contentsOf: Array("DICM".utf8))
        data += element(0x0002, 0x0002, "UI", sopClass)
        data += element(0x0002, 0x0010, "UI", "1.2.840.10008.1.2.1")
        if let date { data += element(0x0008, 0x0020, "DA", date) }
        data += element(0x0008, 0x0060, "CS", modality)
        if let description { data += element(0x0008, 0x103E, "LO", description) }
        data += element(0x0020, 0x000D, "UI", "1.2.3.4")
        data += element(0x0020, 0x000E, "UI", series)
        if let seriesNumber { data += element(0x0020, 0x0011, "IS", seriesNumber) }
        // Pixel data (OW: a long VR), so the header reader stops at a group past the ones it wants.
        data += tag(0x7FE0, 0x0010) + Data("OW".utf8) + Data(count: 2) + le32(8) + Data(count: 8)
        return data
    }

    /// A CT series the viewer can show: `slices` images of `size`×`size` voxels, 1 mm apart, holding `value(x, y, z)`.
    static func ctSeries(series: String = "9.9", slices: Int = 8, size: Int = 16,
                         value: (Int, Int, Int) -> Int16 = { x, y, z in ctValue(x, y, z) }) -> [Data] {
        (0..<slices).map { z in
            let instance = "\(series).\(z + 1)"
            var meta = element(0x0002, 0x0001, "OB", bytes: Data([0, 1]))
            meta += element(0x0002, 0x0002, "UI", ctImage)
            meta += element(0x0002, 0x0003, "UI", instance)
            meta += element(0x0002, 0x0010, "UI", "1.2.840.10008.1.2.1")
            var data = Data(count: 128) + Data("DICM".utf8)
            data += element(0x0002, 0x0000, "UL", bytes: le32(UInt32(meta.count))) + meta
            data += element(0x0008, 0x0016, "UI", ctImage)
            data += element(0x0008, 0x0018, "UI", instance)
            data += element(0x0008, 0x0020, "DA", "20020103")
            data += element(0x0008, 0x0060, "CS", "CT")
            data += element(0x0008, 0x103E, "LO", "Chest")
            data += element(0x0010, 0x0010, "PN", "Test^Scan")
            data += element(0x0018, 0x0050, "DS", "1")
            data += element(0x0020, 0x000D, "UI", "1.2.3.4")
            data += element(0x0020, 0x000E, "UI", series)
            data += element(0x0020, 0x0011, "IS", "3")
            data += element(0x0020, 0x0013, "IS", String(z + 1))
            data += element(0x0020, 0x0032, "DS", "0\\0\\\(z)")
            data += element(0x0020, 0x0037, "DS", "1\\0\\0\\0\\1\\0")
            data += element(0x0028, 0x0002, "US", bytes: le16(1))
            data += element(0x0028, 0x0004, "CS", "MONOCHROME2")
            data += element(0x0028, 0x0010, "US", bytes: le16(UInt16(size)))
            data += element(0x0028, 0x0011, "US", bytes: le16(UInt16(size)))
            data += element(0x0028, 0x0030, "DS", "1\\1")
            data += element(0x0028, 0x0100, "US", bytes: le16(16))
            data += element(0x0028, 0x0101, "US", bytes: le16(16))
            data += element(0x0028, 0x0102, "US", bytes: le16(15))
            data += element(0x0028, 0x0103, "US", bytes: le16(1)) // signed
            data += element(0x0028, 0x1052, "DS", "0")
            data += element(0x0028, 0x1053, "DS", "1")
            var pixels = Data(capacity: size * size * 2)
            for y in 0..<size {
                for x in 0..<size { withUnsafeBytes(of: value(x, y, z).littleEndian) { pixels.append(contentsOf: $0) } }
            }
            data += tag(0x7FE0, 0x0010) + Data("OW".utf8) + Data(count: 2) + le32(UInt32(pixels.count)) + pixels
            return data
        }
    }

    /// Air around a body of soft tissue, with a lung and bone in the middle (as `TestNifti.ct`).
    static func ctValue(_ x: Int, _ y: Int, _ z: Int) -> Int16 {
        guard (3..<13).contains(x), (3..<13).contains(y) else { return -1000 }
        if (4..<6).contains(x) { return -900 }
        return (6..<10).contains(x) && (6..<10).contains(y) ? 700 : 40
    }

    /// A value of a binary VR (US, UL) or a long one (OB).
    private static func element(_ group: UInt16, _ number: UInt16, _ vr: String, bytes: Data) -> Data {
        if vr == "OB" { return tag(group, number) + Data(vr.utf8) + Data(count: 2) + le32(UInt32(bytes.count)) + bytes }
        return tag(group, number) + Data(vr.utf8) + le16(UInt16(bytes.count)) + bytes
    }

    private static func element(_ group: UInt16, _ number: UInt16, _ vr: String, _ value: String) -> Data {
        var bytes = Data(value.utf8)
        if bytes.count % 2 == 1 { bytes.append(vr == "UI" ? 0 : 0x20) } // values have an even length
        return tag(group, number) + Data(vr.utf8) + le16(UInt16(bytes.count)) + bytes
    }

    private static func tag(_ group: UInt16, _ number: UInt16) -> Data { le16(group) + le16(number) }
    private static func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
}

nonisolated extension Data {
    /// Bytes that are different all the way through, to stand in for a scan's contents.
    static func pattern(_ count: Int, seed: UInt8 = 1) -> Data {
        var data = Data(count: count)
        for index in 0..<count { data[index] = UInt8(truncatingIfNeeded: index &* 31 &+ Int(seed) &* 7) }
        return data
    }
}

/// Makes small NIfTI-1 scans: 16-bit values on a grid of 1 mm voxels.
nonisolated enum TestNifti {
    /// A scan whose voxels hold `value(x, y, z)`, for example CT numbers, or label ids for a label map.
    static func file(size: (x: Int, y: Int, z: Int) = (16, 16, 16), value: (Int, Int, Int) -> Int16) -> Data {
        var header = Data(count: 352)
        func put<T>(_ number: T, at offset: Int) {
            withUnsafeBytes(of: number) { header.replaceSubrange(offset..<(offset + $0.count), with: $0) }
        }
        put(Int32(348).littleEndian, at: 0)
        for (index, dim) in [3, size.x, size.y, size.z, 1, 1, 1, 1].enumerated() { put(Int16(dim).littleEndian, at: 40 + 2 * index) }
        put(Int16(4).littleEndian, at: 70)   // datatype: signed 16-bit
        put(Int16(16).littleEndian, at: 72)  // bits per voxel
        for index in 0..<8 { put(Float32(1).bitPattern.littleEndian, at: 76 + 4 * index) } // 1 mm voxels
        put(Float32(352).bitPattern.littleEndian, at: 108) // where the voxels start
        put(Float32(1).bitPattern.littleEndian, at: 112)   // scale 1, offset 0
        put(Int16(1).littleEndian, at: 254) // sform: the rows below
        for (row, values) in [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]].enumerated() {
            for (column, number) in values.enumerated() { put(Float32(number).bitPattern.littleEndian, at: 280 + 16 * row + 4 * column) }
        }
        header.replaceSubrange(344..<348, with: Array("n+1\0".utf8))
        var voxels = Data(capacity: size.x * size.y * size.z * 2)
        for z in 0..<size.z {
            for y in 0..<size.y {
                for x in 0..<size.x { withUnsafeBytes(of: value(x, y, z).littleEndian) { voxels.append(contentsOf: $0) } }
            }
        }
        return header + voxels
    }

    /// A small CT: air around a body of soft tissue (40), with a lung (-900) and bone (700) in the middle.
    /// (NiiVue measures a scan's values away from its edges, so the lung and bone are in the middle.)
    static let ct = file { x, y, z in
        guard (3..<13).contains(x), (3..<13).contains(y), (2..<14).contains(z) else { return -1000 }
        if (4..<6).contains(x) { return -900 }
        return (6..<10).contains(x) && (6..<10).contains(y) ? 700 : 40
    }
}

/// Waits until `condition` is true, checking every few milliseconds, for up to `seconds`.
@MainActor
func waitUntil(_ seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(seconds)
    while !condition() {
        if ContinuousClock.now > end { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// Makes small 3D models in the MZ3 format the server sends: one tetrahedron per organ, side by side.
nonisolated enum TestMesh {
    /// The model, and the table of which faces are which organ (`GET /viewer/mesh-parts/{job}`).
    static func organs(_ labels: [Int]) -> (model: Data, parts: String) {
        var faces: [UInt32] = []
        var points: [Float32] = []
        for (index, _) in labels.enumerated() {
            let first = UInt32(index * 4)
            let x = Float32(index * 4)
            points += [x, 0, 0, x + 3, 0, 0, x, 3, 0, x, 0, 3]
            faces += [0, 2, 1, 0, 1, 3, 0, 3, 2, 1, 2, 3].map { first + $0 }
        }
        var data = Data()
        func put<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        put(UInt16(23117).littleEndian) // "MZ"
        put(UInt16(3).littleEndian) // faces and points
        put(UInt32(faces.count / 3).littleEndian)
        put(UInt32(points.count / 3).littleEndian)
        put(UInt32(0).littleEndian)
        faces.forEach { put($0.littleEndian) }
        points.forEach { put($0.bitPattern.littleEndian) }
        let parts = labels.enumerated().map { #"{"label": \#($0.element), "first_face": \#($0.offset * 4), "face_count": 4}"# }
        return (data, "[" + parts.joined(separator: ", ") + "]")
    }
}
