//
//  StructuresSheet.swift
//
//
//  Created by Ng Xin Ning on 19/11/2026.
//

import SwiftUI

/// Bottom sheet listing a scan's structures by group: search, show all / relevant, isolate, find (highlight),
/// show/hide, group opacity.
struct StructuresSheet: View {
    let model: StudyViewerModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private func structures(in group: StructureGroup) -> [Structure] {
        let words = query.lowercased().split(separator: " ")
        return model.studyModel.structures(in: group).filter { structure in
            words.allSatisfy { structure.name.lowercased().contains($0) }
        }
    }

    private var visibleGroups: [StructureGroup] {
        model.groups.filter { !structures(in: $0).isEmpty }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: Theme.Spacing.s) {
                        Button("Show all") { model.showAll() }
                            .frame(maxWidth: .infinity, minHeight: 44)
                        Button("Show relevant") { model.showRelevant() }
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                ForEach(visibleGroups) { group in
                    Section(group.displayName) {
                        ForEach(structures(in: group)) { structure in
                            StructureRow(structure: structure, isVisible: model.isVisible(structure),
                                         isHighlighted: model.highlightedID == structure.id,
                                         isolate: { model.isolate(structure) },
                                         highlight: {
                                             model.highlight(model.highlightedID == structure.id ? nil : structure)
                                         },
                                         toggle: { model.toggleVisibility(structure) })
                        }
                        if group.hasAdjustableOpacity && query.isEmpty {
                            OpacityRow(group: group, value: Binding(
                                get: { model.opacity[group] ?? 1 },
                                set: { model.setOpacity($0, for: group) }
                            ))
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if visibleGroups.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find an organ")
            .navigationTitle("Structures")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Rows

/// Colour dot, name and volume (tap to isolate), a find button to highlight it, and an eye button to show or hide.
private struct StructureRow: View {
    let structure: Structure
    let isVisible: Bool
    let isHighlighted: Bool
    let isolate: () -> Void
    let highlight: () -> Void
    let toggle: () -> Void

    @ScaledMetric(relativeTo: .body) private var dotSize: CGFloat = 12

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button(action: isolate) {
                HStack(spacing: Theme.Spacing.s) {
                    Circle()
                        .fill(Color(hex: structure.colorHex))
                        .frame(width: dotSize, height: dotSize)
                        .overlay(Circle().stroke(Theme.cardBorder, lineWidth: 1))
                    Text(structure.name)
                        .font(.body)
                        .foregroundStyle(isVisible ? .primary : .secondary)
                        .multilineTextAlignment(.leading)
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
            .accessibilityLabel([structure.name, structure.volumeSpoken, isVisible ? "shown" : "hidden"]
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
    }
}

/// Opacity slider for a whole group.
private struct OpacityRow: View {
    let group: StructureGroup
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                Text("Opacity")
                    .font(.subheadline)
                Spacer()
                Text(value, format: .percent.precision(.fractionLength(0)))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: 0...1)
                .tint(Theme.doctorAccent)
                .accessibilityLabel("\(group.displayName) opacity")
                .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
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
