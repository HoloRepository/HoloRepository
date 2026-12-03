//
//  PlaceholderModelNote.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import SwiftUI

/// Says that the 3D view is showing the placeholder shapes, not a model made from the scan.
/// Shown whenever the viewer falls back to the placeholder (mock studies have no mesh), like the
/// Windows client's "Offline demo" label, so nobody mistakes the example for a real patient's anatomy.
struct PlaceholderModelNote: View {
    let text: String

    var body: some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.subheadline)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.button))
        .padding(.horizontal, Theme.Spacing.m)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Example model. \(text)")
    }
}

#Preview {
    PlaceholderModelNote(text: "Sample shapes, not this patient's scan.")
        .padding()
        .background(Theme.viewerBackground)
        .environment(\.colorScheme, .dark)
}
