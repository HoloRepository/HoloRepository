//
//  PatientContentModel.swift
//
//
//  Created by Ng Xin Ning on 21/11/2026.
//

import Foundation
import Observation

/// One scan the patient may open: a CT study with its 3D model.
struct PatientScan: Identifiable, Hashable {
    let study: Study
    let studyModel: StudyModel

    var id: String { study.id }
}

/// The scans the patient app shows. Empty until scans opened by QR code are wired in.
@Observable
final class PatientContentModel {
    /// Newest first.
    private(set) var scans: [PatientScan] = []

    func scan(studyId: String) -> PatientScan? {
        scans.first { $0.study.id == studyId }
    }
}
