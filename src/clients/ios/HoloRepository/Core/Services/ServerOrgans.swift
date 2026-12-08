//
//  ServerOrgans.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import Foundation

/// A server scan split into organs: the structures for the viewer and each one's mesh in `ServerFileCache`.
struct ServerOrgans: Codable, Sendable {
    /// Bumped when the split or the structure details change, so older cached results are rebuilt.
    static let version = 1

    let version: Int
    let studyModel: StudyModel
    /// Structure id → mesh file name in `ServerFileCache`.
    let meshNames: [String: String]
}

/// Names and groups for the server's label values, from a copy of the server's
/// `src/server/src/holo/segmentation/labels.json` (bundled as `server_labels.json`; refresh it when that changes).
enum ServerLabelCatalogue {
    private struct Entry: Decodable { let name: String }

    /// Label value → NV-Segment-CT label name, e.g. 5 → "right kidney".
    static let names: [Int: String] = {
        guard let url = Bundle.main.url(forResource: "server_labels", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: table.compactMap { key, entry in Int(key).map { ($0, entry.name) } })
    }()

    /// NV-Segment-CT label name → label value, e.g. "right kidney" → 5.
    static let values: [String: Int] = Dictionary(names.map { ($0.value, $0.key) }, uniquingKeysWith: min)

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
    private static let lesionHex = "#FF2D95" // Theme.lesion; the viewer needs it as text

    /// Splits a record's coloured mesh into organs with its label map, once, and keeps the result in the cache.
    /// Returns nil when the record has no label map, or nothing could be matched: show the whole mesh instead.
    static func organs(for record: APIRecord, meshName: String, using client: HoloServerClient) async throws -> ServerOrgans? {
        guard let labelsFile = record.labelMap,
              let labelsName = fileName(forFileID: labelsFile.id, extension: "nii"),
              let manifestName = fileName(forFileID: "\(record.id)-organs", extension: "json") else { return nil }

        if let url = url(forName: manifestName), let data = try? Data(contentsOf: url),
           let cached = try? JSONDecoder().decode(ServerOrgans.self, from: data),
           cached.version == ServerOrgans.version,
           cached.meshNames.values.allSatisfy({ self.url(forName: $0) != nil }) {
            return cached
        }

        _ = try await file(labelsFile, extension: "nii", using: client)
        guard let meshURL = url(forName: meshName), let labelsURL = url(forName: labelsName) else { return nil }

        let recordID = record.id
        let organs = try await Task.detached(priority: .userInitiated) {
            try split(recordID: recordID, meshURL: meshURL, labelsURL: labelsURL)
        }.value
        guard let organs else { return nil }
        try JSONEncoder().encode(organs).write(to: directory.appending(path: manifestName), options: .atomic)
        return organs
    }

    private static func split(recordID: String, meshURL: URL, labelsURL: URL) throws -> ServerOrgans? {
        let mesh = try MZ3.read(Data(contentsOf: meshURL))
        let labels = try LabelMap(contentsOf: labelsURL)
        let counts = labels.labelCounts()
        let present = (1..<256).filter { counts[$0] > 0 }
        let pieces = ServerMeshSplitter.split(mesh, labels: labels, presentLabels: present)
        guard !pieces.isEmpty else { return nil }

        var structures: [Structure] = []
        var meshNames: [String: String] = [:]
        for label in pieces.keys.sorted() {
            guard let piece = pieces[label], let name = ServerLabelCatalogue.names[label],
                  let file = fileName(forFileID: "\(recordID)-organ-\(label)", extension: "mz3") else { continue }
            try MZ3.write(piece).write(to: directory.appending(path: file), options: .atomic)
            let group = ServerLabelCatalogue.group(for: name)
            structures.append(Structure(
                id: name,
                name: ServerLabelCatalogue.displayName(for: name),
                patientFriendlyName: nil,
                patientDescription: nil,
                group: group,
                colorHex: group == .lesions ? lesionHex : hex(of: piece),
                volumeML: Double(counts[label]) * labels.voxelVolume / 1000
            ))
            meshNames[name] = file
        }
        guard !structures.isEmpty else { return nil }

        // "Show relevant" hides bones and muscles, which cover the organs; everything if that leaves nothing.
        let relevant = structures.filter { $0.group != .bones && $0.group != .muscles }.map(\.id)
        let model = StudyModel(studyId: recordID, caseName: "Server scan", structures: structures,
                               relevantStructureIDs: relevant.isEmpty ? structures.map(\.id) : relevant)
        return ServerOrgans(version: ServerOrgans.version, studyModel: model, meshNames: meshNames)
    }

    /// The server's colour for an organ (its first vertex: the coloured style is one flat colour per tissue).
    /// Never the lesion colour, which is kept for lesions.
    private static func hex(of mesh: SurfaceMesh) -> String {
        guard let c = mesh.colours, c.count >= 3 else { return "#C8A28C" }
        let text = String(format: "#%02X%02X%02X", c[0], c[1], c[2])
        return text == lesionHex ? "#C8A28C" : text
    }
}
