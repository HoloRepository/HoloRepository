//
//  DoctorTabView.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import SwiftUI

/// The doctor tabs, in order.
enum DoctorTab: Hashable {
    case scans, scanQR, videoMeeting, reports, settings
}

/// Bottom tabs for the doctor side of the app: Scans, Scan QR, Video Meeting, Reports, Settings.
/// Video Meeting and Reports aren't built yet and say so.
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
            ScanQRView(role: .doctor) { record, server in
                selection = .scans
                scansPath = [.serverScan(record, server: server)]
            }
            .tabItem { Label("Scan QR", systemImage: "qrcode.viewfinder") }
            .tag(DoctorTab.scanQR)

            ComingSoonView(title: "Video Meeting", systemImage: "video",
                           description: "Video meetings with patients and colleagues will be available here. This isn't ready yet.")
                .tabItem { Label("Video Meeting", systemImage: "video") }
                .tag(DoctorTab.videoMeeting)

            ComingSoonView(title: "Reports", systemImage: "doc.text",
                           description: "Clinical reports for your scans will be available here. This isn't ready yet.")
                .tabItem { Label("Reports", systemImage: "doc.text") }
                .tag(DoctorTab.reports)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
                .tag(DoctorTab.settings)
        }
        .tint(Theme.doctorAccent)
        // A holorepository:// link opens the scan in the viewer, in the Scans tab.
        .opensPendingScanLinks { record, server in
            selection = .scans
            scansPath = [.serverScan(record, server: server)]
        }
    }
}

#Preview {
    DoctorTabView()
        .environment(AppState(role: .doctor))
}
