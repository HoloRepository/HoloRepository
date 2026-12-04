//
//  ClinicalNote.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import Foundation

/// A clinician's free-text note on a patient. Never shown to patients.
struct ClinicalNote: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let patientId: String
    let text: String
    let createdAt: Date
    /// e.g. "Dr Sarah Smith".
    let author: String
}
