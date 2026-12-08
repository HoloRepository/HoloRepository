//
//  DoctorTabView.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import SwiftUI

/// The doctor tabs, in order.
enum DoctorTab: Hashable {
    case scans, scanQR, settings
}

/// Bottom tabs for the doctor side of the app: Scans, Scan QR, Settings.
struct DoctorTabView: View {
    @State private var selection: DoctorTab = .scans
    @State private var scansPath: [ImagingRoute] = []

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack(path: $scansPath) {
                ServerScansView()
                    .imagingDestinations()
            }
            .tabItem { Label("Scans", systemImage: "cube") }
            .tag(DoctorTab.scans)

            NavigationStack {
                ContentUnavailableView("Scan QR", systemImage: "qrcode.viewfinder",
                                       description: Text("Opening scans by QR code is next."))
                    .navigationTitle("Scan QR")
            }
            .tabItem { Label("Scan QR", systemImage: "qrcode.viewfinder") }
            .tag(DoctorTab.scanQR)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
                .tag(DoctorTab.settings)
        }
        .tint(Theme.doctorAccent)
    }
}

#Preview {
    DoctorTabView()
        .environment(AppState(role: .doctor))
}
