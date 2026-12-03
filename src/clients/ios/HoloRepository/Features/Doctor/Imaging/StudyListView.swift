//
//  StudyListView.swift
//
//
//  Created by Ng Xin Ning on 19/11/2026.
//

import SwiftUI

/// Screens pushed inside the Scans (Imaging) tab.
enum ImagingRoute: Hashable {
    case viewer(studyId: String)
    /// Scans processed by the HoloRepository server.
    case serverScans
    /// One server record in the 3D viewer.
    case serverScan(APIRecord)
}

/// The doctor's CT scans (authorised patients only): count, search, quick filters, Filter sheet, Sort menu and
/// compact cards. Every scan opens in the existing 3D viewer.
struct StudyListView: View {
    @Binding private var path: [ImagingRoute]
    /// Loaded by the owner before this tab first appears.
    private let model: PatientsModel
    /// Tasks, for "Review priority" sorting.
    private let home: DoctorHomeModel

    @State private var searchText: String
    @State private var quickFilter: ScanQuickFilter
    @State private var sort: ScanSort = .newest
    @State private var options: ScanFilterOptions
    @State private var isShowingFilters = false

    init(path: Binding<[ImagingRoute]>, model: PatientsModel, home: DoctorHomeModel, searchText: String = "",
         quickFilter: ScanQuickFilter = .recent, options: ScanFilterOptions = ScanFilterOptions()) {
        _path = path
        self.model = model
        self.home = home
        _searchText = State(initialValue: searchText)
        _quickFilter = State(initialValue: quickFilter)
        _options = State(initialValue: options)
    }

    var body: some View {
        NavigationStack(path: $path) {
            let allItems = model.scanItems(tasks: home.tasks)
            let visible = allItems
                .matching(quickFilter)
                .matching(options)
                .matching(search: searchText.trimmingCharacters(in: .whitespaces))
                .sorted(by: sort)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    ListCountHeader(title: "Scans", count: allItems.count, noun: "scan")
                    NavigationLink(value: ImagingRoute.serverScans) {
                        ServerScansCard()
                    }
                    .buttonStyle(.plain)
                    ListSearchField(text: $searchText, prompt: "Search patient, scan type or scan ID",
                                    accessibilityLabel: "Search scans")
                    FilterChipBar(options: ScanQuickFilter.allCases, selection: $quickFilter, title: \.title) { filter in
                        let count = allItems.matching(filter).count
                        return "\(count) \(count == 1 ? "scan" : "scans")"
                    }
                    FilterSortBar(activeFilterCount: options.activeCount, onFilter: { isShowingFilters = true },
                                  sort: $sort, sortOptions: ScanSort.allCases, sortTitle: \.title)

                    if visible.isEmpty {
                        emptyState(hasScans: !allItems.isEmpty)
                    } else {
                        LazyVStack(spacing: Theme.Spacing.m) {
                            ForEach(visible) { item in
                                NavigationLink(value: ImagingRoute.viewer(studyId: item.study.id)) {
                                    ScanCard(item: item, studyModel: model.studyModel(for: item.study.id))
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
                ScanFilterSheet(options: options, bodyRegions: model.bodyRegions) { options = $0 }
                    .presentationDetents([.medium, .large])
            }
            .navigationDestination(for: ImagingRoute.self) { route in
                switch route {
                case .viewer(let studyId):
                    StudyViewerView(studyId: studyId, records: model)
                case .serverScans:
                    ServerScansView()
                case .serverScan(let record):
                    ServerScanViewerView(record: record)
                }
            }
        }
    }

    @ViewBuilder
    private func emptyState(hasScans: Bool) -> some View {
        if !hasScans {
            ContentUnavailableView {
                Label("No scans", systemImage: "cube")
            } description: {
                Text("CT scans for your patients will appear here.")
            }
        } else if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            ContentUnavailableView {
                Label("No matching scans", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("No scans match \"\(quickFilter.title)\"\(options.activeCount > 0 ? " and your filters" : "").")
            } actions: {
                Button("Show all scans") {
                    quickFilter = .all
                    options = ScanFilterOptions()
                }
            }
        }
    }
}

// MARK: - Cards

/// Opens the scans processed by the HoloRepository server.
private struct ServerScansCard: View {
    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "server.rack")
                .font(.title3)
                .foregroundStyle(Theme.doctorAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("Scans from the server")
                    .font(.headline)
                Text("3D models made by the HoloRepository server")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Thumbnail on the left; study name, patient and ID, date, review and report status, "Open scan" on the right.
private struct ScanCard: View {
    let item: ScanListItem
    let studyModel: StudyModel?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.s))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Spacing.m))
        layout {
            ScanThumbnail(studyModel: studyModel, size: 64)

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(item.study.description)
                    .font(.headline)
                Text("\(item.patient.name) · ID \(item.patient.hospitalNumber)")
                    .font(.subheadline)
                    .monospacedDigit()
                Text(item.study.date, format: .dateTime.day().month(.wide).year())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                statusLine(item.study.modality.displayName + " ·") { reviewBadge }
                    .padding(.top, Theme.Spacing.xs)
                statusLine("Report:") { reportBadge }

                HStack(spacing: Theme.Spacing.xs) {
                    Spacer(minLength: 0)
                    Text("Open scan")
                    Image(systemName: "arrow.right")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.doctorAccent)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cardStyle()
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens the scan in the 3D viewer.")
        .accessibilityAddTraits(.isButton)
    }

