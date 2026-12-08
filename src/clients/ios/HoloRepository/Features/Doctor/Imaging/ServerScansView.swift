//
//  ServerScansView.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import SwiftUI

/// Places the doctor's Scans tab can push to.
enum ImagingRoute: Hashable {
    /// One server record in the 3D viewer.
    case serverScan(APIRecord)
}

extension View {
    /// Destinations for `ImagingRoute` links inside a NavigationStack.
    func imagingDestinations() -> some View {
        navigationDestination(for: ImagingRoute.self) { route in
            switch route {
            case .serverScan(let record):
                ServerScanViewerView(record: record)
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
    private(set) var address = HoloServerSettings.address

    func load() async {
        address = HoloServerSettings.address
        guard let client = HoloServerSettings.client else {
            state = .failed(HoloServerError.invalidAddress.localizedDescription)
            return
        }
        if case .loaded = state {} else { state = .loading } // keep the list on screen while refreshing
        do {
            state = .loaded(try await client.records())
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

/// Scans processed by the HoloRepository server, newest first. Each opens split into organs.
/// Viewing only: scans are uploaded on the server's own page, not from the app.
struct ServerScansView: View {
    @State private var model = ServerScansModel()
    @State private var isShowingAddress = false

    var body: some View {
        content
            .navigationTitle("Scans from the server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingAddress = true
                    } label: {
                        Label("Server address", systemImage: "server.rack")
                    }
                }
            }
            .sheet(isPresented: $isShowingAddress) {
                ServerAddressSheet {
                    Task { await model.load() }
                }
                .presentationDetents([.medium, .large])
            }
            .task {
                if model.state == .idle { await model.load() }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle, .loading:
            ProgressView("Checking the server…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Can't load server scans", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await model.load() } }
                    .buttonStyle(.borderedProminent)
                Button("Change server address") { isShowingAddress = true }
            }
        case .loaded(let records) where records.isEmpty:
            ContentUnavailableView {
                Label("No scans on the server yet", systemImage: "tray")
            } description: {
                Text("Upload a CT on the server's own page (\(model.address)). When it has finished, pull down to refresh.")
            } actions: {
                Button("Refresh") { Task { await model.load() } }
            }
            .refreshable { await model.load() }
        case .loaded(let records):
            List {
                Section {
                    ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                        row(record, isNewest: index == 0)
                    }
                } footer: {
                    Text("Finished scans on \(model.address), newest first. Each opens in the 3D viewer, split into organs.")
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await model.load() }
        }
    }

    @ViewBuilder
    private func row(_ record: APIRecord, isNewest: Bool) -> some View {
        let label = VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text("Scan \(record.shortID)")
                .font(.headline)
                .monospacedDigit()
            Text(record.colouredMesh == nil ? "No 3D model" : (isNewest ? "Newest · 3D model ready" : "3D model ready"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, Theme.Spacing.xs)

        if record.colouredMesh != nil {
            NavigationLink(value: ImagingRoute.serverScan(record)) { label }
                .accessibilityHint("Opens the scan in the 3D viewer.")
        } else {
            label
                .accessibilityLabel("Scan \(record.shortID), no 3D model")
        }
    }
}

/// Edits the server address. The default suits the iOS Simulator; a phone needs the computer's network address.
struct ServerAddressSheet: View {
    let onSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var address = HoloServerSettings.address

    private var isValid: Bool { HoloServerSettings.url(from: address) != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server address", text: $address, prompt: Text(HoloServerSettings.defaultAddress))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .monospaced()
                } header: {
                    Text("HoloRepository server")
                } footer: {
                    Text("In the Simulator, with the server on the same Mac, use \(HoloServerSettings.defaultAddress). On an iPhone, use the Mac's address on the same Wi-Fi, e.g. http://192.168.1.20:8000, and start the server so it listens on the network.")
                }

                Section {
                    Button("Use the Simulator default") { address = HoloServerSettings.defaultAddress }
                }
            }
            .navigationTitle("Server address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let url = HoloServerSettings.url(from: address) {
                            HoloServerSettings.address = url.absoluteString
                        }
                        onSave()
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
        }
    }
}

#Preview("Server scans") {
    NavigationStack {
        ServerScansView()
    }
    .tint(Theme.doctorAccent)
}

#Preview("Address sheet") {
    ServerAddressSheet {}
        .tint(Theme.doctorAccent)
}
