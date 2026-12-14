//
//  PatientStyle.swift
//
//
//  Created by Ng Xin Ning on 21/11/2026.
//

import SwiftUI

/// The patient app's look: teal tint and rounded text, at the phone's own Dynamic Type size.
private struct PatientStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .tint(Theme.patientAccent)
            .fontDesign(.rounded)
    }
}

extension View {
    /// Apply once on the patient tab view (and on previews of patient screens).
    func patientStyle() -> some View { modifier(PatientStyle()) }
}
