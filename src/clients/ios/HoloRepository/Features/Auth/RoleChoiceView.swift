//
//  RoleChoiceView.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import SwiftUI

/// First screen: choose the doctor or the patient side of the app.
struct RoleChoiceView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        appState.role = .doctor
                    } label: {
                        Label("Doctor", systemImage: "stethoscope")
                            .frame(minHeight: 44)
                    }
                    Button {
                        appState.role = .patient
                    } label: {
                        Label("Patient", systemImage: "person")
                            .frame(minHeight: 44)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("HoloRepository")
        }
        .tint(Theme.doctorAccent)
    }
}

#Preview {
    RoleChoiceView()
        .environment(AppState())
}
