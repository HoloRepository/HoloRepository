//
//  DoctorTabView.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import SwiftUI

/// Bottom tabs for the doctor side of the app.
struct DoctorTabView: View {
    @State private var scansPath: [ImagingRoute] = []

    var body: some View {
        TabView {
            NavigationStack(path: $scansPath) {
                ServerScansView()
                    .imagingDestinations()
            }
            .tabItem { Label("Scans", systemImage: "cube") }
        }
        .tint(Theme.doctorAccent)
    }
}

#Preview {
    DoctorTabView()
        .environment(AppState(role: .doctor))
}
