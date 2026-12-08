//
//  ServerOrgans.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import Foundation

/// A server scan split into organs: the structures for the viewer and each one's mesh in `ServerFileCache`.
nonisolated struct ServerOrgans: Codable, Sendable {
    /// Bumped when the split or the structure details change, so older cached results are rebuilt.
    static let version = 2

    let version: Int
    let studyModel: StudyModel
    /// Structure id → mesh file name in `ServerFileCache`.
    let meshNames: [String: String]
    /// Structure id → its value in the label map, to colour it on the 2D views.
    let labelValues: [String: Int]
}

/// Names and groups for the server's label values. The names come from the record's own label table
/// (`label_table`, the server's labels.json for that scan) when it has one, else from the bundled copy of the
/// server's `src/server/src/holo/segmentation/labels.json` (`server_labels.json`; refresh it when that changes).
nonisolated enum ServerLabelCatalogue {
    struct Entry: Decodable, Sendable {
        let name: String
        /// Volume in mL; in a record's label table only.
        let ml: Double?
    }

    /// Reads a label table, `{"<value>": {"name": …, "ml": …}}`. Nil if it isn't one.
    static func table(from data: Data) -> [Int: Entry]? {
        guard let table = try? JSONDecoder().decode([String: Entry].self, from: data) else { return nil }
        return Dictionary(table.compactMap { key, entry in Int(key).map { ($0, entry) } }, uniquingKeysWith: { a, _ in a })
    }

    /// The bundled copy: label value → NV-Segment-CT label name, e.g. 5 → "right kidney". No volumes.
    static let bundled: [Int: Entry] = {
        guard let url = Bundle.main.url(forResource: "server_labels", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return table(from: data) ?? [:]
    }()

    /// The app's group for a label name. Lesions are checked first, so "bone lesion" is a lesion, not a bone.
    static func group(for name: String) -> StructureGroup {
        let n = name.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { n.contains($0) } }
        if has(["tumor", "tumour", "cancer", "mass", "cyst", "lesion"]) { return .lesions }
        if has(["aorta", "vena", "artery", "vein", "vessel", "brachiocephalic trunk"]) { return .vessels }
        if has(["gluteus", "autochthon", "iliopsoas"]) { return .muscles }
        if has(["vertebrae", "rib", "bone", "humerus", "scapula", "clavicula", "femur", "hip", "sacrum", "skull",
                "sternum", "costal cartilages"]) { return .bones }
        return .organs
    }

    /// Display name: the label name with a capital first letter, e.g. "Right kidney".
    static func displayName(for name: String) -> String {
        name.prefix(1).uppercased() + name.dropFirst()
    }
}

extension ServerFileCache {
    nonisolated private static let lesionHex = "#FF2D95" // Theme.lesion; the viewer needs it as text

    /// Splits a record's coloured mesh into organs with its label map, once, and keeps the result in the cache.
    /// Returns nil when the record has no label map, or nothing could be matched: show the whole mesh instead.
    static func organs(for record: APIRecord, meshName: String, using client: HoloServerClient) async throws -> ServerOrgans? {
        guard let labelsFile = record.labelMap,
              let labelsName = fileName(forFileID: labelsFile.id, extension: "nii", server: client.cacheKey),
              let manifestName = fileName(forFileID: "\(record.id)-organs", extension: "json", server: client.cacheKey) else { return nil }

        if let url = url(forName: manifestName), let data = try? Data(contentsOf: url),
           let cached = try? JSONDecoder().decode(ServerOrgans.self, from: data),
           cached.version == ServerOrgans.version,
           cached.meshNames.values.allSatisfy({ self.url(forName: $0) != nil }) {
            return cached
        }

        _ = try await file(labelsFile, extension: "nii", using: client)
        guard let meshURL = url(forName: meshName), let labelsURL = url(forName: labelsName) else { return nil }
        let (names, isFallback) = await labelNames(for: record, using: client)

        let recordID = record.id
        let server = client.cacheKey
        let organs = try await Task.detached(priority: .userInitiated) {
            try split(recordID: recordID, server: server, meshURL: meshURL, labelsURL: labelsURL, names: names)
        }.value
        guard let organs else { return nil }
        // If the record's own table couldn't be read this time, don't keep the bundled names: try again next time.
        if !(isFallback && record.labelTable != nil) {
            try JSONEncoder().encode(organs).write(to: directory.appending(path: manifestName), options: .atomic)
        }
        return organs
    }

