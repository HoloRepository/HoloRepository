//
//  ServerOrgans.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import Foundation

/// A server scan cut into organs: the structures for the viewer and each one's mesh in `ServerFileCache`.
nonisolated struct ServerOrgans: Codable, Sendable {
    /// Bumped when the cut or the structure details change, so older cached results are rebuilt.
    static let version = 5

    let version: Int
    let studyModel: StudyModel
    /// Structure id → mesh file name in `ServerFileCache`.
    let meshNames: [String: String]
    /// Structure id → its value in the label map, to colour it on the 2D views.
    let labelValues: [String: Int]
    /// Structures whose mesh keeps the textured style's tissue data, for the viewer's tissue shader. Lesions are
    /// never in it: they stay flat `Theme.lesion`.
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

/// Names and groups for the server's labels, from the record's label table (`label_table`).
nonisolated enum ServerLabelCatalogue {
    struct Entry: Decodable, Sendable {
        let name: String
        /// Volume in mL, measured by the server.
        let ml: Double?
        /// What the structure is made of (`artery`, `vein`, `bone`, `muscle`, `nerve`, `brain`, an organ's kind or
        /// `other`): the server groups by it.
        var tissue: String? = nil
    }

    /// Reads a label table, `{"<value>": {"name", "parent", "ml", "tissue"}}`. Nil if it isn't one.
    static func table(from data: Data) -> [Int: Entry]? {
        guard let table = try? JSONDecoder().decode([String: Entry].self, from: data) else { return nil }
        return Dictionary(table.compactMap { key, entry in Int(key).map { ($0, entry) } }, uniquingKeysWith: { a, _ in a })
    }

    /// The app's group for a structure, from its tissue, as the server's viewer groups: `artery` and `vein` vessels,
    /// `bone` bones, `muscle` muscles, `nerve` and `brain` the nervous system, an organ's kind (a tissue in
    /// `ServerTissue.names`) organs, and `other` or anything the app doesn't know other structures.
    /// Lesions come first, by name: the server gives tumours, cysts and masses the tissue `other`, as it does the
    /// airway and the eyes, and the app shows lesions apart, in `Theme.lesion`.
    static func group(for name: String, tissue: String?) -> StructureGroup {
        let n = name.lowercased()
        if ["tumor", "tumour", "cancer", "mass", "cyst", "lesion"].contains(where: n.contains) { return .lesions }
        switch tissue {
        case "artery", "vein": return .vessels
        case "bone": return .bones
        case "muscle": return .muscles
        case "nerve", "brain": return .nervousSystem
        case let tissue? where tissue != "other" && ServerTissue.names.contains(tissue): return .organs
        default: return .other
        }
    }

    /// Display name: the label name with a capital first letter, e.g. "Right kidney".
    static func displayName(for name: String) -> String {
        name.prefix(1).uppercased() + name.dropFirst()
    }
}

extension ServerFileCache {
    nonisolated private static let lesionHex = "#FF2D95" // Theme.lesion; the viewer needs it as text
    nonisolated private static let fallbackHex = "#C8A28C"

    /// Cuts the record's textured mesh (`meshName`) into organs with its `mesh_parts`, names them from its label
    /// table, once, and keeps the result in the cache. Returns nil when the record has no mesh parts or label table
    /// (jobs meshed before they existed), or nothing could be cut: show the whole model instead.
    static func organs(for record: APIRecord, meshName: String,
                       using client: HoloServerClient) async throws -> ServerOrgans? {
        guard let partsFile = record.meshParts, let tableFile = record.labelTable,
              let manifestName = fileName(forFileID: "\(record.id)-organs", extension: "json",
                                          server: client.cacheKey) else { return nil }

        if let url = url(forName: manifestName), let data = try? Data(contentsOf: url),
           let cached = try? JSONDecoder().decode(ServerOrgans.self, from: data),
           cached.version == ServerOrgans.version,
           cached.meshNames.values.allSatisfy({ self.url(forName: $0) != nil }) {
            return cached
        }

        let partsName = try await file(partsFile, extension: "json", using: client)
        let tableName = try await file(tableFile, extension: "json", using: client)
        guard let meshURL = url(forName: meshName), let partsURL = url(forName: partsName),
              let tableURL = url(forName: tableName) else { return nil }

        let recordID = record.id
        let server = client.cacheKey
        let organs = try await Task.detached(priority: .userInitiated) {
            try cut(recordID: recordID, server: server, meshURL: meshURL, partsURL: partsURL, tableURL: tableURL)
        }.value
        guard let organs else { return nil }
        try JSONEncoder().encode(organs).write(to: directory.appending(path: manifestName), options: .atomic)
        return organs
    }

    /// Runs off the main actor (from `Task.detached`).
    nonisolated private static func cut(recordID: String, server: String, meshURL: URL, partsURL: URL,
                                        tableURL: URL) throws -> ServerOrgans? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let parts = try? decoder.decode([APIMeshPart].self, from: Data(contentsOf: partsURL)),
              let names = ServerLabelCatalogue.table(from: try Data(contentsOf: tableURL)) else {
            print("ServerOrgans: the mesh parts or label table aren't valid")
            return nil
        }
        let mesh = try MZ3.read(Data(contentsOf: meshURL))

        var structures: [Structure] = []
        var meshNames: [String: String] = [:]
        var labelValues: [String: Int] = [:]
        var texturedIDs: [String] = []
        for range in parts.sorted(by: { $0.label < $1.label }) {
            let label = range.label
            guard let entry = names[label], meshNames[entry.name] == nil,
                  let file = fileName(forFileID: "\(recordID)-organ-\(label)", extension: "mz3", server: server)
            else { continue }
            guard let piece = mesh.part(range) else {
                print("ServerOrgans: mesh part \(label) is outside the mesh; left out")
                continue
            }
            let name = entry.name
            let baked = ServerTissue.index(of: piece)
            // The table's tissue; older tables have none, so the tissue in the mesh, as the server's viewer does.
            let group = ServerLabelCatalogue.group(for: name, tissue: entry.tissue ?? baked.map { ServerTissue.names[$0] })
            let tissue = group != .lesions ? baked : nil
            try MZ3.write(piece, colours: tissue != nil).write(to: directory.appending(path: file), options: .atomic)
            if tissue != nil { texturedIDs.append(name) }
            structures.append(Structure(
                id: name,
                name: ServerLabelCatalogue.displayName(for: name),
                patientFriendlyName: nil,
                patientDescription: nil,
                group: group,
                colorHex: group == .lesions ? lesionHex : tissue.map { ServerTissue.averageHex[$0] } ?? fallbackHex,
                volumeML: entry.ml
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
}
