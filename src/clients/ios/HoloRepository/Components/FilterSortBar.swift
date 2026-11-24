//
//  FilterSortBar.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// Filter button (left, with a count badge when filters are active) and Sort menu (right).
struct FilterSortBar<Sort: Hashable & Identifiable>: View {
    let activeFilterCount: Int
    let onFilter: () -> Void
    @Binding var sort: Sort
    let sortOptions: [Sort]
    let sortTitle: (Sort) -> String

    var body: some View {
        HStack {
            Button(action: onFilter) {
                HStack(spacing: Theme.Spacing.xs) {
                    Label("Filter", systemImage: "line.3.horizontal.decrease")
                    if activeFilterCount > 0 {
                        Text(activeFilterCount, format: .number)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.card)
                            .padding(.horizontal, Theme.Spacing.s - 2)
                            .padding(.vertical, 2)
                            .background(Theme.doctorAccent, in: Capsule())
                    }
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
            }
            .accessibilityLabel(activeFilterCount > 0 ? "Filter, \(activeFilterCount) active" : "Filter")

            Spacer(minLength: Theme.Spacing.m)

            Menu {
                Picker("Sort by", selection: $sort) {
                    ForEach(sortOptions) { option in
                        Text(sortTitle(option)).tag(option)
                    }
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .accessibilityLabel("Sort")
            .accessibilityValue(sortTitle(sort))
        }
    }
}
