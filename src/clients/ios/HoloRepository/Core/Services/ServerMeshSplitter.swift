//
//  ServerMeshSplitter.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import Foundation

// Splits the server's combined organ mesh back into one mesh per label, so each organ can be shown, hidden and
// named on its own. A port of the Windows client's ServerMeshSplitter
// (src/clients/windows/src/HoloRepository.Core/Segmentation/ServerMeshSplitter.cs); keep the two in step.
//
// The server meshes each label separately and appends the meshes one after another in increasing label order, but
// records no label per vertex. Each label's mesh only references its own vertices, so the combined mesh falls apart
// into contiguous vertex blocks. Each block is matched to a label by looking at the label map around its vertices,
// and the labels are chosen in increasing order along the blocks, which settles close calls such as a cyst inside
// its kidney. Labels that can't be matched with confidence are left out rather than guessed.

/// Why a server file couldn't be read.
nonisolated enum ServerFileFormatError: Error {
    case notGzip
    case badMZ3
    case badNIfTI(String)
}

// MARK: - Mesh

/// A triangle mesh in RAS millimetres, as the server writes it.
nonisolated struct SurfaceMesh: Sendable {
    var vertices: [Float]   // x, y, z per vertex
    var indices: [Int32]    // three per triangle
    var colours: [UInt8]?   // RGBA per vertex

    var vertexCount: Int { vertices.count / 3 }
    var triangleCount: Int { indices.count / 3 }
}

nonisolated enum MZ3 {
    private static let magic: UInt16 = 0x5A4D // "MZ"
    private static let facesBit: UInt16 = 1, verticesBit: UInt16 = 2, rgbaBit: UInt16 = 4

    /// Reads an MZ3 mesh, gzipped (as the server writes it) or not.
    static func read(_ fileData: Data) throws -> SurfaceMesh {
        let data = fileData.starts(with: [0x1F, 0x8B]) ? try Gzip.decompress(fileData) : fileData
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> SurfaceMesh in
            guard raw.count >= 16, raw.loadUnaligned(fromByteOffset: 0, as: UInt16.self) == magic else {
                throw ServerFileFormatError.badMZ3
            }
            let attributes = raw.loadUnaligned(fromByteOffset: 2, as: UInt16.self)
            let faceCount = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            let vertexCount = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            let skip = Int(raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self))
            guard attributes & facesBit != 0, attributes & verticesBit != 0 else { throw ServerFileFormatError.badMZ3 }

            var offset = 16 + skip
            let hasColours = attributes & rgbaBit != 0
            let needed = offset + faceCount * 12 + vertexCount * 12 + (hasColours ? vertexCount * 4 : 0)
            guard raw.count >= needed else { throw ServerFileFormatError.badMZ3 }

            var indices = [Int32](repeating: 0, count: faceCount * 3)
            indices.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[offset..<offset + faceCount * 12])) }
            offset += faceCount * 12
            var vertices = [Float](repeating: 0, count: vertexCount * 3)
            vertices.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[offset..<offset + vertexCount * 12])) }
            offset += vertexCount * 12
            var colours: [UInt8]?
            if hasColours {
                colours = Array(raw[offset..<offset + vertexCount * 4])
            }
            guard indices.allSatisfy({ $0 >= 0 && Int($0) < vertexCount }) else { throw ServerFileFormatError.badMZ3 }
            return SurfaceMesh(vertices: vertices, indices: indices, colours: colours)
        }
    }

    /// Writes the mesh uncompressed. Without `colours` (the default) only faces and vertices are written, and the
    /// viewer colours the organ by its structure colour; with them, the per-vertex RGBA too (the textured style
    /// keeps its tissue data that way).
    static func write(_ mesh: SurfaceMesh, colours: Bool = false) -> Data {
        let rgba = colours ? mesh.colours.flatMap { $0.count == mesh.vertexCount * 4 ? $0 : nil } : nil
        var data = Data(capacity: 16 + mesh.indices.count * 4 + mesh.vertices.count * 4 + (rgba?.count ?? 0))
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        append(magic.littleEndian)
        append((facesBit | verticesBit | (rgba == nil ? 0 : rgbaBit)).littleEndian)
        append(UInt32(mesh.triangleCount).littleEndian)
        append(UInt32(mesh.vertexCount).littleEndian)
        append(UInt32(0))
        mesh.indices.withUnsafeBytes { data.append(contentsOf: $0) }
        mesh.vertices.withUnsafeBytes { data.append(contentsOf: $0) }
        if let rgba { data.append(contentsOf: rgba) }
        return data
    }
}

