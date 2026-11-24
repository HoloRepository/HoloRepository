//
//  FilterChipBar.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// Filter chips in a horizontally scrolling row. Selected chip in the doctor accent, others neutral.
/// Chips never truncate at large text sizes: the row scrolls instead.
struct FilterChipBar<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    /// Read after the title by VoiceOver, e.g. "3 tasks".
    var accessibilityValue: (Option) -> String = { _ in "" }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(options) { option in
                    chip(option)
                }
            }
            .padding(.vertical, Theme.Spacing.xs)
        }
        // Lets the chips scroll edge to edge while lining up with the content.
        .scrollClipDisabled()
    }

    private func chip(_ option: Option) -> some View {
        let isSelected = option == selection
        return Button {
            selection = option
        } label: {
            Text(title(option))
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Theme.doctorAccent : .primary)
                .padding(.horizontal, Theme.Spacing.m)
                .frame(minHeight: 44)
                .background(isSelected ? Theme.doctorAccent.opacity(0.15) : Theme.card, in: Capsule())
                .overlay(Capsule().stroke(isSelected ? Theme.doctorAccent : Theme.cardBorder, lineWidth: 1))
                .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title(option))
        .accessibilityValue(accessibilityValue(option))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
