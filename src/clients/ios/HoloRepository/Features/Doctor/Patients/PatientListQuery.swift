//
//  PatientListQuery.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import Foundation

/// The four chips above the patient list.
enum PatientQuickFilter: String, CaseIterable, Identifiable, Hashable {
    case recent, needsReview, urgent, all

    var id: Self { self }

    var title: String {
        switch self {
        case .recent: "Recent"
        case .needsReview: "Needs review"
        case .urgent: "Urgent"
        case .all: "All patients"
        }
    }

    /// "Recent" means a study, report or consultation in the last 30 days.
    static let recentWindow: TimeInterval = 30 * 24 * 60 * 60
}

/// The Sort menu.
enum PatientSort: String, CaseIterable, Identifiable, Hashable {
    case recentActivity, oldestActivity, nameAscending, nameDescending, priority

    var id: Self { self }

    var title: String {
        switch self {
        case .recentActivity: "Most recent activity"
        case .oldestActivity: "Oldest activity"
        case .nameAscending: "Name A–Z"
        case .nameDescending: "Name Z–A"
        case .priority: "Priority (urgent first)"
        }
    }
}

/// The Filter sheet. Only fields the data actually has.
struct PatientFilterOptions: Equatable {
    enum ReviewStatus: String, CaseIterable, Identifiable {
        case any, needsReview, upToDate
        var id: Self { self }
        var title: String {
            switch self {
            case .any: "Any"
            case .needsReview: "Needs review"
            case .upToDate: "Up to date"
            }
        }
    }

    enum Priority: String, CaseIterable, Identifiable {
        case any, urgent, normal
        var id: Self { self }
        var title: String {
            switch self {
            case .any: "Any"
            case .urgent: "Urgent"
            case .normal: "Not urgent"
            }
        }
    }

    var assignedToMe = false
    var reviewStatus: ReviewStatus = .any
    var priority: Priority = .any
    /// Latest exam date between these days (inclusive). Nil means any date.
    var examDateRange: ClosedRange<Date>?

    /// For the badge on the Filter button.
    var activeCount: Int {
        [assignedToMe, reviewStatus != .any, priority != .any, examDateRange != nil].filter { $0 }.count
    }
}

/// What the list needs to know about one patient, worked out from their records and the doctor's tasks.
struct PatientListItem: Identifiable, Hashable {
    let patient: Patient
    let latestStudy: Study?
    /// Newest study, report or consultation up to now.
    let lastActivity: Date?
    /// A task for this doctor that isn't completed, or a report not yet approved.
    let needsReview: Bool
    /// A not-completed task with priority urgent. Never inferred from dates or notifications.
    let isUrgent: Bool
    /// Text the search bar matches: name, hospital number and study names.
    let searchText: String

    var id: String { patient.id }
}

extension PatientsModel {
    /// One item per authorised patient. `tasks` and `sessions` come from `DoctorHomeModel`
    /// (already limited to authorised patients).
    func listItems(tasks: [DoctorTask], sessions: [MDTSession], now: Date = .now) -> [PatientListItem] {
        patients.map { patient in
            let studies = studies(for: patient.id)
            let reports = reports(for: patient.id)
            let patientSessions = sessions.filter { $0.involves(patientId: patient.id) }
            let openTasks = tasks.filter { $0.patientId == patient.id && $0.status != .completed }

            let activityDates = studies.map(\.date) + reports.map(\.createdAt)
                + patientSessions.map(\.startTime) + appointments(for: patient.id).map(\.date)
            let lastActivity = activityDates.filter { $0 <= now }.max()

            let searchText = ([patient.name, patient.hospitalNumber]
                + studies.flatMap { [$0.shortName, $0.description] })
                .joined(separator: " ")

            return PatientListItem(
                patient: patient,
                latestStudy: studies.first,
                lastActivity: lastActivity,
                needsReview: !openTasks.isEmpty || reports.contains { !$0.approvedForPatient },
                isUrgent: openTasks.contains(where: \.isUrgent),
                searchText: searchText)
        }
    }
}

extension Array where Element == PatientListItem {
    func matching(_ quickFilter: PatientQuickFilter, now: Date = .now) -> [PatientListItem] {
        switch quickFilter {
        case .recent:
            filter { item in
                item.lastActivity.map { now.timeIntervalSince($0) <= PatientQuickFilter.recentWindow } ?? false
            }
        case .needsReview: filter(\.needsReview)
        case .urgent: filter(\.isUrgent)
        case .all: self
        }
    }

    func matching(_ options: PatientFilterOptions, doctorId: String?, calendar: Calendar = .current) -> [PatientListItem] {
        filter { item in
            if options.assignedToMe, item.patient.assignedDoctorId == nil || item.patient.assignedDoctorId != doctorId {
                return false
            }
            switch options.reviewStatus {
            case .any: break
            case .needsReview: if !item.needsReview { return false }
            case .upToDate: if item.needsReview { return false }
            }
            switch options.priority {
            case .any: break
            case .urgent: if !item.isUrgent { return false }
            case .normal: if item.isUrgent { return false }
            }
            if let range = options.examDateRange {
                guard let date = item.latestStudy?.date else { return false }
                let start = calendar.startOfDay(for: range.lowerBound)
                let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: range.upperBound))
                    ?? range.upperBound
                if date < start || date >= end { return false }
            }
            return true
        }
    }

    /// Name, hospital number (full or partial) or study name. Case- and accent-insensitive.
    func matching(search query: String) -> [PatientListItem] {
        let words = query.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return self }
        return filter { item in
            words.allSatisfy { item.searchText.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    func sorted(by sort: PatientSort) -> [PatientListItem] {
        let byName: (PatientListItem, PatientListItem) -> Bool = {
            $0.patient.name.localizedStandardCompare($1.patient.name) == .orderedAscending
        }
        let newest: (PatientListItem, PatientListItem) -> Bool = {
            ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast)
        }
        switch sort {
        case .recentActivity: return sorted(by: newest)
        case .oldestActivity:
            return sorted { ($0.lastActivity ?? .distantFuture) < ($1.lastActivity ?? .distantFuture) }
        case .nameAscending: return sorted(by: byName)
        case .nameDescending: return sorted { byName($1, $0) }
        case .priority:
            return sorted { lhs, rhs in
                if lhs.isUrgent != rhs.isUrgent { return lhs.isUrgent }
                if lhs.needsReview != rhs.needsReview { return lhs.needsReview }
                return newest(lhs, rhs)
            }
        }
    }
}
