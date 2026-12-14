//
//  OpenedScansStore.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import Foundation
import Observation

/// A scan the patient opened by QR code or link on this phone.
struct OpenedScan: Codable, Hashable, Identifiable, Sendable {
    let recordID: String
    /// The server it was opened from.
    let serverAddress: String
    /// The server's name for the record when it was opened, if it had one.
    let name: String?
    let openedAt: Date

    var id: String { recordID }

    var title: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return "Scan \(recordID.prefix(8))"
    }
}

/// The patient's scans, saved on this phone only (the server has no patients). Newest first.
@Observable
final class OpenedScansStore {
    static let key = "openedScans"

    private(set) var scans: [OpenedScan]
    @ObservationIgnored private let defaults: UserDefaults?

    /// `defaults` nil keeps everything in memory (previews).
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        scans = defaults?.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([OpenedScan].self, from: $0) } ?? []
    }

    /// Adds a scan, or moves it to the top if it's already there.
    func add(_ record: APIRecord, serverAddress: String, at date: Date = .now) {
        scans.removeAll { $0.recordID == record.id }
        scans.insert(OpenedScan(recordID: record.id, serverAddress: serverAddress, name: record.name,
                                openedAt: date), at: 0)
        save()
    }

    func remove(_ scan: OpenedScan) {
        scans.removeAll { $0.id == scan.id }
        save()
    }

    func scan(id: String) -> OpenedScan? {
        scans.first { $0.id == id }
    }

    private func save() {
        guard let defaults, let data = try? JSONEncoder().encode(scans) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