    /// A short label and its badge, side by side when they fit, otherwise stacked.
    private func statusLine<Badge: View>(_ label: String, @ViewBuilder badge: () -> Badge) -> some View {
        let badge = badge()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Spacing.s) {
                Text(label).font(.subheadline).foregroundStyle(.secondary)
                badge
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(label).font(.subheadline).foregroundStyle(.secondary)
                badge
            }
        }
    }

    @ViewBuilder
    private var reviewBadge: some View {
        let title = item.study.reviewStatus.displayName
        switch item.study.reviewStatus {
        case .needsReview: StatusBadge(kind: .pending, text: title)
        case .inReview: ColouredBadge(text: title, colour: Theme.doctorAccent)
        case .reviewed: StatusBadge(kind: .approved, text: title)
        }
    }

    @ViewBuilder
    private var reportBadge: some View {
        let title = item.reportStatus.title
        switch item.reportStatus {
        case .noReport: ColouredBadge(text: title, colour: .secondary)
        case .aiGenerated, .requiresReview: StatusBadge(kind: .pending, text: title)
        case .approved: StatusBadge(kind: .approved, text: title)
        }
    }

    /// e.g. "CT abdomen with contrast, Alex Patel, 10 November, reviewed, report requires review".
    private var accessibilityText: String {
        [item.study.description,
         item.patient.name,
         "ID \(item.patient.hospitalNumber)",
         item.study.date.formatted(.dateTime.day().month(.wide)),
         item.study.reviewStatus.displayName.lowercased(),
         "report \(item.reportStatus.title.lowercased())"].joined(separator: ", ")
    }
}

// MARK: - Previews

#Preview("Scan list") {
    @Previewable @State var path: [ImagingRoute] = []
    StudyListView(path: $path, model: .demo(), home: .demo(), quickFilter: .all)
        .tint(Theme.doctorAccent)
}

#Preview("Scan list, dark mode") {
    @Previewable @State var path: [ImagingRoute] = []
    StudyListView(path: $path, model: .demo(), home: .demo(), quickFilter: .all)
        .tint(Theme.doctorAccent)
        .preferredColorScheme(.dark)
}

#Preview("Empty search") {
    @Previewable @State var path: [ImagingRoute] = []
    StudyListView(path: $path, model: .demo(), home: .demo(), searchText: "Zed", quickFilter: .all)
        .tint(Theme.doctorAccent)
}

#Preview("No filter matches") {
    @Previewable @State var path: [ImagingRoute] = []
    // In-review scans are all chest scans, so abdomen + in review matches nothing.
    StudyListView(path: $path, model: .demo(), home: .demo(), quickFilter: .all,
                  options: ScanFilterOptions(bodyRegion: "abdomen", reviewStatus: .inReview))
        .tint(Theme.doctorAccent)
}

#Preview("No scans") {
    @Previewable @State var path: [ImagingRoute] = []
    // No authorised patients, so there is nothing to show.
    let model = PatientsModel()
    let _ = model.load(from: MockDataService(), doctorId: nil)
    StudyListView(path: $path, model: model, home: .empty())
        .tint(Theme.doctorAccent)
}

#Preview("Largest text") {
    @Previewable @State var path: [ImagingRoute] = []
    StudyListView(path: $path, model: .demo(), home: .demo())
        .tint(Theme.doctorAccent)
        .dynamicTypeSize(.accessibility5)
}
