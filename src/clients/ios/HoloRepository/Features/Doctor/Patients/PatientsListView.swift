//
//  PatientsListView.swift
//
//
//  Created by Ng Xin Ning on 19/11/2026.
//

import SwiftUI

/// Screens pushed inside the Patients tab.
enum PatientsRoute: Hashable {
    case record(patientId: String)
    case study(Study)
    case report(Report)
    case session(sessionId: String)
    case notes(patientId: String)
}

/// The doctor's patients (authorised only): count, search, quick filters, Filter sheet, Sort menu and cards.
struct PatientsListView: View {
    @Binding private var path: [PatientsRoute]
    /// Loaded by the owner before this tab first appears.
    private let model: PatientsModel
    /// Tasks and MDT sessions (for Needs review, Urgent, Recent and consultation history).
    private let home: DoctorHomeModel

    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var searchText: String
    @State private var quickFilter: PatientQuickFilter
    @State private var sort: PatientSort = .recentActivity
    @State private var options = PatientFilterOptions()
    @State private var isShowingFilters = false

    init(path: Binding<[PatientsRoute]>, model: PatientsModel, home: DoctorHomeModel,
         searchText: String = "", quickFilter: PatientQuickFilter = .recent) {
        _path = path
        self.model = model
        self.home = home
        _searchText = State(initialValue: searchText)
        _quickFilter = State(initialValue: quickFilter)
    }

