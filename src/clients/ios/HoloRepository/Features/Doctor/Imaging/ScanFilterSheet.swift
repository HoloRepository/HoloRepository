//
//  ScanFilterSheet.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// Filters for the scan list: body region, exam date range, review status and report status.
struct ScanFilterSheet: View {
    /// Regions present in the doctor's studies, e.g. ["abdomen", "chest"].
    let bodyRegions: [String]
    let onApply: (ScanFilterOptions) -> Void

    @State private var options: ScanFilterOptions
    @State private var limitsExamDate: Bool
    @State private var examFrom: Date
    @State private var examTo: Date

    init(options: ScanFilterOptions, bodyRegions: [String], onApply: @escaping (ScanFilterOptions) -> Void) {
        self.bodyRegions = bodyRegions
        self.onApply = onApply
        _options = State(initialValue: options)
        _limitsExamDate = State(initialValue: options.examDateRange != nil)
        let defaultFrom = Calendar.current.date(byAdding: .month, value: -3, to: .now) ?? .now
        _examFrom = State(initialValue: options.examDateRange?.lowerBound ?? defaultFrom)
        _examTo = State(initialValue: options.examDateRange?.upperBound ?? .now)
    }

    var body: some View {
        FilterSheet(title: "Filter scans") {
            onApply(ScanFilterOptions())
        } onApply: {
            var applied = options
            applied.examDateRange = limitsExamDate ? examFrom...max(examFrom, examTo) : nil
            onApply(applied)
        } content: {
            Section("Body region") {
                Picker("Body region", selection: $options.bodyRegion) {
                    Text("Any").tag(String?.none)
                    ForEach(bodyRegions, id: \.self) { Text($0.capitalized).tag(String?.some($0)) }
                }
                .pickerStyle(.menu)
            }

            Section("Exam date") {
                Toggle("Limit by date", isOn: $limitsExamDate.animation())
                if limitsExamDate {
                    DatePicker("From", selection: $examFrom, in: ...examTo, displayedComponents: .date)
                    DatePicker("To", selection: $examTo, in: examFrom..., displayedComponents: .date)
                }
            }

            Section {
                Picker("Review status", selection: $options.reviewStatus) {
                    Text("Any").tag(StudyReviewStatus?.none)
                    ForEach(StudyReviewStatus.allCases) { Text($0.displayName).tag(StudyReviewStatus?.some($0)) }
                }
                .pickerStyle(.menu)
            } header: {
                Text("Review status")
            } footer: {
                Text("Whether a clinician has looked through the scan.")
            }

            Section {
                Picker("Report status", selection: $options.reportStatus) {
                    Text("Any").tag(ScanReportStatus?.none)
                    ForEach(ScanReportStatus.allCases) { Text($0.title).tag(ScanReportStatus?.some($0)) }
                }
                .pickerStyle(.menu)
            } header: {
                Text("Report status")
            } footer: {
                Text("From the newest report on the scan.")
            }
        }
    }
}

#Preview("Filter sheet") {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            ScanFilterSheet(options: ScanFilterOptions(bodyRegion: "chest", reviewStatus: .needsReview),
                            bodyRegions: ["abdomen", "chest"]) { _ in }
                .presentationDetents([.medium, .large])
        }
}
