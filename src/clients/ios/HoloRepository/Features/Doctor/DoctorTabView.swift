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
    @Environment(AppState.self) private var appState
    @State private var selection: DoctorTab = .scans
    @State private var scansPath: [ImagingRoute] = []

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack(path: $scansPath) {
                ServerScansView()
                    .imagingDestinations()
                    // The viewer hides the tab bar itself too, but not when it's pushed while the tab is changing
                    // (after Scan QR).
                    .toolbar(scansPath.isEmpty ? .automatic : .hidden, for: .tabBar)
            }
            .tabItem { Label("Scans", systemImage: "cube") }
            .tag(DoctorTab.scans)

            // A scanned scan opens in the Scans tab, so the camera stops and Back returns to the list.
            ScanQRView(role: .doctor) { record in
                selection = .scans
                scansPath = [.serverScan(record)]
            }
            .tabItem { Label("Scan QR", systemImage: "qrcode.viewfinder") }
            .tag(DoctorTab.scanQR)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
                .tag(DoctorTab.settings)
        }
        .tint(Theme.doctorAccent)
        #if DEBUG
        .task {
            guard let link = ScanLinkResolver.takeDemoLink(),
                  case .success(let record) = await ScanLinkResolver.resolve(link, appState: appState) else { return }
            scansPath = [.serverScan(record)]
        }
        #endif
    }
}

#Preview {
    DoctorTabView()
        .environment(AppState(role: .doctor))
}
