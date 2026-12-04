//
//  ClinicalNotesView.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// Every clinician note on a patient, newest first. Opened from "See all notes" on the record.
struct ClinicalNotesView: View {
    let notes: [ClinicalNote]

    var body: some View {
        Group {
            if notes.isEmpty {
                ContentUnavailableView("No notes yet", systemImage: "square.and.pencil",
                                       description: Text("Notes added from the patient record show here."))
            } else {
                List(notes) { note in
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text(note.text)
                            .font(.body)
                        Text("\(note.author) · \(note.createdAt.formatted(.dateTime.day().month(.abbreviated).year().hour().minute()))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, Theme.Spacing.xs)
                    .accessibilityElement(children: .combine)
                    .listRowBackground(Theme.card)
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Theme.background)
        .navigationTitle("Clinical notes")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        ClinicalNotesView(notes: [
            ClinicalNote(id: "n1", patientId: "p-001", text: "Discussed partial nephrectomy. Patient keen to proceed.",
                         createdAt: .now, author: "Dr Sarah Smith")
        ])
    }
    .tint(Theme.doctorAccent)
}
