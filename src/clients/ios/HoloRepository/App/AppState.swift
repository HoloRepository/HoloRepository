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

    var displayName: String {
        switch self {
        case .doctor: "Doctor"
        case .patient: "Patient"
        }
    }
}

/// App-wide state: the chosen role and the server address, both saved on the phone. No user or sign-in state.
@Observable
final class AppState {
    static let roleKey = "appRole"

    /// `nil` shows the role picker.
    var role: AppRole? {
        didSet { if persists { UserDefaults.standard.set(role?.rawValue, forKey: Self.roleKey) } }
    }

    /// The HoloRepository server, e.g. "http://127.0.0.1:8000". Screens reload when it changes.
    var serverAddress: String {
        didSet { if persists { HoloServerSettings.address = serverAddress } }
    }

    @ObservationIgnored private let persists: Bool

    /// For previews: nothing is read from or saved to the phone.
    init(role: AppRole? = nil, serverAddress: String = HoloServerSettings.defaultAddress) {
        self.role = role
        self.serverAddress = serverAddress
        persists = false
    }

    private init(restoring defaults: UserDefaults) {
        role = defaults.string(forKey: Self.roleKey).flatMap(AppRole.init(rawValue:))
        serverAddress = HoloServerSettings.address
        persists = true
    }

    /// The role and address saved on this phone.
    static func restored() -> AppState {
        AppState(restoring: .standard)
    }
}