nonisolated enum Gzip {
    /// Decompresses a single-member gzip file (what Python's gzip module writes).
    static func decompress(_ data: Data) throws -> Data {
        let bytes = [UInt8](data.prefix(10))
        guard bytes.count == 10, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { throw ServerFileFormatError.notGzip }
        let flags = bytes[3]
        var offset = data.startIndex + 10
        func skipZeroTerminated() {
            while offset < data.endIndex, data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 4 != 0, offset + 2 <= data.endIndex { // FEXTRA
            offset += 2 + Int(data[offset]) + Int(data[offset + 1]) << 8
        }
        if flags & 8 != 0 { skipZeroTerminated() }  // FNAME
        if flags & 16 != 0 { skipZeroTerminated() } // FCOMMENT
        if flags & 2 != 0 { offset += 2 }           // FHCRC
        guard offset < data.endIndex - 8 else { throw ServerFileFormatError.notGzip }
        // Compression's .zlib is raw DEFLATE, which is what a gzip member holds between header and trailer.
        let deflate = data[offset..<(data.endIndex - 8)]
        return try (deflate as NSData).decompressed(using: .zlib) as Data
    }
}

// MARK: - Label map

/// A NIfTI-1 label map (the server's `nifti_segmented` file, written uncompressed), read through a memory map so
/// large scans don't have to fit in memory.
nonisolated struct LabelMap {
    let nx: Int, ny: Int, nz: Int
    /// Voxel index → RAS mm, as a 3×4 matrix (rows).
    let affine: [[Double]]
    private let data: Data
    private let voxelOffset: Int
    private let datatype: Int16
    private let rasToVoxel: [[Double]]

    init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        guard data.count >= 352 else { throw ServerFileFormatError.badNIfTI("file too short") }
        func i16(_ at: Int) -> Int16 { data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: Int16.self) } }
        func f32(_ at: Int) -> Double { Double(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: Float.self) }) }
        guard data.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset: 0, as: Int32.self) }) == 348 else {
            throw ServerFileFormatError.badNIfTI("not a little-endian NIfTI-1 file")
        }
        let dims = (0..<4).map { Int(i16(40 + 2 * $0)) }
        guard dims[0] >= 3, dims[1] > 0, dims[2] > 0, dims[3] > 0 else { throw ServerFileFormatError.badNIfTI("bad dimensions") }
        nx = dims[1]; ny = dims[2]; nz = dims[3]
        datatype = i16(70)
        guard let size = LabelMap.bytesPerVoxel(datatype) else { throw ServerFileFormatError.badNIfTI("unsupported data type \(datatype)") }
        voxelOffset = max(352, Int(f32(108)))
        guard data.count >= voxelOffset + nx * ny * nz * size else { throw ServerFileFormatError.badNIfTI("file too short") }
        self.data = data

        let pixdim = (0..<4).map { f32(76 + 4 * $0) }
        if i16(254) > 0 { // sform
            affine = (0..<3).map { row in (0..<4).map { f32(280 + 16 * row + 4 * $0) } }
        } else if i16(252) > 0 { // qform
            let b = f32(256), c = f32(260), d = f32(264)
            let a = (max(0, 1 - (b * b + c * c + d * d))).squareRoot()
            let r = [[a * a + b * b - c * c - d * d, 2 * (b * c - a * d), 2 * (b * d + a * c)],
                     [2 * (b * c + a * d), a * a + c * c - b * b - d * d, 2 * (c * d - a * b)],
                     [2 * (b * d - a * c), 2 * (c * d + a * b), a * a + d * d - c * c - b * b]]
            let scale = [pixdim[1], pixdim[2], (pixdim[0] < 0 ? -1 : 1) * pixdim[3]]
            let origin = [f32(268), f32(272), f32(276)]
            affine = (0..<3).map { row in (0..<3).map { r[row][$0] * scale[$0] } + [origin[row]] }
        } else {
            affine = [[pixdim[1], 0, 0, 0], [0, pixdim[2], 0, 0], [0, 0, pixdim[3], 0]]
        }
        guard let inverse = LabelMap.invert(affine) else { throw ServerFileFormatError.badNIfTI("singular orientation") }
        rasToVoxel = inverse
    }

    /// Volume of one voxel in mm³.
    var voxelVolume: Double {
        let m = affine
        return abs(m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1])
                 - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
                 + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]))
    }

    /// Voxel count per label value 0...255 (higher values are ignored: the server's labels go up to 132).
    func labelCounts() -> [Int] {
        var counts = [Int](repeating: 0, count: 256)
        let n = nx * ny * nz
        data.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: voxelOffset)
            switch datatype {
            case 2, 256:
                let p = base.assumingMemoryBound(to: UInt8.self)
                for i in 0..<n { counts[Int(p[i])] += 1 }
            default:
                for i in 0..<n {
                    let v = value(at: i, base: base)
                    if v >= 0 && v < 256 { counts[v] += 1 }
                }
            }
        }
        return counts
    }

    /// The voxel index nearest to a RAS point (may be outside the volume).
    func voxel(nearest p: (Float, Float, Float)) -> (Int, Int, Int) {
        let x = Double(p.0), y = Double(p.1), z = Double(p.2)
        let m = rasToVoxel
        func axis(_ r: Int) -> Int { Int((m[r][0] * x + m[r][1] * y + m[r][2] * z + m[r][3]).rounded()) }
        return (axis(0), axis(1), axis(2))
    }

    /// The label value at a voxel; 0 (background) outside the volume.
    func label(x: Int, y: Int, z: Int) -> Int {
        guard x >= 0, y >= 0, z >= 0, x < nx, y < ny, z < nz else { return 0 }
        return data.withUnsafeBytes { raw in
            value(at: x + nx * (y + ny * z), base: raw.baseAddress!.advanced(by: voxelOffset))
        }
    }

    private func value(at i: Int, base: UnsafeRawPointer) -> Int {
        switch datatype {
        case 2: Int(base.load(fromByteOffset: i, as: UInt8.self))
        case 256: Int(base.load(fromByteOffset: i, as: Int8.self))
        case 4: Int(base.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
        case 512: Int(base.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
        case 8: Int(base.loadUnaligned(fromByteOffset: i * 4, as: Int32.self))
        case 768: Int(base.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
        default: 0
        }
    }

    private static func bytesPerVoxel(_ datatype: Int16) -> Int? {
        switch datatype {
        case 2, 256: 1
        case 4, 512: 2
        case 8, 768: 4
        default: nil
        }
    }

    /// Inverse of a 3×4 affine (rotation/scale + translation).
    private static func invert(_ m: [[Double]]) -> [[Double]]? {
        let a = m[0][0], b = m[0][1], c = m[0][2], d = m[1][0], e = m[1][1], f = m[1][2], g = m[2][0], h = m[2][1], k = m[2][2]
        let det = a * (e * k - f * h) - b * (d * k - f * g) + c * (d * h - e * g)
        guard abs(det) > 1e-12 else { return nil }
        let r = [[(e * k - f * h) / det, (c * h - b * k) / det, (b * f - c * e) / det],
                 [(f * g - d * k) / det, (a * k - c * g) / det, (c * d - a * f) / det],
                 [(d * h - e * g) / det, (b * g - a * h) / det, (a * e - b * d) / det]]
        let t = [m[0][3], m[1][3], m[2][3]]
        return (0..<3).map { row in r[row] + [-(r[row][0] * t[0] + r[row][1] * t[1] + r[row][2] * t[2])] }
    }
}

// MARK: - Splitter

nonisolated enum ServerMeshSplitter {
    private static let samplesPerBlock = 400

    /// A run of vertices first...last and the triangles that use them.
    struct Block {
        let first: Int
        let last: Int
        var triangles: [Int] = []
    }

    /// One mesh per label value found in the label map. Labels the mesh has no block for, and labels whose blocks
    /// couldn't be matched with confidence, are missing from the result. `presentLabels` are the label values with
    /// voxels, in increasing order.
    static func split(_ mesh: SurfaceMesh, labels: LabelMap, presentLabels: [Int]) -> [Int: SurfaceMesh] {
        let blocks = findBlocks(mesh)
        guard !blocks.isEmpty, !presentLabels.isEmpty else { return [:] }

        let votes = blocks.map { vote(mesh, $0, labels: labels, present: presentLabels) }
        let assigned = assignInOrder(votes, labelCount: presentLabels.count)
        let unsure = unsureLabels(votes, assigned: assigned, labelCount: presentLabels.count)

        var byLabel: [Int: [Block]] = [:]
        for (i, block) in blocks.enumerated() {
            let slot = assigned[i]
            guard slot >= 0, !unsure.contains(slot) else { continue }
            byLabel[presentLabels[slot], default: []].append(block)
        }
        return byLabel.mapValues { build(mesh, $0) }
    }

    /// The smallest contiguous vertex runs that no triangle crosses: each label's mesh is at least one such run.
    static func findBlocks(_ mesh: SurfaceMesh) -> [Block] {
        let n = mesh.vertexCount
        guard n > 0 else { return [] }
        var reach = Array(0..<n)
        var firstOf = [Int](repeating: 0, count: mesh.triangleCount)
        mesh.indices.withUnsafeBufferPointer { idx in
            for t in 0..<mesh.triangleCount {
                let a = Int(idx[t * 3]), b = Int(idx[t * 3 + 1]), c = Int(idx[t * 3 + 2])
                let lo = min(a, b, c), hi = max(a, b, c)
                firstOf[t] = lo
                if hi > reach[lo] { reach[lo] = hi }
            }
        }

        var blocks: [Block] = []
        var blockOf = [Int](repeating: 0, count: n)
        var start = 0, end = -1
        for v in 0..<n {
            end = max(end, reach[v])
            blockOf[v] = blocks.count
            if end == v {
                blocks.append(Block(first: start, last: v))
                start = v + 1
            }
        }
        for t in 0..<firstOf.count { blocks[blockOf[firstOf[t]]].triangles.append(t) }
        return blocks.filter { !$0.triangles.isEmpty } // stray vertices no triangle uses
    }

    /// For each present label (by its index in `present`), how many label-map voxels of that label lie around the
    /// block's vertices (a 3×3×3 neighbourhood of each sampled vertex).
    private static func vote(_ mesh: SurfaceMesh, _ block: Block, labels: LabelMap, present: [Int]) -> [Int] {
        var slot = [Int](repeating: -1, count: 256)
        for (i, label) in present.enumerated() where label < 256 { slot[label] = i }

        var votes = [Int](repeating: 0, count: present.count)
        let count = block.last - block.first + 1
        let stride = max(1, count / samplesPerBlock)
        for v in Swift.stride(from: block.first, through: block.last, by: stride) {
            let p = (mesh.vertices[v * 3], mesh.vertices[v * 3 + 1], mesh.vertices[v * 3 + 2])
            let (cx, cy, cz) = labels.voxel(nearest: p)
            for z in cz - 1...cz + 1 {
                for y in cy - 1...cy + 1 {
                    for x in cx - 1...cx + 1 {
                        let label = labels.label(x: x, y: y, z: z)
                        if label > 0, label < 256, slot[label] >= 0 { votes[slot[label]] += 1 }
                    }
                }
            }
        }
        return votes
    }

    /// Gives each block a label index so that indices never decrease along the blocks (the server's order),
    /// choosing the assignment with the most votes in total. -1 for a block with no votes at all.
    static func assignInOrder(_ votes: [[Int]], labelCount: Int) -> [Int] {
        let n = votes.count
        guard n > 0, labelCount > 0 else { return [] }
        var best = [[Int]](repeating: [Int](repeating: 0, count: labelCount), count: n)
        var from = [[Int]](repeating: [Int](repeating: 0, count: labelCount), count: n)
        for l in 0..<labelCount { best[0][l] = votes[0][l] }
        if n > 1 {
            for i in 1..<n {
                var runMax = Int.min, runArg = 0
                for l in 0..<labelCount {
                    if best[i - 1][l] > runMax { runMax = best[i - 1][l]; runArg = l }
                    best[i][l] = runMax + votes[i][l]
                    from[i][l] = runArg
                }
            }
        }

        var result = [Int](repeating: 0, count: n)
        var label = 0
        for l in 1..<max(1, labelCount) where best[n - 1][l] > best[n - 1][label] { label = l }
        for i in stride(from: n - 1, through: 0, by: -1) {
            result[i] = label
            if i > 0 { label = from[i][label] }
        }
        // A block with no votes keeps its place in the order but isn't trusted on its own.
        for i in 0..<n where votes[i].allSatisfy({ $0 == 0 }) { result[i] = -1 }
        return result
    }

    /// Label indices whose blocks can't be trusted: a label that got no block although some block given another
    /// label has at least a quarter as many votes for it. Both labels are returned (the block may be either).
    static func unsureLabels(_ votes: [[Int]], assigned: [Int], labelCount: Int) -> Set<Int> {
        var hasBlock = [Bool](repeating: false, count: labelCount)
        for a in assigned where a >= 0 { hasBlock[a] = true }
        var unsure = Set<Int>()
        for (i, a) in assigned.enumerated() where a >= 0 {
            for l in 0..<labelCount where !hasBlock[l] && votes[i][l] != 0 && votes[i][l] * 4 >= votes[i][a] {
                unsure.insert(a)
                unsure.insert(l)
            }
        }
        return unsure
    }

    private static func build(_ mesh: SurfaceMesh, _ blocks: [Block]) -> SurfaceMesh {
        var vertices: [Float] = [], indices: [Int32] = []
        var colours: [UInt8]? = mesh.colours == nil ? nil : []
        for block in blocks {
            let shift = vertices.count / 3 - block.first
            vertices.append(contentsOf: mesh.vertices[block.first * 3...block.last * 3 + 2])
            if let source = mesh.colours { colours?.append(contentsOf: source[block.first * 4...block.last * 4 + 3]) }
            for t in block.triangles {
                for k in 0..<3 { indices.append(mesh.indices[t * 3 + k] + Int32(shift)) }
            }
        }
        return SurfaceMesh(vertices: vertices, indices: indices, colours: colours)
    }
}