    /// The record's label table if it has one and it can be read, else the bundled one (`isFallback`).
    private static func labelNames(for record: APIRecord, using client: HoloServerClient) async
        -> (names: [Int: ServerLabelCatalogue.Entry], isFallback: Bool) {
        guard let tableFile = record.labelTable else { return (ServerLabelCatalogue.bundled, true) }
        do {
            let name = try await file(tableFile, extension: "json", using: client)
            if let url = url(forName: name), let table = ServerLabelCatalogue.table(from: try Data(contentsOf: url)),
               !table.isEmpty {
                return (table, false)
            }
            print("ServerOrgans: the label table isn't valid; using the bundled names")
        } catch {
            print("ServerOrgans: couldn't download the label table (\(error)); using the bundled names")
        }
        return (ServerLabelCatalogue.bundled, true)
    }

    /// Runs off the main actor (from `Task.detached`).
    nonisolated private static func split(recordID: String, server: String, meshURL: URL, labelsURL: URL,
                              names: [Int: ServerLabelCatalogue.Entry]) throws -> ServerOrgans? {
        let mesh = try MZ3.read(Data(contentsOf: meshURL))
        let labels = try LabelMap(contentsOf: labelsURL)
        let counts = labels.labelCounts()
        let present = (1..<256).filter { counts[$0] > 0 }
        let pieces = ServerMeshSplitter.split(mesh, labels: labels, presentLabels: present)
        guard !pieces.isEmpty else { return nil }

        var structures: [Structure] = []
        var meshNames: [String: String] = [:]
        var labelValues: [String: Int] = [:]
        for label in pieces.keys.sorted() {
            guard let piece = pieces[label], let entry = names[label], meshNames[entry.name] == nil,
                  let file = fileName(forFileID: "\(recordID)-organ-\(label)", extension: "mz3", server: server) else { continue }
            let name = entry.name
            try MZ3.write(piece).write(to: directory.appending(path: file), options: .atomic)
            let group = ServerLabelCatalogue.group(for: name)
            structures.append(Structure(
                id: name,
                name: ServerLabelCatalogue.displayName(for: name),
                patientFriendlyName: nil,
                patientDescription: nil,
                group: group,
                colorHex: group == .lesions ? lesionHex : hex(of: piece),
                // The server's volume when its table gives one, else counted from the label map.
                volumeML: entry.ml ?? Double(counts[label]) * labels.voxelVolume / 1000
            ))
            meshNames[name] = file
            labelValues[name] = label
        }
        guard !structures.isEmpty else { return nil }

        // "Show relevant" hides bones and muscles, which cover the organs; everything if that leaves nothing.
        let relevant = structures.filter { $0.group != .bones && $0.group != .muscles }.map(\.id)
        let model = StudyModel(studyId: recordID, caseName: "Server scan", structures: structures,
                               relevantStructureIDs: relevant.isEmpty ? structures.map(\.id) : relevant)
        return ServerOrgans(version: ServerOrgans.version, studyModel: model, meshNames: meshNames,
                            labelValues: labelValues)
    }

    /// The server's colour for an organ (its first vertex: the coloured style is one flat colour per tissue).
    /// Never the lesion colour, which is kept for lesions.
    nonisolated private static func hex(of mesh: SurfaceMesh) -> String {
        guard let c = mesh.colours, c.count >= 3 else { return "#C8A28C" }
        let text = String(format: "#%02X%02X%02X", c[0], c[1], c[2])
        return text == lesionHex ? "#C8A28C" : text
    }
}
