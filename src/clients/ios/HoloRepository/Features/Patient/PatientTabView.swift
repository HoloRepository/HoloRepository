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
    @State private var contentModel = PatientContentModel()

    var body: some View {
        TabView(selection: $selection) {
            MyScansView(model: contentModel)
                .tabItem { Label("My scans", systemImage: "cube") }
                .tag(PatientTab.myScans)

            NavigationStack {
                ContentUnavailableView("Scan QR", systemImage: "qrcode.viewfinder",
                                       description: Text("Opening your scan by QR code is next."))
                    .navigationTitle("Scan QR")
            }
            .tabItem { Label("Scan QR", systemImage: "qrcode.viewfinder") }
            .tag(PatientTab.scanQR)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
                .tag(PatientTab.settings)
        }
        .patientStyle()
    }
}

#Preview {
    PatientTabView()
        .environment(AppState(role: .patient))
}
