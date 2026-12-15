//
//  ServerScansView.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import SwiftUI

/// Places the doctor's Scans tab can push to.
enum ImagingRoute: Hashable {
    /// One server record in the viewer, with the server it's on (a scan opened by QR code or link can be on another
    /// server than the one in Settings).
    case serverScan(APIRecord, server: String)
}

extension View {
    /// Destinations for `ImagingRoute` links inside a NavigationStack.
    func imagingDestinations() -> some View {
        navigationDestination(for: ImagingRoute.self) { route in
            switch route {
            case .serverScan(let record, let server):
                ServerScanViewerView(record: record, serverAddress: server)
            }
        }
    }
}

/// Loads the HoloRepository server's finished records (`GET /records`), renames and deletes them, and keeps checking
/// that the server answers.
@Observable
final class ServerScansModel {
    enum State: Equatable {
        case idle, loading
        case loaded([APIRecord])
        case failed(String)
    }

    /// Whether the server answered the last check: the dot at the top of the list.
    enum Status: Equatable {
        case checking
        case reachable
        case unreachable(String)
    }

    /// How often the server is checked while the Scans tab is showing.
    static let checkInterval: Duration = .seconds(30)

    private(set) var state: State = .idle
    private(set) var status: Status = .checking

    func load(from address: String) async {
        guard let url = HoloServerSettings.url(from: address) else {
            state = .failed(HoloServerError.invalidAddress.localizedDescription)
            status = .unreachable(HoloServerError.invalidAddress.localizedDescription)
            return
        }
        if case .loaded = state {} else { state = .loading } // keep the list on screen while refreshing
        do {
            state = .loaded(try await HoloServerClient(baseURL: url).records())
            status = .reachable
        } catch is CancellationError {
            return
        } catch {
            state = .failed(error.localizedDescription)
            status = .unreachable(error.localizedDescription)
        }
    }

    /// Checks the server again (every `checkInterval` while the list shows). A list on screen is updated, and kept
    /// if the server doesn't answer: only the dot changes.
    func check(_ address: String) async {
        guard let url = HoloServerSettings.url(from: address) else {
            status = .unreachable(HoloServerError.invalidAddress.localizedDescription)
            return
        }
        do {
            let records = try await HoloServerClient(baseURL: url).records()
            status = .reachable
            if case .loaded = state { state = .loaded(records) }
        } catch is CancellationError {
            return
        } catch {
            status = .unreachable(error.localizedDescription)
        }
    }

    /// `PATCH /records/{id}`. The list shows the new name at once. A scan the server no longer has leaves the list.
    func rename(_ record: APIRecord, to text: String, on address: String) async throws {
        guard let name = APIRecord.validName(text) else { throw HoloServerError.invalidName }
        guard let url = HoloServerSettings.url(from: address) else { throw HoloServerError.invalidAddress }
        do {
            try await HoloServerClient(baseURL: url).rename(id: record.id, to: name)
            update { records in
                if let index = records.firstIndex(where: { $0.id == record.id }) { records[index].name = name }
            }
        } catch HoloServerError.scanDeleted {
            removeFromList(record)
            throw HoloServerError.scanDeleted
        }
    }

    /// `DELETE /records/{id}`, then removes the scan from the list and its files, pins and measurements from this
    /// phone. A scan the server had already deleted is treated the same.
    func delete(_ record: APIRecord, on address: String) async throws {
        guard let url = HoloServerSettings.url(from: address) else { throw HoloServerError.invalidAddress }
        let client = HoloServerClient(baseURL: url)
        do {
            try await client.delete(id: record.id)
        } catch HoloServerError.scanDeleted {
            // Already gone: tidy up as if it had been deleted here.
        }
        removeFromList(record)
        ServerFileCache.removeFiles(forRecord: record.id, server: client.cacheKey)
        ScanAnnotationsStore.removeAll(forRecord: record.id)
    }

    private func removeFromList(_ record: APIRecord) {
        update { $0.removeAll { $0.id == record.id } }
    }

    private func update(_ change: (inout [APIRecord]) -> Void) {
        guard case .loaded(var records) = state else { return }
        change(&records)
        state = .loaded(records)
    }

