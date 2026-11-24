//
//  AddNoteSheet.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// Writes a clinical note on a patient. The date and author are filled in automatically.
struct AddNoteSheet: View {
    let patientName: String
    let author: String
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var isFocused: Bool
    private let date = Date.now

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Write your note", text: $text, axis: .vertical)
                        .lineLimit(6...16)
                        .focused($isFocused)
                        .accessibilityLabel("Note for \(patientName)")
                } header: {
                    Text("Note")
                } footer: {
                    Text("Notes are for the care team and are never shown to the patient.")
                }

                Section {
                    LabeledContent("Patient", value: patientName)
                    LabeledContent("Author", value: author)
                    LabeledContent("Date", value: date.formatted(.dateTime.day().month(.wide).year().hour().minute()))
                }
            }
            .navigationTitle("Add note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(trimmed)
                        dismiss()
                    }
                    .disabled(trimmed.isEmpty)
                }
            }
            .onAppear { isFocused = true }
        }
        .tint(Theme.doctorAccent)
    }
}

#Preview("Add note") {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            AddNoteSheet(patientName: "Alex Patel", author: "Dr Sarah Smith") { _ in }
        }
}
