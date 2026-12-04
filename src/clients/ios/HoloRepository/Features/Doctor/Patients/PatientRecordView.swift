//
//  PatientRecordView.swift
//
//
//  Created by Ng Xin Ning on 19/11/2026.
//

import SwiftUI

/// One patient's record, top to bottom: header, quick actions, clinical summary and latest note,
/// key conditions, previous procedures, latest scans, reports and consultation history.
/// Every section uses only this patient's data, and shows an empty state rather than invented data.
struct PatientRecordView: View {
    let patientId: String
    let model: PatientsModel
    let home: DoctorHomeModel
    /// Pushes a screen in the Patients tab's stack.
    let push: (PatientsRoute) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var isChoosingScan = false
    @State private var draftReport: Report?
    @State private var isAddingNote = false
    @State private var isSchedulingMeeting = false
    @State private var shownConsultation: ConsultationEntry?
    @State private var errorMessage: String?
    @State private var isSummaryExpanded = false
    @State private var expandedSections: Set<RecordSection> = []

    /// Rows shown per list section before "See all".
    private let previewLimit = 3

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        Group {
            if let patient = model.patient(id: patientId) {
                record(for: patient)
            } else if model.hasLoaded {
                // Not in the authorised list: never reveal anything about the record.
                ContentUnavailableView("Record not available", systemImage: "lock",
                                       description: Text("You aren't authorised to view this patient."))
            } else {
                ProgressView()
            }
        }
        .background(Theme.background)
        .navigationTitle("Patient record")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn't save", isPresented: Binding(get: { errorMessage != nil },
                                                      set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func record(for patient: Patient) -> some View {
        let studies = model.studies(for: patient.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                header(patient)
                quickActions(patient: patient, studies: studies)
                clinicalSummary(patient)
                keyConditions(patient)
                procedures(patient)
                latestScans(studies)
                reports(patient)
                consultationHistory(patient)
            }
            .padding(Theme.Spacing.m)
        }
        .confirmationDialog("Open which scan?", isPresented: $isChoosingScan, titleVisibility: .visible) {
            ForEach(studies) { study in
                Button("\(study.description), \(study.date.formatted(.dateTime.day().month(.abbreviated).year()))") {
                    push(.study(study))
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $draftReport) { report in
            ReportEditSheet(report: report, showsDraftNote: true) { findingTexts, patientSummary in
                do {
                    try model.editReport(id: report.id, findingTexts: findingTexts, patientSummary: patientSummary)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $isAddingNote) {
            AddNoteSheet(patientName: patient.name, author: authorName) { text in
                do {
                    try model.addNote(text, patientId: patient.id, author: authorName)
                    AccessibilityNotification.Announcement("Note saved").post()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $isSchedulingMeeting) {
            ScheduleMeetingSheet(patient: patient, study: studies.first, organiser: authorName) { session in
                do {
                    try home.schedule(session)
                    AccessibilityNotification.Announcement("Meeting scheduled").post()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .sheet(item: $shownConsultation) { entry in
            ConsultationDetailSheet(entry: entry)
                .presentationDetents([.medium, .large])
        }
    }

    private var authorName: String {
        appState.currentUser?.name ?? "Unknown clinician"
    }

    // MARK: 1. Header

    private func header(_ patient: Patient) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(patient.name)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("ID \(patient.hospitalNumber)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text("\(patient.age()) years · \(patient.sex.displayName)")
                .font(.subheadline)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    // MARK: 2. Quick actions

    private func quickActions(patient: Patient, studies: [Study]) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.s, alignment: .top),
                            count: isLargeText ? 1 : 4)
        return LazyVGrid(columns: columns, spacing: Theme.Spacing.m) {
            quickAction("Open scan", systemImage: "cube", hint: "Opens the latest scan in the 3D viewer.",
                        isEnabled: !studies.isEmpty) {
                if studies.count > 1 {
                    isChoosingScan = true
                } else if let study = studies.first {
                    push(.study(study))
                }
            }
            quickAction("Generate report", systemImage: "doc.badge.plus",
                        hint: "Creates an empty draft report for the latest scan.", isEnabled: !studies.isEmpty) {
                guard let study = studies.first else { return }
                do {
                    draftReport = try model.createDraftReport(studyId: study.id)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            quickAction("Add note", systemImage: "square.and.pencil", hint: "Writes a clinical note.") {
                isAddingNote = true
            }
            quickAction("Schedule meeting", systemImage: "calendar.badge.plus",
                        hint: "Schedules a meeting about this patient.") {
                isSchedulingMeeting = true
            }
        }
    }

    /// Icon above a short label, no card. A row of icon and label at accessibility sizes.
    private func quickAction(_ title: String, systemImage: String, hint: String, isEnabled: Bool = true,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let icon = Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(isEnabled ? Theme.doctorAccent : Color.secondary)
                .frame(minWidth: 44, minHeight: 44)
            let label = Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isEnabled ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isLargeText {
                HStack(spacing: Theme.Spacing.m) {
                    icon
                    label
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            } else {
                VStack(spacing: Theme.Spacing.xs) {
                    icon
                    label.multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(title)
        .accessibilityHint(isEnabled ? hint : "No scans yet.")
    }

    // MARK: 3. Clinical summary and latest note

    private func clinicalSummary(_ patient: Patient) -> some View {
        let notes = model.notes(for: patient.id)
        return section("Clinical summary") {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                if let summary = patient.clinicalSummary, !summary.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text(summary)
                            .font(.body)
                            .lineLimit(isSummaryExpanded ? nil : 4)
                            .fixedSize(horizontal: false, vertical: true)
                        if summary.count > 200 {
                            Button(isSummaryExpanded ? "Show less" : "Show more") {
                                withAnimation { isSummaryExpanded.toggle() }
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                        }
                    }
                } else {
                    EmptyText("No clinical summary recorded.")
                }

                Divider()

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Latest note")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let note = notes.first {
                        Text(note.text)
                            .font(.body)
                            .lineLimit(3)
                        Text("\(note.author) · \(note.createdAt.formatted(.dateTime.day().month(.abbreviated).year().hour().minute()))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button {
                            push(.notes(patientId: patient.id))
                        } label: {
                            seeAllLabel("See all notes", count: notes.count)
                        }
                        .accessibilityLabel("See all notes, \(notes.count)")
                    } else {
                        EmptyText("No clinician notes yet. Use Add note to write one.")
                    }
                }
            }
            .cardStyle()
        }
    }

    // MARK: 4. Key conditions

    private func keyConditions(_ patient: Patient) -> some View {
        section("Key conditions") {
            Group {
                if patient.conditions.isEmpty {
                    EmptyText("No recorded conditions.")
                } else {
                    TagLayout(spacing: Theme.Spacing.s) {
                        ForEach(patient.conditions, id: \.self) { condition in
                            Text(condition)
                                .font(.subheadline)
                                .padding(.horizontal, Theme.Spacing.s + Theme.Spacing.xs)
                                .padding(.vertical, Theme.Spacing.xs + 2)
                                .background(Theme.doctorAccent.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: Theme.Radius.button))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .cardStyle()
        }
    }

    // MARK: 5. Previous procedures

    private func procedures(_ patient: Patient) -> some View {
        let procedures = patient.previousProcedures
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return listSection("Previous procedures", .procedures, items: procedures, id: \.self,
                           empty: "No previous procedures recorded.") { procedure in
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(procedure.name)
                    .font(.body)
                let detail = [procedure.date?.formatted(.dateTime.day().month(.abbreviated).year()),
                              procedure.department].compactMap { $0 }.joined(separator: " · ")
                if !detail.isEmpty {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: 6. Latest scans

    private func latestScans(_ studies: [Study]) -> some View {
        listSection("Latest scans", .scans, items: studies, id: \.id, empty: "No scans yet.") { study in
            Button {
                push(.study(study))
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    ScanThumbnail(studyModel: model.studyModel(for: study.id), size: 56)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text(study.description)
                            .font(.body.weight(.semibold))
                        Text(study.date, format: .dateTime.day().month(.abbreviated).year())
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        reportStatus(for: study)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    chevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(study.description), \(study.date.formatted(date: .long, time: .omitted)), \(reportStatusText(for: study))")
            .accessibilityHint("Opens the 3D viewer.")
            .accessibilityAddTraits(.isButton)
        }
    }

    private func reportStatusText(for study: Study) -> String {
        let reports = model.reports(for: study.patientId).filter { $0.studyId == study.id }
        if reports.contains(where: \.approvedForPatient) { return "Report approved" }
        if !reports.isEmpty { return "Report awaiting review" }
        return "No report yet"
    }

    @ViewBuilder
    private func reportStatus(for study: Study) -> some View {
        let text = reportStatusText(for: study)
        switch text {
        case "Report approved": StatusBadge(kind: .approved, text: text)
        case "Report awaiting review": StatusBadge(kind: .pending, text: text)
        default: ColouredBadge(text: text, colour: .secondary)
        }
    }

    // MARK: 7. Reports

    private func reports(_ patient: Patient) -> some View {
        listSection("Reports", .reports, items: model.reports(for: patient.id), id: \.id,
                    empty: "No reports yet.") { report in
            Button {
                push(.report(report))
            } label: {
                HStack(spacing: Theme.Spacing.s) {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text(report.title)
                            .font(.body.weight(.semibold))
                        let scan = model.study(id: report.studyId)?.shortName
                        Text([report.createdAt.formatted(.dateTime.day().month(.abbreviated).year()), scan]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if report.approvedForPatient {
                            StatusBadge(kind: .approved, text: "Approved")
                        } else {
                            StatusBadge(state: report.verificationState)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    chevron
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(report.title), \(report.createdAt.formatted(date: .long, time: .omitted)), \(report.approvedForPatient ? "approved" : report.verificationState.displayName)")
            .accessibilityAddTraits(.isButton)
        }
    }

    // MARK: 8. Consultation history

    private func consultationHistory(_ patient: Patient) -> some View {
        let entries = (home.sessions(for: patient.id).map(ConsultationEntry.session)
            + model.appointments(for: patient.id).map(ConsultationEntry.appointment))
            .sorted { $0.date > $1.date }
        return listSection("Consultation history", .consultations, items: entries, id: \.id,
                           empty: "No consultations yet.", seeAllTitle: "View all") { entry in
            Button {
                if case .session(let session) = entry, session.effectiveKind == .mdt {
                    push(.session(sessionId: session.id))
                } else {
                    shownConsultation = entry
                }
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    MeetingDateBlock(date: entry.date)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text(entry.typeText)
                            .font(.body.weight(.semibold))
                        Text(entry.whoText)
                            .font(.subheadline)
                        if let reason = entry.reason {
                            Text(reason)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    chevron
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.accessibilityText)
            .accessibilityAddTraits(.isButton)
        }
    }

    // MARK: Section helpers

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    /// A card of rows showing the first 3, with "See all (n)" / "Show fewer" when there are more.
    private func listSection<Item, ID: Hashable, Row: View>(
        _ title: String, _ key: RecordSection, items: [Item], id: KeyPath<Item, ID>, empty: String,
        seeAllTitle: String = "See all", @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        let isExpanded = expandedSections.contains(key)
        let shown = isExpanded ? items : Array(items.prefix(previewLimit))
        return section(title) {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                if items.isEmpty {
                    EmptyText(empty)
                }
                ForEach(Array(shown.enumerated()), id: \.offset) { index, item in
                    if index > 0 { Divider() }
                    row(item)
                }
                if items.count > previewLimit {
                    Button {
                        withAnimation {
                            if isExpanded { expandedSections.remove(key) } else { expandedSections.insert(key) }
                        }
                    } label: {
                        if isExpanded {
                            Text("Show fewer")
                                .font(.subheadline.weight(.semibold))
                                .frame(minHeight: 44)
                        } else {
                            seeAllLabel(seeAllTitle, count: items.count)
                        }
                    }
                    .accessibilityLabel(isExpanded ? "Show fewer \(title.lowercased())"
                                                   : "\(seeAllTitle) \(items.count) \(title.lowercased())")
                }
            }
            .cardStyle()
        }
    }

    private func seeAllLabel(_ title: String, count: Int) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Text("\(title) (\(count))")
            Image(systemName: "arrow.right")
        }
        .font(.subheadline.weight(.semibold))
        .frame(minHeight: 44)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.subheadline)
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// Sections that can expand from 3 rows to all.
private enum RecordSection: Hashable {
    case procedures, scans, reports, consultations
}

/// Quiet text shown when a section has no items. Not an error.
private struct EmptyText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

/// Tags laid out left to right, wrapping onto new lines. Each tag keeps its full text.
private struct TagLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for (index, size) in zip(row.indices, row.sizes) {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(for subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            // A tag wider than the row wraps its text instead of being cut off.
            var size = subviews[index].sizeThatFits(.unspecified)
            if size.width > width {
                size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
            current.sizes.append(size)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Consultation entries

/// One line of consultation history: an MDT or other meeting, or a clinic appointment.
enum ConsultationEntry: Identifiable, Hashable {
    case session(MDTSession)
    case appointment(Appointment)

    var id: String {
        switch self {
        case .session(let session): session.id
        case .appointment(let appointment): appointment.id
        }
    }

    var date: Date {
        switch self {
        case .session(let session): session.startTime
        case .appointment(let appointment): appointment.date
        }
    }

    /// e.g. "MDT · Urology", "Follow-up", "Clinic · Respiratory".
    var typeText: String {
        switch self {
        case .session(let session):
            [session.effectiveKind.displayName, session.specialty].compactMap { $0 }.joined(separator: " · ")
        case .appointment(let appointment):
            "Clinic · \(appointment.department)"
        }
    }

    /// The clinician for appointments; for meetings, who takes part (only what's recorded).
    var whoText: String {
        switch self {
        case .session(let session):
            if let people = session.participants, people.count == 1 { return people[0] }
            return "\(session.participantCount) participants"
        case .appointment(let appointment):
            return appointment.clinicianName
        }
    }

    /// Short reason, if recorded.
    var reason: String? {
        switch self {
        case .session(let session): session.caseName
        case .appointment: nil
        }
    }

    var accessibilityText: String {
        let when = date.formatted(.dateTime.day().month(.wide).year().hour().minute())
        return [typeText, when, whoText, reason].compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: - Previews

#Preview("Record") {
    NavigationStack {
        PatientRecordView(patientId: "p-001", model: .demo(), home: .demo()) { _ in }
    }
    .environment(AppState(currentUser: MockDataService().doctorUser))
    .tint(Theme.doctorAccent)
}

#Preview("Record, several scans and procedures") {
    NavigationStack {
        PatientRecordView(patientId: "p-006", model: .demo(), home: .demo()) { _ in }
    }
    .environment(AppState(currentUser: MockDataService().doctorUser))
    .tint(Theme.doctorAccent)
    .preferredColorScheme(.dark)
}

#Preview("Record, no conditions or notes") {
    NavigationStack {
        PatientRecordView(patientId: "p-008", model: .demo(), home: .demo()) { _ in }
    }
    .environment(AppState(currentUser: MockDataService().doctorUser))
    .tint(Theme.doctorAccent)
}

#Preview("Record, largest text") {
    NavigationStack {
        PatientRecordView(patientId: "p-005", model: .demo(), home: .demo()) { _ in }
    }
    .environment(AppState(currentUser: MockDataService().doctorUser))
    .tint(Theme.doctorAccent)
    .dynamicTypeSize(.accessibility5)
}
