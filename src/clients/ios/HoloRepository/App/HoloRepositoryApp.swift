//
//  HoloRepositoryApp.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//


import SwiftUI

@main
struct HoloRepositoryApp: App {
    @State private var appState = AppState.restored()

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "demoServerScans") {
                    DemoServerScreen(opensNewest: false)
                } else if UserDefaults.standard.string(forKey: "demoViewer") == "server" {
                    DemoServerScreen(opensNewest: true)
                } else {
                    RootView()
                }
                #else
                RootView()
                #endif
            }
            .environment(appState)
            .onOpenURL { url in appState.open(url) }
            .alert("Can't open this link", isPresented: Binding(get: { appState.linkError != nil },
                                                                 set: { if !$0 { appState.linkError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(appState.linkError ?? "")
            }
        }
    }
}

#if DEBUG
/// Debug builds only, for checking the viewer on a simulator or device without choosing a role
/// (`-appRole doctor` or `-appRole patient` opens that role's tabs, in any build):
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
            path = [.serverScan(newest, server: HoloServerSettings.address)]
        }
    }
}
#endif
