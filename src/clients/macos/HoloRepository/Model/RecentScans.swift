import Foundation
import Observation

/// Scans the user wants to find again quickly.
///
/// Nothing is copied. For each scan the app stores a macOS *security-scoped bookmark*:
/// a small, secure reference to where the original files are, which lets this sandboxed
/// app reopen them after a restart. The list is a small JSON file, `recent-scans.json`, in
/// the app's folder for saved lists (see `SavedLists`).
///
/// If the original files are moved, renamed or deleted, or their drive isn't connected,
/// the scan is shown as missing. Removing a scan only forgets the bookmark.
@Observable
final class RecentScans {
    private(set) var scans: [Scan] = []
    /// Scans whose files can't be found right now.
    private(set) var missing: Set<Scan.ID> = []

    @ObservationIgnored private let storeURL: URL
    @ObservationIgnored private var entries: [Scan.ID: Entry] = [:]
    /// Each scan's bookmarked locations, resolved but not opened for reading. macOS limits how many
    /// locations an app may hold open, so a scan's are only opened when it is shown or sent (`reresolve`).
    @ObservationIgnored private var locations: [Scan.ID: [URL]] = [:]
    /// Bookmarked locations currently opened for reading, so they can be closed again (`release`, or on removal).
    @ObservationIgnored private var accessed: [Scan.ID: [URL]] = [:]

    init(storeURL: URL? = nil) {
        self.storeURL = storeURL ?? SavedLists.folder.appending(path: "recent-scans.json")
        load()
    }

    func scan(withID id: Scan.ID?) -> Scan? {
        scans.first { $0.id == id }
    }

    func isMissing(_ id: Scan.ID?) -> Bool {
        id.map { missing.contains($0) } ?? false
    }

    /// The saved scan made of exactly these files, if there is one. Scans shown as missing
    /// don't count: their file list may be incomplete, and the user has just found the files.
    func scan(matchingFiles files: [URL]) -> Scan? {
        let wanted = Scan.fileSet(files)
        return scans.first { !missing.contains($0.id) && Scan.fileSet($0.imageFiles) == wanted }
    }

