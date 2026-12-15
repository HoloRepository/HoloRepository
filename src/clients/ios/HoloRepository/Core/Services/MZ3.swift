//
//  MZ3.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import Foundation

// Reads and writes the server's MZ3 meshes, and cuts one structure out of the record's textured mesh with its range
// in `mesh_parts`.

/// Why a server file couldn't be read.
nonisolated enum ServerFileFormatError: Error {
    case notGzip
    case badMZ3
}

// MARK: - Mesh

/// A triangle mesh in RAS millimetres, as the server writes it.
nonisolated struct SurfaceMesh: Sendable {
    var vertices: [Float]   // x, y, z per vertex
    var indices: [Int32]    // three per triangle
    var colours: [UInt8]?   // RGBA per vertex

    var vertexCount: Int { vertices.count / 3 }
    var triangleCount: Int { indices.count / 3 }

    /// One structure of the record's mesh, from its `mesh_parts` range: its vertices (and their colours) and its
    /// faces, renumbered from 0. Nil if the range is outside the mesh or a face uses a vertex outside the part.
    func part(_ range: APIMeshPart) -> SurfaceMesh? {
        let v0 = range.firstVertex, f0 = range.firstFace
        guard v0 >= 0, range.vertexCount > 0, f0 >= 0, range.faceCount > 0,
              v0 + range.vertexCount <= vertexCount, f0 + range.faceCount <= triangleCount else { return nil }
        let first = Int32(v0), end = Int32(v0 + range.vertexCount)
        let faces = indices[(f0 * 3)..<((f0 + range.faceCount) * 3)]
        guard faces.allSatisfy({ $0 >= first && $0 < end }) else { return nil }
        return SurfaceMesh(
            vertices: Array(vertices[(v0 * 3)..<((v0 + range.vertexCount) * 3)]),
            indices: faces.map { $0 - first },
            colours: colours.flatMap { $0.count == vertexCount * 4
                ? Array($0[(v0 * 4)..<((v0 + range.vertexCount) * 4)]) : nil }
        )
    }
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