    var body: some View {
        NavigationStack(path: $path) {
            let allItems = model.listItems(tasks: home.tasks, sessions: home.sessions)
            let visible = allItems
                .matching(quickFilter)
                .matching(options, doctorId: appState.currentUser?.id)
                .matching(search: searchText.trimmingCharacters(in: .whitespaces))
                .sorted(by: sort)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    header(count: allItems.count)
                    searchBar
                    FilterChipBar(options: PatientQuickFilter.allCases, selection: $quickFilter, title: \.title) { filter in
                        let count = allItems.matching(filter).count
                        return "\(count) \(count == 1 ? "patient" : "patients")"
                    }
                    filterAndSortRow

                    if visible.isEmpty {
                        emptyState(hasPatients: !allItems.isEmpty)
                    } else {
                        LazyVStack(spacing: Theme.Spacing.m) {
                            ForEach(visible) { item in
                                NavigationLink(value: PatientsRoute.record(patientId: item.id)) {
                                    PatientCard(item: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.bottom, Theme.Spacing.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $isShowingFilters) {
                PatientFilterSheet(options: options) { options = $0 }
                    .presentationDetents([.medium, .large])
            }
            .navigationDestination(for: PatientsRoute.self) { route in
                destination(for: route)
            }
        }
    }

    // MARK: Header, search, filter and sort

    private func header(count: Int) -> some View {
        (Text("Patients").font(.title2.weight(.semibold))
            + Text("  · \(count) \(count == 1 ? "patient" : "patients")")
                .font(.subheadline)
                .foregroundStyle(.secondary))
            .padding(.top, Theme.Spacing.s)
            .accessibilityLabel("Patients, \(count) \(count == 1 ? "patient" : "patients")")
            .accessibilityAddTraits(.isHeader)
    }

    private var searchBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search name, patient ID or scan", text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .accessibilityLabel("Search patients")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(minHeight: 44)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().stroke(Theme.cardBorder, lineWidth: 1))
    }

    private var filterAndSortRow: some View {
        HStack {
            Button {
                isShowingFilters = true
            } label: {
                HStack(spacing: Theme.Spacing.xs) {
                    Label("Filter", systemImage: "line.3.horizontal.decrease")
                    if options.activeCount > 0 {
                        Text(options.activeCount, format: .number)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.card)
                            .padding(.horizontal, Theme.Spacing.s - 2)
                            .padding(.vertical, 2)
                            .background(Theme.doctorAccent, in: Capsule())
                    }
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
            }
            .accessibilityLabel(options.activeCount > 0 ? "Filter, \(options.activeCount) active" : "Filter")

            Spacer(minLength: Theme.Spacing.m)

            Menu {
                Picker("Sort by", selection: $sort) {
                    ForEach(PatientSort.allCases) { sort in
                        Text(sort.title).tag(sort)
                    }
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .accessibilityLabel("Sort")
            .accessibilityValue(sort.title)
        }
    }

    // MARK: Empty states

    @ViewBuilder
    private func emptyState(hasPatients: Bool) -> some View {
        if !hasPatients {
            ContentUnavailableView {
                Label("No patients", systemImage: "person.2")
            } description: {
                Text("You aren't authorised to view any patients yet.")
            }
        } else if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            ContentUnavailableView {
                Label("No matching patients", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("No patients match \"\(quickFilter.title)\"\(options.activeCount > 0 ? " and your filters" : "").")
            } actions: {
                Button("Show all patients") {
                    quickFilter = .all
                    options = PatientFilterOptions()
                }
            }
        }
    }

    // MARK: Destinations

    @ViewBuilder
    private func destination(for route: PatientsRoute) -> some View {
        switch route {
        case .record(let patientId):
            PatientRecordView(patientId: patientId, model: model, home: home) { path.append($0) }
        case .study(let study):
            StudyViewerView(studyId: study.id, records: model)
        case .report(let report):
            // Looked up by id, so approvals made elsewhere show here too.
            ReportDetailView(reportId: report.id, records: model) { studyId in
                if let study = model.study(id: studyId) {
                    path.append(.study(study))
                }
            }
        case .session(let sessionId):
            MDTSessionDetailView(sessionId: sessionId, model: home, records: model) { route in
                if case .viewer(let studyId) = route, let study = model.study(id: studyId) {
                    path.append(.study(study))
                }
            }
        case .notes(let patientId):
            ClinicalNotesView(notes: model.notes(for: patientId))
        }
    }
}

// MARK: - Card

/// Left: name and ID, age and sex, latest study, last activity.
/// Right: the review label with "See details" under it. Stacks vertically at accessibility text sizes.
private struct PatientCard: View {
    let item: PatientListItem

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    identity
                    reviewLabel
                    details
                    seeDetails
                }
            } else {
                HStack(alignment: .top, spacing: Theme.Spacing.s) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        identity
                        details
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .trailing, spacing: Theme.Spacing.s) {
                        reviewLabel
                        Spacer(minLength: 0)
                        seeDetails
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .cardStyle()
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens the patient record.")
        .accessibilityAddTraits(.isButton)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text("\(item.patient.age()) years · \(item.patient.sex.displayName)")
            if let study = item.latestStudy {
                Label("\(study.shortName) · \(study.date.formatted(.dateTime.day().month(.abbreviated).year()))",
                      systemImage: "cube")
            } else {
                Label("No scans yet", systemImage: "cube")
                    .foregroundStyle(.secondary)
            }
            Label(lastActivityText, systemImage: "clock")
                .foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var seeDetails: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Text("See details")
            Image(systemName: "arrow.right")
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Theme.doctorAccent)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(item.patient.name)
                .font(.headline)
            Text("ID \(item.patient.hospitalNumber)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var reviewLabel: some View {
        if item.isUrgent {
            ColouredBadge(text: "Urgent", colour: Theme.danger)
        } else if item.needsReview {
            StatusBadge(kind: .pending, text: "Needs review")
        }
    }

    private var lastActivityText: String {
        guard let date = item.lastActivity else { return "No activity yet" }
        return "Last activity \(date.formatted(.relative(presentation: .named)))"
    }

    private var accessibilityText: String {
        var parts = [item.patient.name, "ID \(item.patient.hospitalNumber)"]
        if item.isUrgent { parts.append("urgent") } else if item.needsReview { parts.append("needs review") }
        parts.append("\(item.patient.age()) years, \(item.patient.sex.displayName)")
        if let study = item.latestStudy {
            parts.append("latest scan \(study.shortName), \(study.date.formatted(date: .long, time: .omitted))")
        } else {
            parts.append("no scans yet")
        }
        parts.append(lastActivityText)
        return parts.joined(separator: ", ")
    }
}

extension Study {
    /// e.g. "CT abdomen", "CT chest".
    var shortName: String {
        "\(modality.displayName) \(bodyPart.lowercased())"
    }
}

// MARK: - Previews

#Preview("List") {
    @Previewable @State var path: [PatientsRoute] = []
    PatientsListView(path: $path, model: .demo(), home: .demo(), quickFilter: .all)
        .environment(AppState(currentUser: MockDataService().doctorUser))
        .tint(Theme.doctorAccent)
}

#Preview("List, dark mode") {
    @Previewable @State var path: [PatientsRoute] = []
    PatientsListView(path: $path, model: .demo(), home: .demo(), quickFilter: .all)
        .environment(AppState(currentUser: MockDataService().doctorUser))
        .tint(Theme.doctorAccent)
        .preferredColorScheme(.dark)
}

#Preview("Empty search") {
    @Previewable @State var path: [PatientsRoute] = []
    PatientsListView(path: $path, model: .demo(), home: .demo(), searchText: "Zed", quickFilter: .all)
        .environment(AppState(currentUser: MockDataService().doctorUser))
        .tint(Theme.doctorAccent)
}

#Preview("Largest text") {
    @Previewable @State var path: [PatientsRoute] = []
    PatientsListView(path: $path, model: .demo(), home: .demo())
        .environment(AppState(currentUser: MockDataService().doctorUser))
        .tint(Theme.doctorAccent)
        .dynamicTypeSize(.accessibility5)
}
