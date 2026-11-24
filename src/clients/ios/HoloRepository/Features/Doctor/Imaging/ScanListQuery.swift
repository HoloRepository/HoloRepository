//
//  ScanListQuery.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import Foundation

/// The report side of a scan, from its reports (including drafts made with Generate report).
/// Separate from the scan's own review status.
enum ScanReportStatus: String, CaseIterable, Identifiable, Hashable {
    case noReport, aiGenerated, requiresReview, approved

    var id: Self { self }

    var title: String {
        switch self {
        case .noReport: "No report yet"
        case .aiGenerated: "AI-generated"
        case .requiresReview: "Requires review"
        case .approved: "Approved"
        }
    }
}

/// The four chips above the scan list.
enum ScanQuickFilter: String, CaseIterable, Identifiable, Hashable {
    case recent, needsReview, pendingReport, all

    var id: Self { self }

    var title: String {
        switch self {
        case .recent: "Recent"
        case .needsReview: "Needs review"
        case .pendingReport: "Pending report"
        case .all: "All scans"
        }
    }

    /// "Recent" means scanned in the last 30 days.
    static let recentWindow: TimeInterval = 30 * 24 * 60 * 60
}

/// The Sort menu.
enum ScanSort: String, CaseIterable, Identifiable, Hashable {
    case newest, oldest, patientAscending, patientDescending, scanType, reviewPriority

    var id: Self { self }

    var title: String {
        switch self {
        case .newest: "Newest first"
        case .oldest: "Oldest first"
        case .patientAscending: "Patient A–Z"
        case .patientDescending: "Patient Z–A"
        case .scanType: "Scan type"
        case .reviewPriority: "Review priority"
        }
    }
}

/// The Filter sheet. Only fields the studies and reports have. Nil means any.
struct ScanFilterOptions: Equatable {
    var bodyRegion: String?
    var examDateRange: ClosedRange<Date>?
    var reviewStatus: StudyReviewStatus?
    var reportStatus: ScanReportStatus?

    var activeCount: Int {
        [bodyRegion != nil, examDateRange != nil, reviewStatus != nil, reportStatus != nil].filter { $0 }.count
    }
}

/// What the scan list needs to know about one study.
struct ScanListItem: Identifiable, Hashable {
    let study: Study
    let patient: Patient
    /// From the newest report on the study.
    let reportStatus: ScanReportStatus
    /// No report, or a report on the study that isn't approved yet.
    let isPendingReport: Bool
    /// An open task on this study with priority urgent (for "Review priority" sorting only).
    let hasUrgentTask: Bool
    /// Patient name, hospital number, study name and study ID.
    let searchText: String

    var id: String { study.id }
}

extension PatientsModel {
    /// One item per authorised study. `tasks` come from `DoctorHomeModel` (already authorised).
    func scanItems(tasks: [DoctorTask]) -> [ScanListItem] {
        allStudies.compactMap { study in
            guard let patient = patient(id: study.patientId) else { return nil }
            let reports = reports(for: patient.id).filter { $0.studyId == study.id }  // newest first
            let status: ScanReportStatus = switch reports.first {
            case nil: .noReport
            case let report? where report.approvedForPatient: .approved
            case let report? where report.verificationState == .aiGenerated: .aiGenerated
            default: .requiresReview
            }
            return ScanListItem(
                study: study,
                patient: patient,
                reportStatus: status,
                isPendingReport: reports.isEmpty || reports.contains { !$0.approvedForPatient },
                hasUrgentTask: tasks.contains { $0.studyId == study.id && $0.isUrgent && $0.status != .completed },
                searchText: [patient.name, patient.hospitalNumber, study.shortName, study.description, study.id]
                    .joined(separator: " "))
        }
    }

    /// Distinct body regions of the authorised studies, for the Filter sheet.
    var bodyRegions: [String] {
        Array(Set(allStudies.map(\.bodyRegion))).sorted()
    }
}

extension Array where Element == ScanListItem {
    func matching(_ quickFilter: ScanQuickFilter, now: Date = .now) -> [ScanListItem] {
        switch quickFilter {
        case .recent:
            filter { $0.study.date <= now && now.timeIntervalSince($0.study.date) <= ScanQuickFilter.recentWindow }
        case .needsReview: filter { $0.study.reviewStatus != .reviewed }
        case .pendingReport: filter(\.isPendingReport)
        case .all: self
        }
    }

    func matching(_ options: ScanFilterOptions, calendar: Calendar = .current) -> [ScanListItem] {
        filter { item in
            if let region = options.bodyRegion, item.study.bodyRegion != region { return false }
            if let status = options.reviewStatus, item.study.reviewStatus != status { return false }
            if let status = options.reportStatus, item.reportStatus != status { return false }
            if let range = options.examDateRange {
                let start = calendar.startOfDay(for: range.lowerBound)
                let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: range.upperBound))
                    ?? range.upperBound
                if item.study.date < start || item.study.date >= end { return false }
            }
            return true
        }
    }

    /// Patient name, hospital number (full or partial), study name or study ID. Case- and accent-insensitive.
    func matching(search query: String) -> [ScanListItem] {
        let words = query.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return self }
        return filter { item in
            words.allSatisfy { item.searchText.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    func sorted(by sort: ScanSort) -> [ScanListItem] {
        let newest: (ScanListItem, ScanListItem) -> Bool = { $0.study.date > $1.study.date }
        let byPatient: (ScanListItem, ScanListItem) -> Bool = { lhs, rhs in
            let order = lhs.patient.name.localizedStandardCompare(rhs.patient.name)
            return order == .orderedSame ? newest(lhs, rhs) : order == .orderedAscending
        }
        switch sort {
        case .newest: return sorted(by: newest)
        case .oldest: return sorted { $0.study.date < $1.study.date }
        case .patientAscending: return sorted(by: byPatient)
        case .patientDescending: return sorted { byPatient($1, $0) }
        case .scanType:
            return sorted { lhs, rhs in
                let order = lhs.study.shortName.localizedStandardCompare(rhs.study.shortName)
                return order == .orderedSame ? newest(lhs, rhs) : order == .orderedAscending
            }
        case .reviewPriority:
            let rank: (StudyReviewStatus) -> Int = { [.needsReview: 0, .inReview: 1, .reviewed: 2][$0] ?? 3 }
            return sorted { lhs, rhs in
                if lhs.hasUrgentTask != rhs.hasUrgentTask { return lhs.hasUrgentTask }
                if lhs.study.reviewStatus != rhs.study.reviewStatus {
                    return rank(lhs.study.reviewStatus) < rank(rhs.study.reviewStatus)
                }
                return newest(lhs, rhs)
            }
        }
    }
}
