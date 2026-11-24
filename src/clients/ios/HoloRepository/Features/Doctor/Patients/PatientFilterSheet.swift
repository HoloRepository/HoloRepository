//
//  PatientFilterSheet.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// Filters for the patient list, using only fields the records have. Apply to use them, Clear to reset.
struct PatientFilterSheet: View {
    let onApply: (PatientFilterOptions) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var options: PatientFilterOptions
    @State private var limitsExamDate: Bool
    @State private var examFrom: Date
    @State private var examTo: Date

    init(options: PatientFilterOptions, onApply: @escaping (PatientFilterOptions) -> Void) {
        self.onApply = onApply
        _options = State(initialValue: options)
        _limitsExamDate = State(initialValue: options.examDateRange != nil)
        let defaultFrom = Calendar.current.date(byAdding: .month, value: -3, to: .now) ?? .now
        _examFrom = State(initialValue: options.examDateRange?.lowerBound ?? defaultFrom)
        _examTo = State(initialValue: options.examDateRange?.upperBound ?? .now)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Assigned to me", isOn: $options.assignedToMe)
                } footer: {
                    Text("Only patients you're the responsible clinician for.")
                }

                Section("Review status") {
                    Picker("Review status", selection: $options.reviewStatus) {
                        ForEach(PatientFilterOptions.ReviewStatus.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                }

                Section("Priority") {
                    Picker("Priority", selection: $options.priority) {
                        ForEach(PatientFilterOptions.Priority.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                }

                Section("Latest exam date") {
                    Toggle("Limit by date", isOn: $limitsExamDate.animation())
                    if limitsExamDate {
                        DatePicker("From", selection: $examFrom, in: ...examTo, displayedComponents: .date)
                        DatePicker("To", selection: $examTo, in: examFrom..., displayedComponents: .date)
                    }
                }
            }
            .navigationTitle("Filter patients")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") {
                        onApply(PatientFilterOptions())
                        dismiss()
                    }
                    .accessibilityLabel("Clear all filters")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        var applied = options
                        applied.examDateRange = limitsExamDate ? examFrom...max(examFrom, examTo) : nil
                        onApply(applied)
                        dismiss()
                    }
                    .accessibilityLabel("Apply filters")
                }
            }
        }
        .tint(Theme.doctorAccent)
    }
}

#Preview("Filter sheet") {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            PatientFilterSheet(options: PatientFilterOptions(assignedToMe: true, priority: .urgent)) { _ in }
                .presentationDetents([.medium, .large])
        }
}
