//
//  RoleChoiceView.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import SwiftUI

/// First screen: choose the doctor or the patient side of the app. A demo choice, not a sign-in: the server has
/// no accounts, so it is labelled that way.
struct RoleChoiceView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    Text("Choose a view to try")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)

                    RoleCard(role: .doctor, systemImage: "stethoscope", tint: Theme.doctorAccent,
                             text: "Open scans from the HoloRepository server in 2D and 3D, and show a scan to a patient with a QR code.") {
                        appState.role = .doctor
                    }

                    RoleCard(role: .patient, systemImage: "person", tint: Theme.patientAccent,
                             text: "Scan the QR code your doctor shows you, then look at your scan in 3D.") {
                        appState.role = .patient
                    }

                    Label {
                        Text("This is a demo choice, not a sign-in. The server has no accounts, so anyone can choose either view. You can switch in Settings.")
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .padding(Theme.Spacing.m)
            }
            .background(Theme.background)
            .navigationTitle("HoloRepository")
        }
    }
}

/// One role as a large tappable card.
private struct RoleCard: View {
    let role: AppRole
    let systemImage: String
    let tint: Color
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                Image(systemName: systemImage)
                    .font(.title2)
                    .foregroundStyle(tint)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text(role.displayName)
                        .font(.headline)
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .cardStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(role.displayName). \(text)")
        .accessibilityHint("Opens the \(role.displayName.lowercased()) view.")
    }
}

#Preview {
    RoleChoiceView()
        .environment(AppState())
}
