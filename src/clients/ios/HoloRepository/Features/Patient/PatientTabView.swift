//
//  PatientTabView.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import SwiftUI

/// Bottom tabs for the patient side of the app. Teal tint, rounded text.
struct PatientTabView: View {
    @State private var contentModel = PatientContentModel()

    var body: some View {
        TabView {
            MyScansView(model: contentModel)
                .tabItem { Label("My scans", systemImage: "cube") }
        }
        .patientStyle()
    }
}

#Preview {
    PatientTabView()
        .environment(AppState(role: .patient))
}
