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
    /// Downloads the coloured mesh, then splits it into organs with the label map (both cached, so a scan is
    /// downloaded and split once). `onSeparating` is called between the two. Throws only if the mesh can't be
    /// downloaded: if the organs can't be separated, the whole model is returned instead.
    static func load(_ record: APIRecord, using client: HoloServerClient,
                     onSeparating: () -> Void = {}) async throws -> ServerScanContent {
        let meshName = try await ServerFileCache.mesh(for: record, using: client)
        onSeparating()
        do {
            if let organs = try await ServerFileCache.organs(for: record, meshName: meshName, using: client) {
                return .organs(organs)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The whole mesh is already here, so show it rather than failing.
            print("ServerScanLoader: couldn't separate organs: \(error)")
        }
        return .wholeModel(meshName: meshName)
    }
}
