//
//  SettingsView.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import SwiftUI

/// Settings for both roles: the server address and switching role.
///
/// Patients see the server address too: their phone downloads their scan from the same server, and a phone
/// (unlike the Simulator) needs the computer's network address.
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var isEditingAddress = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        isEditingAddress = true
                    } label: {
                        LabeledContent("Server address") {
                            Text(appState.serverAddress)
                                .monospaced()
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .frame(minHeight: 44)
                    }
                    .tint(.primary)
                    .accessibilityHint("Changes the address of the HoloRepository server.")
                } header: {
                    Text("HoloRepository server")
                } footer: {
                    Text("Scans are downloaded from this server. Nothing is uploaded from this phone.")
                }

                Section {
                    LabeledContent("Current view", value: appState.role?.displayName ?? "None")
                    Button("Switch view") {
                        appState.role = nil
                    }
                    .frame(minHeight: 44)
                    .accessibilityHint("Goes back to choosing Doctor or Patient.")
                } header: {
                    Text("View")
                } footer: {
                    Text("Doctor and Patient are demo views, not accounts.")
                }
            }
            .navigationTitle("Settings")
            .sheet(isPresented: $isEditingAddress) {
                ServerAddressSheet()
                    .presentationDetents([.medium, .large])
            }
        }
    }
}

/// Edits the server address. The default suits the iOS Simulator; a phone needs the computer's network address.
struct ServerAddressSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""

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
                            appState.serverAddress = url.absoluteString
                        }
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
            .onAppear { address = appState.serverAddress }
        }
    }
}

#Preview("Settings, doctor") {
    SettingsView()
        .environment(AppState(role: .doctor))
        .tint(Theme.doctorAccent)
}

#Preview("Address sheet") {
    ServerAddressSheet()
        .environment(AppState(role: .doctor))
}