    /// A listed scan with this content whose saved place is out of date: its files were moved or renamed
    /// while the app was open (its bookmarks now lead to `files`, as macOS follows a move on the same drive),
    /// or they are gone from where they were (`gone`: moved to another drive, say). Without this, opening
    /// the files at their new place would list the same scan twice. Starts no file access.
    /// Without a fingerprint (a NIfTI file not read yet), only a saved place that now leads to `files` counts.
    func scan(movedTo files: [URL], contentID: String?) -> (scan: Scan, gone: Bool)? {
        let wanted = Scan.fileSet(files)
        let candidates = scans.filter { scan in
            guard Scan.fileSet(scan.imageFiles) != wanted, scan.imageFiles.count == files.count else { return false }
            if let contentID { return scan.contentID == contentID }
            return Set(scan.imageFiles.map(\.lastPathComponent)) == Set(files.map(\.lastPathComponent))
        }
        for scan in candidates {
            guard let entry = entries[scan.id], !entry.locations.isEmpty else { continue }
            var found: [URL] = []
            var opened: [URL] = []
            var resolved = true
            for location in entry.locations {
                var isStale = false
                guard let url = try? URL(resolvingBookmarkData: location.bookmark,
                                         options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                         relativeTo: nil, bookmarkDataIsStale: &isStale),
                      !Self.wasBinned(url, bookmark: location.bookmark) else {
                    resolved = false
                    break
                }
                opened.append(url)
                found += location.files.isEmpty ? [url] : location.files.map { url.appending(path: $0) }
            }
            // Checked with its locations open for reading: in the sandbox, files the app has no access to right now
            // look missing, and the listed scan would be moved to the copy just opened.
            var exists = false
            if resolved { Self.accessing(opened) { exists = found.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } } }
            if !exists {
                if contentID != nil { return (scan, true) } // gone, and the same content: it's this scan
                continue
            }
            if Scan.fileSet(found) == wanted { return (scan, false) }
        }
        return nil
    }

    /// A saved scan shown as missing that is these files: either the very same paths (for example
    /// its drive was reconnected), or files that were moved or copied somewhere else. Those are told by
    /// their content when both fingerprints are known; otherwise by the same file names and the same
    /// details (for DICOM, the number of slices and the study date, so renaming the scan in the app doesn't
    /// matter; for NIfTI, the scan's name, which is its file name unless renamed).
    func missingScan(like scan: Scan) -> Scan? {
        let paths = Scan.fileSet(scan.imageFiles)
        let names = Set(scan.imageFiles.map(\.lastPathComponent))
        return scans.first { saved in
            guard missing.contains(saved.id), saved.format == scan.format else { return false }
            // The same place: it's that entry, even if other files are there now (it then takes their
            // fingerprint, so it loses the old scan's results). Otherwise there'd be two entries for one place.
            if Scan.fileSet(saved.imageFiles) == paths { return true }
            if let content = scan.contentID, let savedContent = saved.contentID, ScanContent.comparable(content, savedContent) {
                return content == savedContent
            }
            guard knownFileNames(of: saved) == names else { return false }
            return scan.format == .dicom ? saved.summary == scan.summary : saved.name == scan.name
        }
    }

    /// Points a saved scan at the files where they are now, with fresh bookmarks. The caller must
    /// have access to `files` (the user just picked them). It keeps its name and place in the list.
    /// With `access` false, its files are left closed for reading (`reresolve` opens them when it is shown).
    @discardableResult
    func relocate(_ id: Scan.ID, to files: [URL], contentID: String? = nil, access: Bool = true) throws -> Scan {
        guard let index = scans.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        var moved = scans[index]
        moved.imageFiles = files
        if let contentID { moved.contentID = contentID }
        var entry = try Entry(scan: moved)
        let resolved = resolve(&entry, access: access) // also releases access to the old location
        if resolved.complete { moved.imageFiles = resolved.files }
        entries[id] = entry
        scans[index] = moved
        missing.remove(id)
        try persist()
        return moved
    }

    /// The names of a saved scan's files. Known even when its location can't be found, as long as
    /// it was saved as a folder (the file names are stored); otherwise from its last known files.
    private func knownFileNames(of scan: Scan) -> Set<String> {
        if let entry = entries[scan.id], !entry.locations.isEmpty, entry.locations.allSatisfy({ !$0.files.isEmpty }) {
            return Set(entry.locations.flatMap { $0.files.map { ($0 as NSString).lastPathComponent } })
        }
        return Set(scan.imageFiles.map(\.lastPathComponent))
    }

    func setMissing(_ id: Scan.ID, _ isMissing: Bool) {
        if isMissing { missing.insert(id) } else { missing.remove(id) }
    }

    // MARK: - Adding and removing

    /// Remembers where a scan is. Throws if macOS won't create a bookmark for its files.
    /// The returned scan reads its files through the new bookmarks, so the caller can release
    /// its own access to them.
    func add(_ scan: Scan, access: Bool = true) throws -> Scan {
        if let existing = scans.first(where: { $0.id == scan.id }) ?? self.scan(matchingFiles: scan.imageFiles) {
            // Already saved: never list the same scan twice. Its files may hold another scan now, though.
            if let content = scan.contentID, content != existing.contentID {
                setContentID(existing.id, content)
                return self.scan(withID: existing.id) ?? existing
            }
            return existing
        }
        if let lost = missingScan(like: scan) {
            // Found again: update it, don't add a second one.
            return try relocate(lost.id, to: scan.imageFiles, contentID: scan.contentID, access: access)
        }
        var kept = scan
        kept.isRecent = true
        kept.addedAt = .now
        var entry = try Entry(scan: kept)
        let resolved = resolve(&entry, access: access)
        if resolved.complete { kept.imageFiles = resolved.files }
        entries[kept.id] = entry
        scans.insert(kept, at: 0)
        missing.remove(kept.id)
        try persist()
        if kept.contentID == nil { checkFilesInBackground(only: [kept.id]) }
        return kept
    }

    /// Records what a scan's files hold now: they were replaced by other files at the same place, or its
    /// fingerprint has just been worked out. Jobs are matched by it, so a replaced scan loses its old results.
    func setContentID(_ id: Scan.ID, _ contentID: String) {
        guard let index = scans.firstIndex(where: { $0.id == id }), scans[index].contentID != contentID else { return }
        scans[index].contentID = contentID
        entries[id]?.contentID = contentID
        try? persist()
    }

    /// Forgets several scans at once (see `remove`).
    func remove(_ ids: [Scan.ID]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            accessed.removeValue(forKey: id)?.forEach { $0.stopAccessingSecurityScopedResource() }
            locations[id] = nil
            entries[id] = nil
            missing.remove(id)
        }
        let gone = Set(ids)
        scans.removeAll { gone.contains($0.id) }
        try? persist()
    }

    /// Forgets a scan. Its files are not touched.
    func remove(_ scan: Scan) {
        accessed.removeValue(forKey: scan.id)?.forEach { $0.stopAccessingSecurityScopedResource() }
        locations[scan.id] = nil
        entries[scan.id] = nil
        scans.removeAll { $0.id == scan.id }
        missing.remove(scan.id)
        try? persist()
    }

    /// Puts scans the user dragged in the sidebar in their new place, and saves the list once. `shown` are the
    /// scans the sidebar lists, which `offsets` and `destination` count; the others (segmented ones) keep their places.
    func move(_ shown: [Scan.ID], fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard let moved = scans.moving(shown, fromOffsets: offsets, toOffset: destination) else { return }
        scans = moved
        try? persist()
    }

    /// Gives a scan a name of the user's (`nameChosen`). The same name again changes nothing, unless `choosing`
    /// (the user gave its job that name): then the name the app made up becomes theirs.
    func rename(_ scan: Scan, to newName: String, choosing: Bool = false) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = scans.firstIndex(where: { $0.id == scan.id }),
              trimmed != scans[index].name || (choosing && !scans[index].nameChosen) else { return }
        scans[index].name = trimmed
        scans[index].nameChosen = true
        entries[scan.id]?.name = trimmed
        entries[scan.id]?.nameChosen = true
        try? persist()
    }

    /// Looks up a scan's saved locations again, right before it is opened (a drive may have been
    /// reconnected, or the files moved). Updates the scan's file URLs.
    ///
    /// - Returns: the scan, and whether every location was found. Whether the files themselves
    ///   still exist is checked separately with `filesExist`, away from the main thread.
    func reresolve(_ id: Scan.ID) -> (scan: Scan, complete: Bool)? {
        guard let index = scans.firstIndex(where: { $0.id == id }), var entry = entries[id] else { return nil }
        let resolved = resolve(&entry, access: true)
        entries[id] = entry
        scans[index].imageFiles = resolved.files
        if resolved.changed { try? persist() }
        if !resolved.complete { missing.insert(id) }
        return (scans[index], resolved.complete)
    }

    /// Closes a scan's locations for reading once it is no longer shown or sent, as macOS limits how many an app
    /// may hold open. `reresolve` opens them again.
    func release(_ id: Scan.ID) {
        accessed.removeValue(forKey: id)?.forEach { $0.stopAccessingSecurityScopedResource() }
    }

    /// Whether a scan's locations are open for reading.
    func isOpen(_ id: Scan.ID) -> Bool {
        !(accessed[id] ?? []).isEmpty
    }

    /// Asks iCloud for any of these files that are kept only in iCloud right now (with "Optimise Mac Storage",
    /// say). Returns true if there were any: reading them then waits until they have been downloaded.
    nonisolated static func startDownloadingFromICloud(_ files: [URL]) -> Bool {
        var any = false
        for file in files {
            guard let values = try? file.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
                  values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus != .current else { continue }
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            any = true
        }
        return any
    }

    /// Whether files were put in the Bin (this Mac's, or a drive's own) after the bookmark was made. A bookmark
    /// follows files moved there, as for any move, but to the user a scan put in the Bin has been deleted.
    /// A scan opened from the Bin on purpose still opens.
    nonisolated static func wasBinned(_ url: URL, bookmark: Data) -> Bool {
        func inBin(_ path: String) -> Bool { path.split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" } }
        guard inBin(url.standardizedFileURL.path) else { return false }
        guard let saved = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path else { return true }
        return !inBin(saved)
    }

    /// True if every file exists. Slow on a network drive, so call it off the main thread.
    nonisolated static func filesExist(_ files: [URL]) -> Bool {
        !files.isEmpty && files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Marks scans whose files are gone as missing, and works out the content id of scans that have none
    /// (saved before scans had one, or added without opening). Runs in the background, so a slow or
    /// disconnected drive doesn't delay the window. Each scan's locations are opened only while it is checked.
    private func checkFilesInBackground(only ids: Set<Scan.ID>? = nil) {
        let toCheck = scans.filter { !missing.contains($0.id) && (ids?.contains($0.id) ?? true) }
            .map { (scan: $0, locations: locations[$0.id] ?? []) }
        guard !toCheck.isEmpty else { return }
        Task {
            let (gone, found) = await Task.detached(priority: .utility) {
                var gone: [Scan.ID] = []
                var found: [Scan.ID: String] = [:]
                for (scan, locations) in toCheck {
                    RecentScans.accessing(locations) {
                        if !RecentScans.filesExist(scan.imageFiles) { gone.append(scan.id); return }
                        if scan.contentID == nil, let content = ScanContent.id(of: scan) { found[scan.id] = content }
                    }
                }
                return (gone, found)
            }.value
            // Only for scans still at the files that were checked: the user may have found one somewhere else
            // meanwhile (`relocate`), and what was found about its old files says nothing about the new ones.
            let checked = Dictionary(toCheck.map { ($0.scan.id, Scan.fileSet($0.scan.imageFiles)) }, uniquingKeysWith: { first, _ in first })
            for id in gone {
                guard let index = scans.firstIndex(where: { $0.id == id }),
                      Scan.fileSet(scans[index].imageFiles) == checked[id] else { continue }
                missing.insert(id)
            }
            for (id, content) in found {
                guard let index = scans.firstIndex(where: { $0.id == id }),
                      Scan.fileSet(scans[index].imageFiles) == checked[id], scans[index].contentID == nil else { continue }
                scans[index].contentID = content
                entries[id]?.contentID = content
            }
            if !found.isEmpty { try? persist() }
        }
    }

    /// Runs `body` with these bookmarked locations open for reading, then closes them again.
    nonisolated static func accessing(_ locations: [URL], _ body: () -> Void) {
        let opened = locations.filter { $0.startAccessingSecurityScopedResource() }
        defer { opened.forEach { $0.stopAccessingSecurityScopedResource() } }
        body()
    }

    /// Resolves every bookmark of an entry, and with `access` opens them for reading until the scan is
    /// released, removed or resolved again. Access from an earlier resolve is released once the new one is open, so
    /// calling this again never leaks access, and files being read meanwhile (by another window, or an upload) never
    /// lose it.
    ///
    /// - Returns: the scan's files; `complete` is false if any location couldn't be resolved,
    ///   and `changed` is true if a stale bookmark was refreshed (the list should be saved).
    private func resolve(_ entry: inout Entry, access: Bool) -> (files: [URL], complete: Bool, changed: Bool) {
        let before = accessed.removeValue(forKey: entry.id) ?? []
        defer { before.forEach { $0.stopAccessingSecurityScopedResource() } }
        var resolvedLocations: [URL] = []
        defer { locations[entry.id] = resolvedLocations }
        var files: [URL] = []
        var complete = !entry.locations.isEmpty
        var changed = false
        for index in entry.locations.indices {
            var isStale = false
            // Never mount a drive or show UI while resolving: a disconnected network drive would
            // otherwise make the app wait. Such a scan simply shows as missing.
            guard let url = try? URL(resolvingBookmarkData: entry.locations[index].bookmark,
                                     options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                     relativeTo: nil, bookmarkDataIsStale: &isStale),
                  !Self.wasBinned(url, bookmark: entry.locations[index].bookmark) else {
                complete = false
                continue
            }
            resolvedLocations.append(url)
            if access, url.startAccessingSecurityScopedResource() {
                accessed[entry.id, default: []].append(url)
            }
            if isStale, let fresh = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                          includingResourceValuesForKeys: nil, relativeTo: nil) {
                entry.locations[index].bookmark = fresh // the files moved but macOS still found them
                changed = true
            }
            let relative = entry.locations[index].files
            files += relative.isEmpty ? [url] : relative.map { url.appending(path: $0) }
        }
        return (files, complete, changed)
    }

    // MARK: - Stored form

    /// One bookmarked location and the scan files inside it.
    private struct Location: Codable {
        /// Security-scoped bookmark to a folder, or to a single file.
        var bookmark: Data
        /// File paths relative to the bookmarked folder. Empty when the bookmark is the file itself.
        var files: [String]
    }

    private struct Entry: Codable {
        var id: UUID
        var name: String
        var format: ScanFormat
        var modality: String
        var summary: String
        /// Missing in lists saved before scans had one; worked out again after launch.
        var contentID: String?
        var addedAt: Date
        /// Missing in lists saved before nicknames were sent to the server: read as false.
        var nameChosen: Bool?
        var locations: [Location]

        init(scan: Scan) throws {
            id = scan.id
            name = scan.name
            format = scan.format
            modality = scan.modality
            summary = scan.summary
            contentID = scan.contentID
            addedAt = scan.addedAt
            nameChosen = scan.nameChosen
            locations = try Entry.locations(for: scan.imageFiles)
        }

        /// One bookmark for the folder holding the files (usually the series folder). If the
        /// app isn't allowed to bookmark that folder (the user picked files, not the folder),
        /// it falls back to one bookmark per file.
        private static func locations(for files: [URL]) throws -> [Location] {
            guard let first = files.first else { return [] }
            if files.count == 1 {
                return [Location(bookmark: try bookmark(for: first), files: [])]
            }
            let folder = commonFolder(of: files)
            if let data = try? bookmark(for: folder) {
                let prefix = folder.standardizedFileURL.path + "/"
                return [Location(bookmark: data, files: files.map { String($0.standardizedFileURL.path.dropFirst(prefix.count)) })]
            }
            return try files.map { Location(bookmark: try bookmark(for: $0), files: []) }
        }

        private static func bookmark(for url: URL) throws -> Data {
            try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                 includingResourceValuesForKeys: nil, relativeTo: nil)
        }

        private static func commonFolder(of files: [URL]) -> URL {
            var parts = files[0].deletingLastPathComponent().standardizedFileURL.pathComponents
            for file in files.dropFirst() {
                let other = file.deletingLastPathComponent().standardizedFileURL.pathComponents
                parts = Array(zip(parts, other).prefix { $0 == $1 }.map(\.0))
            }
            return URL(fileURLWithPath: NSString.path(withComponents: parts), isDirectory: true)
        }
    }

    // MARK: - Loading and saving the list

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Read scan by scan: one this version can't read (a format from a newer version, say) is left out of
        // the list but kept in the file, instead of the whole list being lost the next time it is saved.
        guard let saved = SavedLists.load(Entry.self, from: storeURL, using: decoder) else { return }
        unreadable = saved.unreadable
        let stored = saved.entries

        var changed = false
        for var entry in stored {
            let resolved = resolve(&entry, access: false)
            changed = changed || resolved.changed
            var scan = Scan(id: entry.id, name: entry.name, format: entry.format, modality: entry.modality,
                            summary: entry.summary, imageFiles: resolved.files, contentID: entry.contentID,
                            isRecent: true, addedAt: entry.addedAt)
            entries[entry.id] = entry
            scan.nameChosen = entry.nameChosen ?? false
            scans.append(scan)
            if !resolved.complete { missing.insert(scan.id) }
        }
        if changed { try? persist() }
        checkFilesInBackground()
    }

    private func persist() throws {
        let ordered = scans.compactMap { entries[$0.id] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try SavedLists.encode(ordered, keeping: unreadable, using: encoder).write(to: storeURL, options: .atomic)
    }

    /// Saved scans this version can't read, written back as they were.
    @ObservationIgnored private var unreadable: SavedLists.Unreadable = []
}
