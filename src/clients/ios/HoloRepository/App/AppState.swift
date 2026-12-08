//
//  AppState.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import Foundation
import Observation

/// Which side of the app is showing. A demo choice, not an account: the server has no accounts.
enum AppRole: String, Hashable, Sendable {
    case doctor
    case patient
}

/// App-wide state: the chosen role. `nil` shows the role picker.
@Observable
final class AppState {
    var role: AppRole?

    init(role: AppRole? = nil) {
        self.role = role
    }
}
