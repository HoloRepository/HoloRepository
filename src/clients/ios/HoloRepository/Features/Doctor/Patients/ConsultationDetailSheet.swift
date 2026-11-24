//
//  ConsultationDetailSheet.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// Details of a clinic appointment or a non-MDT meeting (MDTs open the full session detail instead).
struct ConsultationDetailSheet: View {
    let entry: ConsultationEntry

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Type", value: entry.typeText)
                    LabeledContent("Date", value: entry.date.formatted(.dateTime.weekday(.wide).day().month(.wide).year()))
                    LabeledContent("Time", value: timeText)
                }
                Section {
                    switch entry {
                    case .session(let session):
                        LabeledContent("Place", value: session.location ?? "Online")
                        ForEach(session.participants ?? [], id: \.self) { name in
                            Label(name, systemImage: "person")
                        }
                        if let reason = entry.reason {
                            LabeledContent("Reason", value: reason)
                        }
                    case .appointment(let appointment):
                        LabeledContent("Clinician", value: appointment.clinicianName)
                        LabeledContent("Department", value: appointment.department)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(entry.typeText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Theme.doctorAccent)
    }

    private var timeText: String {
        switch entry {
        case .session(let session): session.timeRangeText
        case .appointment(let appointment): appointment.date.formatted(date: .omitted, time: .shortened)
        }
    }
}

#Preview {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            if let appointment = MockDataService().appointments.first {
                ConsultationDetailSheet(entry: .appointment(appointment))
            }
        }
}
