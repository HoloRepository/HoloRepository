//
//  ServerScanLoader.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import Foundation

/// What the viewer can show for a server record.
enum ServerScanContent {
    /// Cut into organs: one mesh per structure.
    case organs(ServerOrgans)
    /// The whole textured mesh, drawn with the tissue shader, when the organs can't be cut out (no `mesh_parts`).
    case wholeModel(meshName: String)
}

/// Gets a server record ready for the viewer, for the doctor's viewer and the patient's guided view alike.
enum ServerScanLoader {
    /// Downloads the textured mesh, then cuts it into organs with the record's `mesh_parts` and label table (all
    /// cached, so a scan is downloaded and cut once). `onSeparating` is called between the two. Throws only if the
    /// mesh can't be downloaded: if the organs can't be cut out, the whole model is returned instead.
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
            print("ServerScanLoader: couldn't cut out the organs: \(error)")
        }
        return .wholeModel(meshName: meshName)
    }
}
