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
    @State private var myScansPath: [OpenedScan] = []

    var body: some View {
        TabView(selection: $selection) {
            MyScansView(store: openedScans, path: $myScansPath) { selection = .scanQR }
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
        // A holorepository:// link saves the scan in My scans, then opens it.
        .opensPendingScanLinks { record in
            openedScans.add(record, serverAddress: appState.serverAddress)
            selection = .myScans
            if let scan = openedScans.scan(id: record.id) { myScansPath = [scan] }
        }
    }
}

#Preview {
    PatientTabView()
        .environment(AppState(role: .patient))
}
