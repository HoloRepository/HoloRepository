//
//  ListSearchField.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// Full-width rounded search field with a clear button, for list screens (Patients, Scans).
struct ListSearchField: View {
    @Binding var text: String
    let prompt: String
    /// Read by VoiceOver, e.g. "Search patients".
    let accessibilityLabel: String

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .accessibilityLabel(accessibilityLabel)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(minHeight: 44)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().stroke(Theme.cardBorder, lineWidth: 1))
    }
}

#Preview {
    @Previewable @State var text = ""
    ListSearchField(text: $text, prompt: "Search name, patient ID or scan", accessibilityLabel: "Search patients")
        .padding()
}
