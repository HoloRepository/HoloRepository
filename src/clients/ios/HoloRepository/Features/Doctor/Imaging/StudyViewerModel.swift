//
//  StudyViewerModel.swift
//
//
//  Created by Ng Xin Ning on 19/11/2026.
//

import Foundation
import Observation

/// Which structures are shown and how opaque each group and structure is, for one study's 3D model.
/// Every change is sent to the web viewer through the bridge.
@Observable
final class StudyViewerModel {
    let studyModel: StudyModel
    /// Body region for the viewer, e.g. "abdomen".
    let region: String
    let bridge: ViewerBridge
    /// Structure id → mesh name in `ServerFileCache`, for server scans cut into organs.
    let meshNames: [String: String]
    /// Each structure's value in the server's label map, for colouring it on the 2D views.
    let labelValues: [String: Int]
    /// Structures drawn with the server's tissue textures (their meshes carry the textured style's data).
    let texturedIDs: Set<String>

    private(set) var visibleIDs: Set<String>
    private(set) var opacity: [StructureGroup: Double]
    /// Structures with their own opacity, over their group's (cleared when the group's slider moves).
    private(set) var structureOpacity: [String: Double] = [:]
    /// The structure to show in the Structures list (tapped in 3D): its row is marked and scrolled to.
    var focusedID: String?
    /// The structure found with search: kept bright while the rest dim, and the 2D views move to it.
    private(set) var highlightedID: String?

    /// `showingRelevantOnly` starts with only the relevant structures visible (the patient's guided view).
    init(studyModel: StudyModel, region: String, bridge: ViewerBridge = ViewerBridge(),
         showingRelevantOnly: Bool = false, meshNames: [String: String] = [:], labelValues: [String: Int] = [:],
         texturedIDs: Set<String> = []) {
        self.labelValues = labelValues
        self.texturedIDs = texturedIDs
        self.studyModel = studyModel
        self.meshNames = meshNames
        self.region = region
        self.bridge = bridge
        visibleIDs = Set(showingRelevantOnly ? studyModel.relevantStructureIDs : studyModel.structures.map(\.id))
        opacity = Dictionary(uniqueKeysWithValues: StructureGroup.allCases.map { ($0, 1.0) })
    }

    /// Groups that have structures, in display order (lesions first).
    var groups: [StructureGroup] {
        StructureGroup.allCases.filter { !studyModel.structures(in: $0).isEmpty }
    }

    /// The groups as the Structures list shows them, with their parts (vertebrae, ribs, lung lobes).
    var groupLists: [StructureGroupList] {
        groups.map { StructureGroupList.make($0, structures: studyModel.structures(in: $0)) }
    }

    /// Whether all, some or none of these structures are shown.
    enum Shown { case all, some, none }

    func shown(_ structures: [Structure]) -> Shown {
        let count = structures.filter { visibleIDs.contains($0.id) }.count
        return count == 0 ? .none : count == structures.count ? .all : .some
    }

    /// A structure's opacity in 3D: its own, else its group's. Lesions are always 1.
    func opacity(of structure: Structure) -> Double {
        guard structure.group.hasAdjustableOpacity else { return 1 }
        return structureOpacity[structure.id] ?? opacity[structure.group] ?? 1
    }

    /// True when the group's structures don't all have the same opacity (its slider says "Mixed").
    func isOpacityMixed(in group: StructureGroup) -> Bool {
        let values = Set(studyModel.structures(in: group).map { opacity(of: $0) })
        return values.count > 1
    }

    /// Name of the structure last tapped in the 3D view, or nil once it's hidden (the viewer clears it too).
    var tappedStructureName: String? {
        tappedStructure?.name
    }

    /// The structure last tapped in the 3D view, or nil once it's hidden.
    var tappedStructure: Structure? {
        guard let id = bridge.tappedStructureID, visibleIDs.contains(id) else { return nil }
        return studyModel.structures.first { $0.id == id }
    }

    var highlightedStructure: Structure? {
        highlightedID.flatMap { id in studyModel.structures.first { $0.id == id } }
    }

    func isVisible(_ structure: Structure) -> Bool {
        visibleIDs.contains(structure.id)
    }

    // MARK: Actions

    /// Sends the model to the viewer. Queued by the bridge until the page is ready.
    func loadInViewer() {
        highlightedID = nil
        bridge.loadCase(studyModel, region: region, visibleIDs: orderedVisibleIDs, meshNames: meshNames,
                        texturedIDs: texturedIDs)
        for group in StructureGroup.allCases where group.hasAdjustableOpacity && opacity[group] != 1 {
            bridge.setOpacity(group, opacity[group] ?? 1)
        }
        for (id, value) in structureOpacity.sorted(by: { $0.key < $1.key }) {
            bridge.setStructureOpacity(id, value)
        }
    }

    /// Shows every structure again, fully solid.
    func showAll() {
        for group in groups {
            let faded = studyModel.structures(in: group).contains { opacity(of: $0) != 1 }
            if faded || opacity[group] != 1 { setOpacity(1, for: group) }
        }
        setVisible(Set(studyModel.structures.map(\.id)))
    }

    /// Shows these structures, fully solid (what a search found).
    func show(_ structures: [Structure]) {
        for structure in structures where opacity(of: structure) != 1 {
            setOpacity(1, for: structure)
        }
        setVisible(structures, true)
    }

    func showRelevant() {
        setVisible(Set(studyModel.relevantStructureIDs))
    }

    /// Show only this structure.
    func isolate(_ structure: Structure) {
        setVisible([structure.id])
    }

    func toggleVisibility(_ structure: Structure) {
        var ids = visibleIDs
        if ids.contains(structure.id) {
            ids.remove(structure.id)
        } else {
            ids.insert(structure.id)
        }
        setVisible(ids)
    }

    /// Sets the whole group, its structures' own opacities included (as the page does).
    func setOpacity(_ value: Double, for group: StructureGroup) {
        guard group.hasAdjustableOpacity else { return }
        opacity[group] = value
        for structure in studyModel.structures(in: group) { structureOpacity[structure.id] = nil }
        bridge.setOpacity(group, value)
    }

    /// One structure's opacity; nil goes back to its group's.
    func setOpacity(_ value: Double?, for structure: Structure) {
        guard structure.group.hasAdjustableOpacity else { return }
        structureOpacity[structure.id] = value
        bridge.setStructureOpacity(structure.id, value)
    }

    /// Shows or hides several structures at once (a group, a part, or what a search found).
    func setVisible(_ structures: [Structure], _ shown: Bool) {
        let ids = Set(structures.map(\.id))
        setVisible(shown ? visibleIDs.union(ids) : visibleIDs.subtracting(ids))
    }

    func resetView() {
        bridge.resetView()
    }

    /// Highlights a structure (showing it if hidden), or ends the highlight with `nil`.
    func highlight(_ structure: Structure?) {
        if let structure, !visibleIDs.contains(structure.id) {
            setVisible(visibleIDs.union([structure.id]))
        }
        highlightedID = structure?.id
        bridge.highlight(structure?.id)
    }


    // MARK: Private

    private func setVisible(_ ids: Set<String>) {
        visibleIDs = ids
        if let highlightedID, !ids.contains(highlightedID) {
            self.highlightedID = nil
            bridge.highlight(nil)
        }
        bridge.setVisible(orderedVisibleIDs)
    }

    /// Visible ids in the model's order, so the JS call is stable.
    private var orderedVisibleIDs: [String] {
        studyModel.structures.map(\.id).filter(visibleIDs.contains)
    }
}
