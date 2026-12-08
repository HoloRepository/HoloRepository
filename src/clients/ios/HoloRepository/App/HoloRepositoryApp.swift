//
//  HoloRepositoryApp.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//


import SwiftUI

@main
struct HoloRepositoryApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "demoServerScans") {
                DemoServerScreen(opensNewest: false)
            } else if UserDefaults.standard.string(forKey: "demoViewer") == "server" {
                DemoServerScreen(opensNewest: true)
            } else {
                RootView()
                    .environment(appState)
            }
            #else
            RootView()
                .environment(appState)
            #endif
        }
    }
}

#if DEBUG
/// Debug builds only, for checking the viewer on a simulator or device without choosing a role:
/// - `-demoViewer server` opens the newest scan from the HoloRepository server
/// - `-demoServerScans YES` opens the list of scans from the server
private struct DemoServerScreen: View {
    let opensNewest: Bool
    @State private var path: [ImagingRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            ServerScansView()
                .imagingDestinations()
        }
        .tint(Theme.doctorAccent)
        .task {
            guard opensNewest, let client = HoloServerSettings.client,
                  let newest = try? await client.records().first(where: { $0.colouredMesh != nil }) else { return }
            path = [.serverScan(newest)]
        }
    }
}
#endif
