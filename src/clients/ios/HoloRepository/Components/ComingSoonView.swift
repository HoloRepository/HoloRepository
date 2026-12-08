//
//  ComingSoonView.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import SwiftUI

/// A tab for a feature that isn't built yet: its name, an icon and one or two plain sentences. No sample content.
struct ComingSoonView: View {
    let title: String
    let systemImage: String
    let description: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("Coming soon", systemImage: systemImage)
            } description: {
                Text(description)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
            .navigationTitle(title)
        }
    }
}

#Preview {
    ComingSoonView(title: "Reports", systemImage: "doc.text",
                   description: "Clinical reports for each scan will appear here.")
}
