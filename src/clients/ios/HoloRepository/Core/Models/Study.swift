//
//  Study.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import Foundation

/// Imaging modality. CT only for now: the daemon segments CT with NVIDIA NV-Segment-CT.
/// Kept as a type so other modalities can be added later.
enum Modality: String, Codable, Hashable, Sendable {
    case ct
}

/// Where a clinician is in looking through a scan. Separate from the report's status:
/// a reviewed scan can still have a report waiting for approval.
enum StudyReviewStatus: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case needsReview
    case inReview
    case reviewed

    var id: Self { self }

    var displayName: String {
        switch self {
        case .needsReview: "Needs review"
        case .inReview: "In review"
        case .reviewed: "Reviewed"
        }
    }
}

/// One imaging study (scan) for a patient. Every study has a 3D model (`StudyModel`).
struct Study: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let patientId: String
    let modality: Modality
    let bodyPart: String
    let date: Date
    let description: String
    /// Plain-language name for the patient app, e.g. "Scan of your tummy".
    let patientFriendlyName: String?
    /// One or two plain sentences for the patient app.
    let patientDescription: String?
    /// Clinician review of the scan itself (not the report).
    let reviewStatus: StudyReviewStatus
    /// Lowercase region used for filtering, e.g. "abdomen", "chest".
    let bodyRegion: String
}

// MARK: - Display helpers

extension Modality {
    /// Used in scan names such as "CT abdomen".
    var displayName: String {
        switch self {
        case .ct: "CT"
        }
    }
}

extension Study {
    /// Name shown to patients; falls back to the clinical description.
    var patientName: String { patientFriendlyName ?? description }
}
