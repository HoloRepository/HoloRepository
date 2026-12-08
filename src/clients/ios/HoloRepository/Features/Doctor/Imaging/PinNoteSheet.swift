//
//  PinNoteSheet.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import SwiftUI

/// Writes the short note for a new pin, or edits (or deletes) an existing pin's note.
struct PinNoteSheet: View {
    enum Mode {
        /// A new pin at the crosshair. `structureName`: what the label map has there, if anything.
        case new(structureName: String?)
        case edit(ScanPin, structureName: String?)
    }

    let mode: Mode
    let onSave: (String) -> Void
    var onDelete: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var note: String
    @FocusState private var isFocused: Bool

    init(mode: Mode, onSave: @escaping (String) -> Void, onDelete: @escaping () -> Void = {}) {
        self.mode = mode
        self.onSave = onSave
        self.onDelete = onDelete
        if case .edit(let pin, _) = mode {
            _note = State(initialValue: pin.note)
        } else {
            _note = State(initialValue: "")
        }
    }

    private var title: String {
        switch mode {
        case .new: "New pin"
        case .edit(let pin, _): "Pin \(pin.number)"
        }
    }

    private var structureName: String? {
        switch mode {
        case .new(let name), .edit(_, let name): name
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Note", text: $note, axis: .vertical)
                        .lineLimit(3...6)
                        .focused($isFocused)
                        .onChange(of: note) { _, text in
                            if text.count > ScanPin.maxNoteLength { note = String(text.prefix(ScanPin.maxNoteLength)) }
                        }
                        .accessibilityLabel("Note")
                } header: {
                    if let structureName {
                        Text("At \(structureName)")
                    }
                } footer: {
                    Text("\(note.count)/\(ScanPin.maxNoteLength) · Saved on this phone only, not sent to the server.")
                        .monospacedDigit()
                }

                if case .edit(let pin, _) = mode {
                    Section {
                        LabeledContent("Placed on", value: ViewerView(rawValue: pin.view)?.displayName ?? pin.view)
                        LabeledContent("Added", value: pin.createdAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    Section {
                        Button("Delete pin", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(note)
                        dismiss()
                    }
                }
            }
            .onAppear { isFocused = true }
        }
    }
}

#Preview {
    PinNoteSheet(mode: .new(structureName: "Right kidney")) { _ in }
}
