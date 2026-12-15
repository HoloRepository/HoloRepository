//
//  ScanAnnotationsStore.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import Foundation
import Observation

/// A numbered pin with a short note, at a point in a scan.
struct ScanPin: Codable, Hashable, Identifiable, Sendable {
    static let maxNoteLength = 280

    let id: UUID
    let number: Int
    /// The point, in the scan's millimetres (RAS), as the viewer reports it.
    let mm: [Double]
    /// The view it was placed on ("axial", "coronal" or "sagittal"), to show it there again.
    let view: String
    var note: String
    /// The label map's structure at the point when it was placed, if any.
    let structureID: String?
    let createdAt: Date
}

/// A distance measured on a slice.
struct ScanMeasurement: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    let line: ViewerMeasurement
    /// The view it was measured on.
    let view: String
    let createdAt: Date
}

/// One scan's pins and measurements.
struct ScanAnnotations: Codable, Equatable, Sendable {
    var pins: [ScanPin] = []
    var measurements: [ScanMeasurement] = []
}

/// Pins and measurements for one server record, saved on this phone only (a file in Application Support). Nothing
/// is sent to the server, which has no place for them. Opening the same record again loads them back.
@Observable
final class ScanAnnotationsStore {
    let recordID: String
    private(set) var annotations: ScanAnnotations
    @ObservationIgnored private let fileURL: URL?

    static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "ScanAnnotations", directoryHint: .isDirectory)
    }

    /// Deletes a record's pins and measurements from this phone (after the scan is deleted from the server).
    static func removeAll(forRecord recordID: String) {
        guard ScanLink.isValidRecordID(recordID) else { return }
        try? FileManager.default.removeItem(at: directory.appending(path: "\(recordID).json"))
    }

    /// `persists` false keeps everything in memory (previews).
    init(recordID: String, persists: Bool = true) {
        self.recordID = recordID
        // Record ids are letters, digits, '-' and '_', so the id is safe as a file name.
        fileURL = persists && ScanLink.isValidRecordID(recordID)
            ? Self.directory.appending(path: "\(recordID).json") : nil
        annotations = fileURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(ScanAnnotations.self, from: $0) } ?? ScanAnnotations()
    }

    var pins: [ScanPin] { annotations.pins }
    var measurements: [ScanMeasurement] { annotations.measurements }

    // MARK: Pins

    @discardableResult
    func addPin(at mm: [Double], view: ViewerView, note: String, structureID: String?, date: Date = .now) -> ScanPin {
        let pin = ScanPin(id: UUID(), number: (annotations.pins.map(\.number).max() ?? 0) + 1, mm: mm,
                          view: view.rawValue, note: Self.clean(note), structureID: structureID, createdAt: date)
        annotations.pins.append(pin)
        save()
        return pin
    }

    func updateNote(of pin: ScanPin, to note: String) {
        guard let index = annotations.pins.firstIndex(where: { $0.id == pin.id }) else { return }
        annotations.pins[index].note = Self.clean(note)
        save()
    }

    func remove(_ pin: ScanPin) {
        annotations.pins.removeAll { $0.id == pin.id }
        save()
    }

    func pin(id: String) -> ScanPin? {
        annotations.pins.first { $0.id.uuidString == id }
    }

    // MARK: Measurements

    func addMeasurement(_ line: ViewerMeasurement, view: ViewerView, date: Date = .now) {
        annotations.measurements.append(ScanMeasurement(id: UUID(), line: line, view: view.rawValue, createdAt: date))
        save()
    }

    func remove(_ measurement: ScanMeasurement) {
        annotations.measurements.removeAll { $0.id == measurement.id }
        save()
    }

    func removeAllMeasurements() {
        annotations.measurements.removeAll()
        save()
    }

    // MARK: Private

    private static func clean(_ note: String) -> String {
        String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ScanPin.maxNoteLength))
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(annotations).write(to: fileURL, options: [.atomic, .completeFileProtection])
        } catch {
            print("ScanAnnotationsStore: couldn't save: \(error)")
        }
    }
}
