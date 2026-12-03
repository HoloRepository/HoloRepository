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
            } else if let studyId = UserDefaults.standard.string(forKey: "demoViewer") {
                DemoViewerScreen(studyId: studyId)
                    .environment(appState)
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
/// Debug builds only, for checking the viewer on a simulator or device without signing in:
/// - `-demoViewer s-001` opens that study's 3D viewer as the demo doctor (authorisation still applies)
/// - `-demoViewer server` opens the newest scan from the HoloRepository server
/// - `-demoServerScans YES` opens the list of scans from the server
private struct DemoViewerScreen: View {
    let studyId: String
    @Environment(AppState.self) private var appState
    @State private var records = PatientsModel()

    var body: some View {
        NavigationStack {
            if records.hasLoaded {
                StudyViewerView(studyId: studyId, records: records)
            } else {
                ProgressView()
            }
        }
        .tint(Theme.doctorAccent)
        .onAppear {
            guard !records.hasLoaded else { return }
            let doctor = appState.dataService.demoUser(for: .doctor)
            records.load(from: appState.dataService, reportStore: appState.reportStore,
                         noteStore: appState.noteStore, doctorId: doctor.id)
        }
    }
}

private struct DemoServerScreen: View {
    let opensNewest: Bool
    @State private var path: [ImagingRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            ServerScansView()
                .navigationDestination(for: ImagingRoute.self) { route in
                    if case .serverScan(let record) = route {
                        ServerScanViewerView(record: record)
                    }
                }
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
