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
    static let version = 4

    let version: Int
    let studyModel: StudyModel
    /// Structure id → mesh file name in `ServerFileCache`.
    let meshNames: [String: String]
    /// Structure id → its value in the label map, to colour it on the 2D views.
    let labelValues: [String: Int]
    /// Structures whose mesh keeps the textured style's tissue data, for the viewer's tissue shader.
    /// Empty when the coloured mesh was split. Lesions are never in it: they stay flat `Theme.lesion`.
    let texturedIDs: [String]
}

/// The server's tissues (`Tissue` in `src/server/src/holo/processing/texturing.py`), in its order: the textured
/// mesh stores a vertex's tissue as this index in its green channel.
nonisolated enum ServerTissue {
    static let names = ["liver", "spleen", "kidney", "pancreas", "adrenal", "thyroid", "prostate", "gallbladder",
                        "heart", "muscle", "bone", "lung", "gut", "bladder", "artery", "vein", "nerve", "brain", "other"]

    /// The average colour of each tissue's texture (`Resources/Viewer/textures/<tissue>.jpg`), as the macOS app
    /// uses for the slices, so an organ looks the same on the slices and in 3D.
    static let averageHex = ["#823226", "#672334", "#833427", "#B28F6A", "#CC9039", "#8A392D", "#B88473", "#405E3B",
                             "#792125", "#752223", "#DFD4B6", "#D48B8D", "#C68E80", "#D5ABA2", "#B4413C", "#4E437A",
                             "#DFD1AC", "#D5B2A8", "#BD9486"]

    /// The tissue a textured mesh's vertex belongs to, or nil if it holds no tissue data.
    static func index(of mesh: SurfaceMesh) -> Int? {
        guard let c = mesh.colours, c.count >= 4 else { return nil }
        let index = Int(c[1])
        return index < names.count ? index : nil
    }
}

/// Names and groups for the server's label values. The names come from the record's own label table
/// (`label_table`, the server's labels.json for that scan) when it has one, else from the bundled copy of the
/// server's `src/server/src/holo/segmentation/labels.json` (`server_labels.json`; refresh it when that changes).
nonisolated enum ServerLabelCatalogue {
    struct Entry: Decodable, Sendable {
        let name: String
        /// Volume in mL, measured by the server; in a record's label table only.
        let ml: Double?
        /// What the structure is made of (`artery`, `vein`, `bone`, `muscle`, an organ's kind, `other`, ...), which
        /// the server groups by; in newer label tables only.
        var tissue: String? = nil
    }

    /// Reads a label table, `{"<value>": {"name", "parent", "ml", "tissue"}}`. Nil if it isn't one.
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

    /// The app's group for a structure. Lesions are checked first, by name, so "bone lesion" is a lesion, not a bone.
    /// Then the label table's `tissue`, as the server's viewer groups (`artery`/`vein` vessels, `bone`, `muscle`,
    /// anything else an organ). Without it, the name's words, as the server's `tissue_of` in
    /// `src/server/src/holo/processing/texturing.py` (keep them in step).
    static func group(for name: String, tissue: String? = nil) -> StructureGroup {
        let n = name.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { n.contains($0) } }
        if has(["tumor", "tumour", "cancer", "mass", "cyst", "lesion"]) { return .lesions }
        switch tissue {
        case "artery", "vein": return .vessels
        case "bone": return .bones
        case "muscle": return .muscles
        case .some: return .organs
        case nil: break
        }
        if has(["artery", "arteries", "aorta", "trunk", "vein", "vena", "venous", "vessel"]) { return .vessels }
        if has(["vertebrae", "rib", "bone", "humerus", "scapula", "clavicula", "femur", "hip", "sacrum", "skull",
                "sternum", "cartilage", "hyoid", "zygomatic", "styloid", "hard palate"]) { return .bones }
        if has(["gluteus", "autochthon", "iliopsoas", "soft palate"]) { return .muscles }
        return .organs
    }

    /// Display name: the label name with a capital first letter, e.g. "Right kidney".
    static func displayName(for name: String) -> String {
        name.prefix(1).uppercased() + name.dropFirst()
    }
}

extension ServerFileCache {
    nonisolated private static let lesionHex = "#FF2D95" // Theme.lesion; the viewer needs it as text

    /// Splits a record's mesh (in `style`) into organs with its label map, once, and keeps the result in the cache.
    /// Returns nil when the record has no label map, or nothing could be matched: show the whole mesh instead.
    static func organs(for record: APIRecord, meshName: String, style: APIMeshStyle,
                       using client: HoloServerClient) async throws -> ServerOrgans? {
        let textured = style == .textured
        guard let labelsFile = record.labelMap,
              let labelsName = fileName(forFileID: labelsFile.id, extension: "nii", server: client.cacheKey),
              let manifestName = fileName(forFileID: "\(record.id)-organs\(textured ? "-textured" : "")",
                                          extension: "json", server: client.cacheKey) else { return nil }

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
            try split(recordID: recordID, server: server, meshURL: meshURL, labelsURL: labelsURL, names: names,
                      textured: textured)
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
                              names: [Int: ServerLabelCatalogue.Entry], textured: Bool) throws -> ServerOrgans? {
        let mesh = try MZ3.read(Data(contentsOf: meshURL))
        let labels = try LabelMap(contentsOf: labelsURL)
        let counts = labels.labelCounts()
        let present = (1..<256).filter { counts[$0] > 0 }
        let pieces = ServerMeshSplitter.split(mesh, labels: labels, presentLabels: present)
        guard !pieces.isEmpty else { return nil }

        var structures: [Structure] = []
        var meshNames: [String: String] = [:]
        var labelValues: [String: Int] = [:]
        var texturedIDs: [String] = []
        for label in pieces.keys.sorted() {
            guard let piece = pieces[label], let entry = names[label], meshNames[entry.name] == nil,
                  let file = fileName(forFileID: "\(recordID)-organ-\(label)\(textured ? "-textured" : "")",
                                      extension: "mz3", server: server) else { continue }
            let name = entry.name
            let group = ServerLabelCatalogue.group(for: name, tissue: entry.tissue)
            let tissue = textured && group != .lesions ? ServerTissue.index(of: piece) : nil
            try MZ3.write(piece, colours: tissue != nil).write(to: directory.appending(path: file), options: .atomic)
            if tissue != nil { texturedIDs.append(name) }
            structures.append(Structure(
                id: name,
                name: ServerLabelCatalogue.displayName(for: name),
                patientFriendlyName: nil,
                patientDescription: nil,
                group: group,
                colorHex: group == .lesions ? lesionHex
                    : tissue.map { ServerTissue.averageHex[$0] } ?? (textured ? "#C8A28C" : hex(of: piece)),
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
                            labelValues: labelValues, texturedIDs: texturedIDs)
    }

    /// The server's colour for an organ (its first vertex: the coloured style is one flat colour per tissue).
    /// Never the lesion colour, which is kept for lesions.
    nonisolated private static func hex(of mesh: SurfaceMesh) -> String {
        guard let c = mesh.colours, c.count >= 3 else { return "#C8A28C" }
        let text = String(format: "#%02X%02X%02X", c[0], c[1], c[2])
        return text == lesionHex ? "#C8A28C" : text
    }
}
