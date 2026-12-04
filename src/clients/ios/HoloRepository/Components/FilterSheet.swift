//
//  FilterSheet.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// The frame of a list's Filter sheet: a form with Clear (left) and Apply (right).
/// Each list supplies its own sections.
struct FilterSheet<Content: View>: View {
    let title: String
    let onClear: () -> Void
    let onApply: () -> Void
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                content
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") {
                        onClear()
                        dismiss()
                    }
                    .accessibilityLabel("Clear all filters")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        onApply()
                        dismiss()
                    }
                    .accessibilityLabel("Apply filters")
                }
            }
        }
        .tint(Theme.doctorAccent)
    }
}
