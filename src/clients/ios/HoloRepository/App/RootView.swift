//
//  RootView.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import SwiftUI

/// Shows the role picker until a role is chosen, then that role's tabs.
struct RootView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        switch appState.role {
        case nil:
            RoleChoiceView()
        case .doctor:
            DoctorTabView()
        case .patient:
            PatientTabView()
        }
    }
}

#Preview("Role picker") {
    RootView()
        .environment(AppState())
}

#Preview("Doctor") {
    RootView()
        .environment(AppState(role: .doctor))
}

#Preview("Patient") {
    RootView()
        .environment(AppState(role: .patient))
}
