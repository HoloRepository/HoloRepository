//
//  StructuresSheet.swift
//
//
//  Created by Ng Xin Ning on 19/11/2026.
//

import SwiftUI

/// Bottom sheet listing a scan's structures by group, with parts (vertebrae, ribs, lung lobes) inside their groups:
/// search ("Find an organ", by the start of any word), show or hide all (or what the search found), a tick box per
/// group and part, isolate, find (highlight), show/hide, and opacity per group and per structure. A structure tapped
/// in 3D is scrolled to and marked.
struct StructuresSheet: View {
    let model: StudyViewerModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    /// Parts that are open (closed at first, as on macOS).
    @State private var openParts: Set<String> = []

    private var lists: [StructureGroupList] {
        model.groupLists.compactMap { $0.filtered(by: query) }
    }

    /// The structures listed now: all of them, or what the search found.
    private var listed: [Structure] {
        lists.flatMap(\.allStructures)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroller in
                List {
                    Section {
                        HStack(spacing: Theme.Spacing.s) {
                            if query.isEmpty {
                                Button("Show all") { model.showAll() }
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                Button("Show relevant") { model.showRelevant() }
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                Button("Hide all") { model.setVisible(listed, false) }
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            } else {
                                Button("Show these") { model.setVisible(listed, true) }
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .accessibilityHint("Shows every structure the search found.")
                                Button("Hide these") { model.setVisible(listed, false) }
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .accessibilityHint("Hides every structure the search found.")
                            }
                        }
                        .buttonStyle(.bordered)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }

                    ForEach(lists) { list in
                        Section {
                            ForEach(list.parts) { part in
                                partRows(part)
                            }
                            ForEach(list.structures) { structure in
                                row(structure)
                            }
                            if list.group.hasAdjustableOpacity && query.isEmpty {
                                OpacityRow(name: list.group.displayName, isMixed: model.isOpacityMixed(in: list.group),
                                           value: Binding(
                                               get: { model.opacity[list.group] ?? 1 },
                                               set: { model.setOpacity($0, for: list.group) }
                                           ))
                            }
                        } header: {
                            TickHeader(name: list.group.displayName, count: list.allStructures.count,
                                       shown: model.shown(list.allStructures)) { shown in
                                model.setVisible(list.allStructures, shown)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .overlay {
                    if lists.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                }
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find an organ")
                .onChange(of: model.focusedID, initial: true) { _, id in
                    reveal(id, with: scroller)
                }
            }
            .navigationTitle("Structures")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// A part: a row with its tick box that opens to its structures.
    @ViewBuilder
    private func partRows(_ part: StructurePart) -> some View {
        let isOpen = openParts.contains(part.id) || !query.isEmpty
        PartRow(part: part, shown: model.shown(part.structures), isOpen: isOpen,
                setShown: { model.setVisible(part.structures, $0) },
                toggleOpen: {
                    if openParts.contains(part.id) { openParts.remove(part.id) } else { openParts.insert(part.id) }
                })
        .id(part.id)
        if isOpen {
            ForEach(part.structures) { structure in
                row(structure)
                    .padding(.leading, Theme.Spacing.m)
            }
        }
    }

    private func row(_ structure: Structure) -> some View {
        StructureRow(structure: structure, isVisible: model.isVisible(structure),
                     isHighlighted: model.highlightedID == structure.id,
                     isFocused: model.focusedID == structure.id,
                     opacity: structure.group.hasAdjustableOpacity ? model.opacity(of: structure) : nil,
                     hasOwnOpacity: model.structureOpacity[structure.id] != nil,
                     isolate: { model.isolate(structure) },
                     highlight: { model.highlight(model.highlightedID == structure.id ? nil : structure) },
                     toggle: { model.toggleVisibility(structure) },
                     setOpacity: { model.setOpacity($0, for: structure) })
            .id(structure.id)
    }

    /// Opens the part a structure is in, clears a search that hides it, and scrolls to it.
    private func reveal(_ id: String?, with scroller: ScrollViewProxy) {
        guard let id else { return }
        if !listed.contains(where: { $0.id == id }) { query = "" }
        for list in model.groupLists {
            if let part = list.parts.first(where: { $0.structures.contains { $0.id == id } }) { openParts.insert(part.id) }
        }
        Task {
            // After the rows for an opened part exist.
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation { scroller.scrollTo(id, anchor: .center) }
        }
    }
}

// MARK: - Rows

/// A group's heading with a tick box: ticked when all of it is shown, a dash when some is, empty when none is.
private struct TickHeader: View {
    let name: String
    let count: Int
    let shown: StudyViewerModel.Shown
    let setShown: (Bool) -> Void

    var body: some View {
        Button {
            setShown(shown != .all)
        } label: {
            HStack(spacing: Theme.Spacing.s) {
                TickBox(shown: shown)
                Text(name)
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .font(.subheadline.weight(.semibold))
        .accessibilityLabel("\(name), \(count) structures, \(shown.spoken)")
        .accessibilityHint(shown == .all ? "Hides all of them." : "Shows all of them.")
    }
}

/// A part of a group (e.g. Vertebrae): tick box, name and count; tap the row to open or close it.
private struct PartRow: View {
    let part: StructurePart
    let shown: StudyViewerModel.Shown
    let isOpen: Bool
    let setShown: (Bool) -> Void
    let toggleOpen: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button {
                setShown(shown != .all)
            } label: {
                TickBox(shown: shown)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(shown == .all ? "Hide all \(part.name.lowercased())" : "Show all \(part.name.lowercased())")

            Button(action: toggleOpen) {
                HStack {
                    Text(part.name)
                        .font(.body.weight(.semibold))
                    Text("\(part.structures.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(part.name), \(part.structures.count) structures, \(shown.spoken)")
            .accessibilityValue(isOpen ? "open" : "closed")
            .accessibilityHint(isOpen ? "Closes the list." : "Opens the list.")
        }
        .buttonStyle(.borderless)
        .tint(.primary)
    }
}

/// The tick box for a group or part.
private struct TickBox: View {
    let shown: StudyViewerModel.Shown

    var body: some View {
        Image(systemName: shown == .all ? "checkmark.square.fill" : shown == .some ? "minus.square.fill" : "square")
            .foregroundStyle(shown == .none ? Color.secondary : Theme.doctorAccent)
            .accessibilityHidden(true)
    }
}

private extension StudyViewerModel.Shown {
    var spoken: String {
        switch self {
        case .all: "all shown"
        case .some: "some shown"
        case .none: "all hidden"
        }
    }
}

/// Colour dot, name and volume (tap to isolate), a find button to highlight it, and an eye button to show or hide.
/// Touch and hold (or the VoiceOver actions) sets its own opacity in 3D.
private struct StructureRow: View {
    let structure: Structure
    let isVisible: Bool
    let isHighlighted: Bool
    /// Tapped in 3D: marked in the list.
    let isFocused: Bool
    /// Its opacity in 3D; nil for lesions, which are always solid.
    let opacity: Double?
    let hasOwnOpacity: Bool
    let isolate: () -> Void
    let highlight: () -> Void
    let toggle: () -> Void
    let setOpacity: (Double?) -> Void

    @ScaledMetric(relativeTo: .body) private var dotSize: CGFloat = 12

    private static let opacitySteps: [Double] = [1, 0.75, 0.5, 0.25, 0.1]

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button(action: isolate) {
                HStack(spacing: Theme.Spacing.s) {
                    Circle()
                        .fill(Color(hex: structure.colorHex))
                        .frame(width: dotSize, height: dotSize)
                        .overlay(Circle().stroke(Theme.cardBorder, lineWidth: 1))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(structure.name)
                            .font(.body)
                            .foregroundStyle(isVisible ? .primary : .secondary)
                            .multilineTextAlignment(.leading)
                        if let opacity, opacity < 1 {
                            Text("\(opacity.formatted(.percent.precision(.fractionLength(0)))) opaque")
                                .font(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: Theme.Spacing.s)
                    if let volume = structure.volumeText {
                        Text(volume)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel([structure.name, structure.volumeSpoken, isVisible ? "shown" : "hidden",
                                 opacity.flatMap { $0 < 1 ? "\(Int(($0 * 100).rounded())) percent opaque" : nil }]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint("Shows only this structure")

            Button(action: highlight) {
                Image(systemName: isHighlighted ? "scope" : "viewfinder")
                    .font(.body)
                    .foregroundStyle(isHighlighted ? Theme.doctorAccent : .secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(isHighlighted ? "Stop highlighting \(structure.name)" : "Find \(structure.name)")
            .accessibilityHint("Keeps it bright, dims the rest and moves the slices to it.")

            Button(action: toggle) {
                Image(systemName: isVisible ? "eye" : "eye.slash")
                    .font(.body)
                    .foregroundStyle(isVisible ? Theme.doctorAccent : .secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(isVisible ? "Hide \(structure.name)" : "Show \(structure.name)")
        }
        // Several buttons in one row: borderless keeps each tappable on its own.
        .buttonStyle(.borderless)
        .tint(.primary)
        .listRowBackground(isFocused ? Theme.doctorAccent.opacity(0.18) : nil)
        .contextMenu {
            if opacity != nil {
                Section("Opacity in 3D") {
                    ForEach(Self.opacitySteps, id: \.self) { step in
                        Button(step.formatted(.percent.precision(.fractionLength(0)))) { setOpacity(step) }
                    }
                    if hasOwnOpacity {
                        Button("Same as its group", systemImage: "arrow.uturn.backward") { setOpacity(nil) }
                    }
                }
            }
        }
        .accessibilityActions {
            if opacity != nil {
                ForEach(Self.opacitySteps, id: \.self) { step in
                    Button("Opacity \(Int(step * 100)) percent") { setOpacity(step) }
                }
                if hasOwnOpacity {
                    Button("Opacity same as its group") { setOpacity(nil) }
                }
            }
        }
    }
}

/// Opacity slider for a whole group: it sets every structure in it. "Mixed" while they differ.
private struct OpacityRow: View {
    let name: String
    let isMixed: Bool
    @Binding var value: Double

    var body: some View {
        let text = isMixed ? "Mixed" : value.formatted(.percent.precision(.fractionLength(0)))
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                Text("Opacity")
                    .font(.subheadline)
                Spacer()
                Text(text)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: 0...1)
                .tint(Theme.doctorAccent)
                .accessibilityLabel("\(name) opacity")
                .accessibilityValue(text)
        }
        .padding(.vertical, Theme.Spacing.xs)
    }
}

private extension Structure {
    /// As the server's viewer and the macOS and Windows clients: "1,520 mL", "4.2 mL", "< 0.1 mL".
    /// Nil when the server's label table has no volume for it.
    var volumeText: String? {
        volumeML.map { $0 < 0.05 ? "< 0.1 mL" : "\(Self.number($0)) mL" }
    }

    var volumeSpoken: String? {
        volumeML.map { $0 < 0.05 ? "less than 0.1 millilitres" : "\(Self.number($0)) millilitres" }
    }

    private static func number(_ ml: Double) -> String {
        ml.formatted(.number.precision(.fractionLength(ml < 10 ? 1 : 0)))
    }
}
