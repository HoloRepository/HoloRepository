//
//  PatientTabView.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import SwiftUI

/// The patient tabs, in order.
enum PatientTab: Hashable {
    case myScans, scanQR, settings
}

/// Bottom tabs for the patient side of the app: My scans, Scan QR, Settings. Teal tint, rounded text.
struct PatientTabView: View {
    @State private var selection: PatientTab = .myScans
    @Environment(AppState.self) private var appState
    @State private var openedScans = OpenedScansStore()

    var body: some View {
        TabView(selection: $selection) {
            MyScansView(store: openedScans) { selection = .scanQR }
                .tabItem { Label("My scans", systemImage: "cube") }
                .tag(PatientTab.myScans)

            ScanQRView(role: .patient) { record in
                openedScans.add(record, serverAddress: appState.serverAddress)
                selection = .myScans
            }
            .tabItem { Label("Scan QR", systemImage: "qrcode.viewfinder") }
            .tag(PatientTab.scanQR)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
                .tag(PatientTab.settings)
        }
        .patientStyle()
        #if DEBUG
        .task {
            guard let link = ScanLinkResolver.takeDemoLink(),
                  case .success(let record) = await ScanLinkResolver.resolve(link, appState: appState) else { return }
            openedScans.add(record, serverAddress: appState.serverAddress)
        }
        #endif
    }
}

#Preview {
    PatientTabView()
        .environment(AppState(role: .patient))
}