    /// Records whose name or id contains every word of `query`; all of them for an empty query.
    static func filter(_ records: [APIRecord], by query: String) -> [APIRecord] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return records }
        return records.filter { record in
            let text = "\(record.name ?? "") \(record.id)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }
}

/// The doctor's Scans tab: records processed by the HoloRepository server, newest first, with search and pull to
/// refresh. Each scan can be renamed or deleted on the server (swipe or touch and hold). A dot at the top shows
/// whether the server answers. Scans are uploaded on the server's own page or from the desktop apps, not from here.
struct ServerScansView: View {
    @Environment(AppState.self) private var appState
    @State private var model = ServerScansModel()
    @State private var query = ""
    @State private var isEditingAddress = false
    @State private var renaming: APIRecord?
    @State private var newName = ""
    @State private var deleting: APIRecord?
    /// Scans being renamed or deleted, shown with a spinner.
    @State private var busyIDs: Set<String> = []
    @State private var failure: Failure?

    /// A rename or delete the server refused.
    private struct Failure: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    var body: some View {
        content
            .navigationTitle("Scans")
            .sheet(isPresented: $isEditingAddress) {
                ServerAddressSheet()
                    .presentationDetents([.medium, .large])
            }
            .alert("Rename scan", isPresented: isPresent($renaming), presenting: renaming) { record in
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { rename(record) }
                    .disabled(APIRecord.validName(newName) == nil || newName == record.name)
            } message: { _ in
                Text("Everyone using this server sees the new name. Up to \(APIRecord.maxNameLength) characters.")
            }
            .confirmationDialog(deleting.map { "Delete \u{201C}\($0.title)\u{201D} from the server?" } ?? "",
                                isPresented: isPresent($deleting), titleVisibility: .visible,
                                presenting: deleting) { record in
                Button("Delete from Server", role: .destructive) { delete(record) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This deletes the scan and its results for everyone using the server. This can't be undone.")
            }
            .alert(failure?.title ?? "", isPresented: isPresent($failure), presenting: failure) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(failure.message)
            }
            // Loads when the tab appears (and again after the viewer closes), then checks the server every 30 s
            // while it shows.
            .task(id: appState.serverAddress) {
                await reload()
                while !Task.isCancelled {
                    try? await Task.sleep(for: ServerScansModel.checkInterval)
                    if Task.isCancelled { break }
                    await model.check(appState.serverAddress)
                }
            }
    }

    private func reload() async {
        await model.load(from: appState.serverAddress)
        #if DEBUG
        runDemoActions()
        #endif
    }

    #if DEBUG
    /// Debug builds: -demoRename <name> renames the newest scan (as the Rename button does); -demoDelete YES asks to
    /// delete it. Each runs once per launch.
    private func runDemoActions() {
        guard case .loaded(let records) = model.state, let newest = records.first else { return }
        let defaults = UserDefaults.standard
        if let name = defaults.string(forKey: "demoRename"), !Self.didRunDemo {
            Self.didRunDemo = true
            newName = name
            rename(newest)
        } else if defaults.bool(forKey: "demoDelete"), !Self.didRunDemo {
            Self.didRunDemo = true
            deleting = newest
        }
    }

    private static var didRunDemo = false
    #endif

