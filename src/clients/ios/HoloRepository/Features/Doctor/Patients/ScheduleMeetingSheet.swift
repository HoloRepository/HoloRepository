//
//  ScheduleMeetingSheet.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// Schedules a meeting about one patient. Saved on the device; it then appears in Home's
/// Upcoming meetings, the Video Meeting tab and the patient's consultation history.
/// No invitations are sent and no video call is created (March).
struct ScheduleMeetingSheet: View {
    let patient: Patient
    /// The patient's latest study, attached as the case to discuss.
    let study: Study?
    let organiser: String
    let onSave: (MDTSession) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var kind: MDTSessionKind = .mdt
    @State private var start: Date = ScheduleMeetingSheet.defaultStart()
    @State private var durationMinutes = 60

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Meeting") {
                    TextField("Title, e.g. Surgical planning", text: $title)
                        .accessibilityLabel("Meeting title")
                    Picker("Type", selection: $kind) {
                        ForEach(MDTSessionKind.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.menu)
                }

                Section("When") {
                    DatePicker("Date and time", selection: $start, in: Date.now...)
                    Picker("Length", selection: $durationMinutes) {
                        ForEach([15, 30, 45, 60, 90], id: \.self) { Text("\($0) minutes").tag($0) }
                    }
                    .pickerStyle(.menu)
                }

                Section {
                    LabeledContent("Patient", value: patient.name)
                    LabeledContent("Scan", value: study.map { "\($0.description), \($0.date.formatted(.dateTime.day().month(.abbreviated).year()))" }
                                   ?? "No scan attached")
                    LabeledContent("Organiser", value: organiser)
                } header: {
                    Text("Attached")
                } footer: {
                    Text("Saved on this phone. Invitations and video links arrive in March.")
                }
            }
            .navigationTitle("Schedule meeting")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(session)
                        dismiss()
                    }
                    .disabled(trimmedTitle.isEmpty)
                }
            }
        }
        .tint(Theme.doctorAccent)
    }

    private var session: MDTSession {
        MDTSession(id: "m-local-\(UUID().uuidString)", patientId: patient.id, caseName: trimmedTitle,
                   startTime: start, participantCount: 1, status: .scheduled,
                   endTime: start.addingTimeInterval(TimeInterval(durationMinutes * 60)),
                   specialty: nil, location: nil, participants: [organiser],
                   cases: study.map { [MDTCase(patientId: patient.id, studyId: $0.id)] },
                   kind: kind)
    }

    /// Tomorrow at 09:00.
    private static func defaultStart() -> Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now)) ?? .now
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }
}

#Preview("Schedule meeting") {
    let service = MockDataService()
    Color.clear
        .sheet(isPresented: .constant(true)) {
            ScheduleMeetingSheet(patient: service.patients[0], study: service.studies.first,
                                 organiser: "Dr Sarah Smith") { _ in }
        }
}
