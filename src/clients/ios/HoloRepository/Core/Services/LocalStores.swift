//
//  LocalStores.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import Foundation

// Notes and scheduled meetings, kept on the device in December (like `ReportStore`).
// Later: daemon-backed stores with the same protocols. Delete the app to reset the demo.

/// Where clinicians' notes are kept.
protocol NoteStore: AnyObject {
    func allNotes() -> [ClinicalNote]
    func save(_ note: ClinicalNote) throws
}

/// Where meetings scheduled in the app are kept (mock sessions come from `MockDataService`).
protocol MeetingStore: AnyObject {
    func scheduledSessions() -> [MDTSession]
    func save(_ session: MDTSession) throws
}

final class LocalNoteStore: NoteStore {
    private let file: LocalRecordFile<ClinicalNote>

    /// `fileURL` nil keeps notes in memory only (previews).
    init(fileURL: URL? = LocalRecordFile<ClinicalNote>.defaultURL(named: "clinical-notes.json")) {
        file = LocalRecordFile(fileURL: fileURL)
    }

    static func inMemory() -> LocalNoteStore { LocalNoteStore(fileURL: nil) }

    func allNotes() -> [ClinicalNote] { file.records }
    func save(_ note: ClinicalNote) throws { try file.append(note) }
}

final class LocalMeetingStore: MeetingStore {
    private let file: LocalRecordFile<MDTSession>

    /// `fileURL` nil keeps meetings in memory only (previews).
    init(fileURL: URL? = LocalRecordFile<MDTSession>.defaultURL(named: "scheduled-meetings.json")) {
        file = LocalRecordFile(fileURL: fileURL)
    }

    static func inMemory() -> LocalMeetingStore { LocalMeetingStore(fileURL: nil) }

    func scheduledSessions() -> [MDTSession] { file.records }
    func save(_ session: MDTSession) throws { try file.append(session) }
}

/// A list of records in one protected JSON file in Application Support.
final class LocalRecordFile<Record: Codable> {
    private let fileURL: URL?
    private(set) var records: [Record]

    init(fileURL: URL?) {
        self.fileURL = fileURL
        records = Self.read(from: fileURL)
    }

    static func defaultURL(named name: String) -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: name)
    }

    func append(_ record: Record) throws {
        records.append(record)
        guard let fileURL else { return }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Clinical content: only readable while the device is unlocked.
        try encoder.encode(records).write(to: fileURL, options: [.atomic, .completeFileProtection])
    }

    private static func read(from fileURL: URL?) -> [Record] {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode([Record].self, from: data)
        } catch {
            // Saved with an older format: start again rather than crash.
            print("LocalRecordFile: ignoring unreadable \(fileURL.lastPathComponent): \(error)")
            return []
        }
    }
}
