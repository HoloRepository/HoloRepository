//
//  AnnotationsSheet.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import SwiftUI

/// The scan's pins and measurements, saved on this phone. Tapping one shows it in the viewer.
struct AnnotationsSheet: View {
    let store: ScanAnnotationsStore
    /// Display name for a structure id, e.g. "right kidney" → "Right kidney".
    let structureName: (String) -> String?
    let showPin: (ScanPin) -> Void
    let editPin: (ScanPin) -> Void
    let showMeasurement: (ScanMeasurement) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.pins.isEmpty && store.measurements.isEmpty {
                    ContentUnavailableView {
                        Label("No pins or measurements", systemImage: "mappin.and.ellipse")
                    } description: {
                        Text("On a slice, tap Pin to add a note at the crosshair, or Measure and drag to measure a distance.")
                    }
                } else {
                    list
                }
            }
            .navigationTitle("Pins and measurements")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var list: some View {
        List {
            if !store.pins.isEmpty {
                Section("Pins") {
                    ForEach(store.pins) { pin in
                        Button { showPin(pin) } label: { pinRow(pin) }
                            .accessibilityHint("Shows this pin in the viewer.")
                            .swipeActions {
                                Button("Delete", role: .destructive) { store.remove(pin) }
                                Button("Edit") { editPin(pin) }
                            }
                    }
                }
            }
            if !store.measurements.isEmpty {
                Section {
                    ForEach(store.measurements) { measurement in
                        Button { showMeasurement(measurement) } label: { measurementRow(measurement) }
                            .accessibilityHint("Shows the slice this was measured on.")
                            .swipeActions {
                                Button("Delete", role: .destructive) { store.remove(measurement) }
                            }
                    }
                } header: {
                    HStack {
                        Text("Measurements")
                        Spacer()
                        Button("Clear all", role: .destructive) { store.removeAllMeasurements() }
                            .font(.subheadline)
                            .textCase(nil)
                    }
                }
            }
            Section {
            } footer: {
                Text("Saved on this phone only. Not sent to the server or shown to the patient. Swipe left to edit or delete.")
            }
        }
        .listStyle(.insetGrouped)
    }

    private func pinRow(_ pin: ScanPin) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Text("\(pin.number)")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 28, minHeight: 28)
                .background(Theme.cardBorder, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(pin.note.isEmpty ? "No note" : pin.note)
                    .font(.body)
                    .foregroundStyle(pin.note.isEmpty ? .secondary : .primary)
                Text(details(of: pin))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary) // a row, not a link: no accent colour
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Pin \(pin.number). \(pin.note.isEmpty ? "No note" : pin.note). \(details(of: pin))")
    }

    private func details(of pin: ScanPin) -> String {
        var parts: [String] = []
        if let id = pin.structureID, let name = structureName(id) { parts.append(name) }
        parts.append(ViewerView(rawValue: pin.view)?.displayName ?? pin.view)
        parts.append(pin.createdAt.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }

    private func measurementRow(_ measurement: ScanMeasurement) -> some View {
        HStack {
            Label {
                Text("\(measurement.line.distance.formatted(.number.precision(.fractionLength(1)))) mm")
                    .monospacedDigit()
            } icon: {
                Image(systemName: "ruler")
            }
            Spacer()
            Text("\(ViewerView(rawValue: measurement.view)?.displayName ?? measurement.view) · \(measurement.createdAt.formatted(date: .omitted, time: .shortened))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
    }
}
