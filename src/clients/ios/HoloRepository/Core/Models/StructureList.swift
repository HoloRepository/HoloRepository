//
//  StructureList.swift
//
//
//  Created by Ng Xin Ning on 15/12/2026.
//

import Foundation

/// A part of a group in the Structures list, e.g. "Vertebrae" in Bones: shown, hidden and faded together.
nonisolated struct StructurePart: Identifiable, Hashable, Sendable {
    /// "<group>/<name>", e.g. "bones/Vertebrae".
    let id: String
    let name: String
    let structures: [Structure]
}

/// How the Structures list arranges one group: its parts first, then the structures in no part. The parts follow
/// the server's own viewer (`organSubgroups` in `src/server/src/holo/viewer.py`) and the macOS app, by label name:
/// the server's label table has no parts (its `parent` only links a lesion to its organ).
nonisolated struct StructureGroupList: Identifiable, Hashable, Sendable {
    let group: StructureGroup
    let parts: [StructurePart]
    let structures: [Structure]

    var id: StructureGroup { group }

    /// Everything in the group, parts included.
    var allStructures: [Structure] { parts.flatMap(\.structures) + structures }

    private struct Rule {
        let name: String
        let pattern: Regex<AnyRegexOutput>
        /// Fewer matches than this stay single rows (a heart without its chambers).
        var minimum = 1
        var spineOrder = false
    }

    private static let rules: [StructureGroup: [Rule]] = [
        .bones: [
            Rule(name: "Vertebrae", pattern: try! Regex("vertebrae [ctls][0-9]+").ignoresCase(), spineOrder: true),
            Rule(name: "Ribs", pattern: try! Regex("(left|right) rib [0-9]+").ignoresCase()),
        ],
        .organs: [
            Rule(name: "Lung lobes", pattern: try! Regex("(left|right) lung .+ lobe").ignoresCase()),
            // The cardiac add-on's parts of the heart.
            Rule(name: "Heart", pattern: try! Regex("heart|myocardium|(left|right) (atrium|ventricle)").ignoresCase(),
                 minimum: 2),
        ],
    ]

    /// Arranges a group's structures (in the model's order) into its parts and the rest.
    static func make(_ group: StructureGroup, structures: [Structure]) -> StructureGroupList {
        var rest = structures
        var parts: [StructurePart] = []
        for rule in rules[group] ?? [] {
            var matching = rest.filter { $0.id.wholeMatch(of: rule.pattern) != nil }
            guard matching.count >= rule.minimum, !matching.isEmpty else { continue }
            matching.sort(by: rule.spineOrder ? spineOrder : { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
            let ids = Set(matching.map(\.id))
            rest.removeAll { ids.contains($0.id) }
            parts.append(StructurePart(id: "\(group.rawValue)/\(rule.name)", name: rule.name, structures: matching))
        }
        return StructureGroupList(group: group, parts: parts, structures: rest)
    }

    /// Top to bottom: neck (C), chest (T), lower back (L), then sacral (S), each by number.
    private static func spineOrder(_ a: Structure, _ b: Structure) -> Bool {
        func level(_ structure: Structure) -> (region: Int, number: Int) {
            let code = structure.id.split(separator: " ").last.map { $0.uppercased() } ?? ""
            let region = code.first.flatMap { "CTLS".firstIndex(of: $0) }
                .map { "CTLS".distance(from: "CTLS".startIndex, to: $0) } ?? 4
            return (region, Int(code.dropFirst()) ?? 0)
        }
        let (left, right) = (level(a), level(b))
        return left.region != right.region ? left.region < right.region : left.number < right.number
    }

    /// What a search shows of the group: all of it when the group's name matches, else the parts and structures
    /// that match (a part whole when its name matches). Nil when nothing matches.
    func filtered(by query: String) -> StructureGroupList? {
        let text = query.trimmingCharacters(in: .whitespaces)
        if text.isEmpty || Self.wordStarts(in: group.displayName, with: text) { return self }
        let parts = parts.compactMap { part -> StructurePart? in
            if Self.wordStarts(in: part.name, with: text) { return part }
            let matching = part.structures.filter { Self.wordStarts(in: $0.name, with: text) }
            return matching.isEmpty ? nil : StructurePart(id: part.id, name: part.name, structures: matching)
        }
        let matching = structures.filter { Self.wordStarts(in: $0.name, with: text) }
        guard !parts.isEmpty || !matching.isEmpty else { return nil }
        return StructureGroupList(group: group, parts: parts, structures: matching)
    }

    /// Whether the text starts one of the name's words, as the macOS app searches: "rib" finds "Left rib 3" but not
    /// "Fibula"; "left lung" finds "Left lung upper lobe".
    static func wordStarts(in name: String, with text: String) -> Bool {
        let name = name.lowercased(), text = text.lowercased()
        guard !text.isEmpty else { return true }
        if name.hasPrefix(text) { return true }
        var index = name.startIndex
        while let gap = name[index...].firstIndex(where: { !$0.isLetter && !$0.isNumber }) {
            index = name.index(after: gap)
            if name[index...].hasPrefix(text) { return true }
        }
        return false
    }
}
