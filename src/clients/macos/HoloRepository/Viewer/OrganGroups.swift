import Foundation

/// A heading in the organ list: a group of organs by tissue ("Bones"), or a part of one ("Vertebrae").
///
/// The groups and their order are the server viewer's (src/server/src/holo/viewer.py, `organGroups`
/// and `organSubgroups`), so a result is listed the same way in both.
struct OrganGroup: Identifiable, Hashable {
    /// The group's path, such as "Bones/Vertebrae": unique, and the same for every result.
    let id: String
    let name: String
    let subgroups: [OrganGroup]
    /// The organs directly in this group, not in one of its parts.
    let organs: [Organ]

    /// Every organ in the group and its parts.
    var allOrgans: [Organ] { subgroups.flatMap(\.allOrgans) + organs }

    /// The ids of the groups an organ is in, outermost first ("Bones", "Bones/Ribs"), to open them all.
    static func path(to organID: Int, in groups: [OrganGroup]) -> [String] {
        guard let group = groups.first(where: { $0.allOrgans.contains { $0.id == organID } }) else { return [] }
        return [group.id] + path(to: organID, in: group.subgroups)
    }

    /// Lists the organs in groups: by tissue, then the parts of a group (vertebrae, ribs, lung lobes).
    /// Empty groups are left out.
    static func grouping(_ organs: [Organ]) -> [OrganGroup] {
        let byGroup = Dictionary(grouping: organs) { group(of: $0.tissue) }
        return order.compactMap { name in
            guard let members = byGroup[name] else { return nil }
            var rest = members
            let parts = (subgroups[name] ?? []).compactMap { part -> OrganGroup? in
                let inPart = rest.filter { part.matches($0.name) }
                guard !inPart.isEmpty else { return nil }
                rest.removeAll { part.matches($0.name) }
                return OrganGroup(id: "\(name)/\(part.name)", name: part.name, subgroups: [],
                                  organs: inPart.sorted(by: part.inOrder))
            }
            return OrganGroup(id: name, name: name, subgroups: parts, organs: rest)
        }
    }

    // MARK: - The groups

    private static let order = ["Internal Organs", "Blood Vessels", "Bones", "Muscles", "Nervous System", "Other Structures"]

    private static func group(of tissue: String) -> String {
        switch tissue {
        case "artery", "vein": "Blood Vessels"
        case "bone": "Bones"
        case "muscle": "Muscles"
        case "nerve", "brain": "Nervous System"
        case "other": "Other Structures"
        default: "Internal Organs"
        }
    }

    private struct Part {
        let name: String
        let pattern: Regex<AnyRegexOutput>
        var inOrder: (Organ, Organ) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        func matches(_ name: String) -> Bool {
            name.wholeMatch(of: pattern) != nil
        }
    }

    private static let subgroups: [String: [Part]] = [
        "Bones": [
            Part(name: "Vertebrae", pattern: try! Regex("vertebrae [ctls][0-9]+").ignoresCase(), inOrder: spineOrder),
            Part(name: "Ribs", pattern: try! Regex("(left|right) rib [0-9]+").ignoresCase()),
        ],
        "Internal Organs": [
            Part(name: "Lung Lobes", pattern: try! Regex("(left|right) lung .+ lobe").ignoresCase()),
        ],
    ]

    /// Top to bottom: neck (C), chest (T), lower back (L), then sacral (S), each by number.
    nonisolated private static func spineOrder(_ a: Organ, _ b: Organ) -> Bool {
        func level(_ organ: Organ) -> (region: Int, number: Int) {
            let code = organ.name.split(separator: " ").last.map(String.init)?.uppercased() ?? ""
            let region = "CTLS".firstIndex(of: code.first ?? "?").map { "CTLS".distance(from: "CTLS".startIndex, to: $0) } ?? 4
            return (region, Int(code.dropFirst()) ?? 0)
        }
        let (left, right) = (level(a), level(b))
        return left.region != right.region ? left.region < right.region : left.number < right.number
    }
}

extension OrganGroup {
    /// What a search shows of this group: all of it when its name matches, else the organs (and parts)
    /// that match. Nil when nothing in it matches.
    func filtered(by text: String) -> OrganGroup? {
        if text.isEmpty || Self.wordStarts(in: name, with: text) { return self }
        let parts = subgroups.compactMap { $0.filtered(by: text) }
        let matching = organs.filter { Self.wordStarts(in: $0.name, with: text) }
        guard !parts.isEmpty || !matching.isEmpty else { return nil }
        return OrganGroup(id: id, name: name, subgroups: parts, organs: matching)
    }

    /// Whether the text starts one of the name's words ("rib" finds "Left rib 3", not "Fibula";
    /// "left rib" finds it too).
    static func wordStarts(in name: String, with text: String) -> Bool {
        let name = name.lowercased(), text = text.lowercased()
        if name.hasPrefix(text) { return true }
        var index = name.startIndex
        while let space = name[index...].firstIndex(where: { !$0.isLetter && !$0.isNumber }) {
            index = name.index(after: space)
            if name[index...].hasPrefix(text) { return true }
        }
        return false
    }
}
