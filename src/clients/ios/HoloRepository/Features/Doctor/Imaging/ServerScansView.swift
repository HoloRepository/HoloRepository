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

/// Loads the HoloRepository server's finished records (`GET /records`).
@Observable
final class ServerScansModel {
    enum State: Equatable {
        case idle, loading
        case loaded([APIRecord])
        case failed(String)
    }

    private(set) var state: State = .idle

    func load(from address: String) async {
        guard let url = HoloServerSettings.url(from: address) else {
            state = .failed(HoloServerError.invalidAddress.localizedDescription)
            return
        }
        if case .loaded = state {} else { state = .loading } // keep the list on screen while refreshing
        do {
            state = .loaded(try await HoloServerClient(baseURL: url).records())
        } catch {
            state = .failed(error.localizedDescription)
        }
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
/// refresh. Viewing only: scans are uploaded on the server's own page, not from the app.
struct ServerScansView: View {
    @Environment(AppState.self) private var appState
    @State private var model = ServerScansModel()
    @State private var query = ""
    @State private var isEditingAddress = false

    var body: some View {
        content
            .navigationTitle("Scans")
            .sheet(isPresented: $isEditingAddress) {
                ServerAddressSheet()
                    .presentationDetents([.medium, .large])
            }
            .task(id: appState.serverAddress) { await reload() }
    }

    private func reload() async {
        await model.load(from: appState.serverAddress)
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
            } footer: {
                Text("\(records.count) \(records.count == 1 ? "scan" : "scans") on \(appState.serverAddress), newest first.")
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

    @ViewBuilder
    private func row(_ record: APIRecord, isNewest: Bool) -> some View {
        let canOpen = record.colouredMesh != nil
        let label = VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(record.title)
                .font(.headline)
                .monospacedDigit()
            Text(rowDetail(record, isNewest: isNewest, canOpen: canOpen))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, Theme.Spacing.xs)

        if canOpen {
            NavigationLink(value: ImagingRoute.serverScan(record, server: appState.serverAddress)) { label }
                .accessibilityHint("Opens the scan in the viewer.")
        } else {
            label
                .accessibilityElement(children: .combine)
        }
    }

    private func rowDetail(_ record: APIRecord, isNewest: Bool, canOpen: Bool) -> String {
        var parts: [String] = []
        if isNewest { parts.append("Newest") }
        if record.name != nil { parts.append(record.shortID) }
        parts.append(canOpen ? "Ready to view" : "No 3D model")
        return parts.joined(separator: " · ")
    }
}

#Preview("Scans") {
    NavigationStack {
        ServerScansView()
    }
    .environment(AppState(role: .doctor))
    .tint(Theme.doctorAccent)
}
