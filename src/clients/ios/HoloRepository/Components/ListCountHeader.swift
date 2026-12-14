//
//  ListCountHeader.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// A modest screen title with a count beside it, e.g. "Patients · 7 patients".
struct ListCountHeader: View {
    let title: String
    let count: Int
    /// e.g. "patient"; "s" is added for other counts unless `pluralNoun` is given.
    let noun: String
    var pluralNoun: String? = nil

    private var countText: String {
        "\(count) \(count == 1 ? noun : (pluralNoun ?? noun + "s"))"
    }

    var body: some View {
        (Text(title).font(.title2.weight(.semibold))
            + Text("  · \(countText)")
                .font(.subheadline)
                .foregroundStyle(.secondary))
            .padding(.top, Theme.Spacing.s)
            .accessibilityLabel("\(title), \(countText)")
            .accessibilityAddTraits(.isHeader)
    }
}

#Preview {
    ListCountHeader(title: "Patients", count: 7, noun: "patient")
        .padding()
}