    private func isPresent<Item>(_ item: Binding<Item?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle, .loading:
            ProgressView("Checking the server…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Can't reach the server", systemImage: "wifi.exclamationmark")
            } description: {
                Text("\(message)\n\nServer: \(appState.serverAddress)")
            } actions: {
                Button("Try again") { Task { await reload() } }
                    .buttonStyle(.borderedProminent)
                Button("Change server address") { isEditingAddress = true }
            }
        case .loaded(let records) where records.isEmpty:
            ScrollView {
                serverStatus
                    .padding(.horizontal, Theme.Spacing.m)
                ContentUnavailableView {
                    Label("No scans on the server yet", systemImage: "tray")
                } description: {
                    Text("Upload a CT on the server's own page (\(appState.serverAddress)). When it has finished, pull down to refresh.")
                } actions: {
                    Button("Refresh") { Task { await reload() } }
                }
            }
            .refreshable { await reload() }
        case .loaded(let records):
            list(records)
        }
    }

    private func list(_ records: [APIRecord]) -> some View {
        let shown = ServerScansModel.filter(records, by: query)
        return List {
            Section {
                ForEach(shown) { record in
                    row(record, isNewest: record.id == records.first?.id)
                }
            } header: {
                serverStatus
                    .textCase(nil)
            } footer: {
                Text("\(records.count) \(records.count == 1 ? "scan" : "scans"), newest first. Swipe left on a scan to rename or delete it.")
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if shown.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "Search name or scan ID")
        .refreshable { await reload() }
    }

    // MARK: Server status

    /// A dot with the server's address: green when it answers, orange when it doesn't, grey while checking. Tap it
    /// to change the address.
    private var serverStatus: some View {
        let (colour, text): (Color, String) = switch model.status {
        case .checking: (.secondary, "Checking…")
        case .reachable: (Theme.approved, "Connected")
        case .unreachable: (Theme.pending, "Can't reach the server")
        }
        return Button {
            isEditingAddress = true
        } label: {
            HStack(spacing: Theme.Spacing.s) {
                Circle()
                    .fill(colour)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(text)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(appState.serverAddress)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Server \(appState.serverAddress): \(text)")
        .accessibilityHint("Opens the server address. The server is checked every 30 seconds.")
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ record: APIRecord, isNewest: Bool) -> some View {
        let canOpen = record.texturedMesh != nil
        let isBusy = busyIDs.contains(record.id)
        let label = HStack {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(record.title)
                    .font(.headline)
                    .monospacedDigit()
                Text(rowDetail(record, isNewest: isNewest, canOpen: canOpen))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if isBusy {
                Spacer()
                ProgressView()
                    .accessibilityLabel("Updating on the server")
            }
        }
        .padding(.vertical, Theme.Spacing.xs)

        Group {
            if canOpen && !isBusy {
                NavigationLink(value: ImagingRoute.serverScan(record, server: appState.serverAddress)) { label }
                    .accessibilityHint("Opens the scan in the viewer.")
            } else {
                label
                    .accessibilityElement(children: .combine)
            }
        }
        .swipeActions(edge: .trailing) {
            if !isBusy {
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = record }
                Button("Rename", systemImage: "pencil") { startRenaming(record) }
            }
        }
        .contextMenu {
            if !isBusy {
                Button("Rename…", systemImage: "pencil") { startRenaming(record) }
                Button("Delete from Server…", systemImage: "trash", role: .destructive) { deleting = record }
            }
        }
        .accessibilityActions {
            if !isBusy {
                Button("Rename") { startRenaming(record) }
                Button("Delete from server") { deleting = record }
            }
        }
    }

    private func rowDetail(_ record: APIRecord, isNewest: Bool, canOpen: Bool) -> String {
        var parts: [String] = []
        if isNewest { parts.append("Newest") }
        if record.name != nil { parts.append(record.shortID) }
        parts.append(canOpen ? "Ready to view" : "No 3D model")
        return parts.joined(separator: " · ")
    }

    // MARK: Rename and delete

    private func startRenaming(_ record: APIRecord) {
        newName = record.name ?? ""
        renaming = record
    }

    private func rename(_ record: APIRecord) {
        let text = newName
        let address = appState.serverAddress
        busyIDs.insert(record.id)
        Task {
            defer { busyIDs.remove(record.id) }
            do {
                try await model.rename(record, to: text, on: address)
            } catch {
                failure = Failure(title: "Can't rename this scan", message: error.localizedDescription)
            }
        }
    }

    private func delete(_ record: APIRecord) {
        let address = appState.serverAddress
        busyIDs.insert(record.id)
        Task {
            defer { busyIDs.remove(record.id) }
            do {
                try await model.delete(record, on: address)
                AccessibilityNotification.Announcement("\(record.title) deleted").post()
            } catch {
                failure = Failure(title: "Can't delete this scan", message: error.localizedDescription)
            }
        }
    }
}

#Preview("Scans") {
    NavigationStack {
        ServerScansView()
    }
    .environment(AppState(role: .doctor))
    .tint(Theme.doctorAccent)
}
