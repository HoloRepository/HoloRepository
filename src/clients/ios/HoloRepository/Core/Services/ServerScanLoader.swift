//
//  ServerScanLoader.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import Foundation

/// What the viewer can show for a server record.
enum ServerScanContent {
    /// Split into organs: one mesh per structure.
    case organs(ServerOrgans)
    /// The whole coloured mesh, when the organs couldn't be separated.
    case wholeModel(meshName: String)
}

/// Gets a server record ready for the viewer, for the doctor's viewer and the patient's guided view alike.
enum ServerScanLoader {
    /// Downloads the mesh, then splits it into organs with the label map (both cached, so a scan is downloaded and
    /// split once). `onSeparating` is called between the two. The textured mesh is used when the record has one, so
    /// the organs are drawn with the server's tissue textures; otherwise, or if it can't be downloaded, the coloured
    /// one. Throws only if no mesh can be downloaded: if the organs can't be separated, the whole coloured model is
    /// returned instead (the textured one can't be drawn whole).
    static func load(_ record: APIRecord, using client: HoloServerClient,
                     onSeparating: () -> Void = {}) async throws -> ServerScanContent {
        var style: APIMeshStyle = record.texturedMesh == nil ? .coloured : .textured
        var meshName: String
        do {
            meshName = try await ServerFileCache.mesh(for: record, style: style, using: client)
        } catch is CancellationError {
            throw CancellationError()
        } catch where style == .textured {
            print("ServerScanLoader: couldn't download the textured mesh (\(error)); using the coloured one")
            style = .coloured
            meshName = try await ServerFileCache.mesh(for: record, using: client)
        }
        onSeparating()
        do {
            if let organs = try await ServerFileCache.organs(for: record, meshName: meshName, style: style,
                                                             using: client) {
                return .organs(organs)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            print("ServerScanLoader: couldn't separate organs: \(error)")
        }
        // Show the whole coloured mesh rather than failing.
        return .wholeModel(meshName: style == .coloured ? meshName : try await ServerFileCache.mesh(for: record, using: client))
    }
}
