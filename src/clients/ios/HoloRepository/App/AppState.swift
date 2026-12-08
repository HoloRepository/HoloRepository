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

    /// A scan link opened from outside the app (a holorepository:// link), waiting for a role's tabs to open it.
    /// Kept while the role picker shows, so the link opens once a role is chosen.
    var pendingLink: ScanLink?
    /// Why the last link couldn't be opened, shown in an alert.
    var linkError: String?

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
        let state = AppState(restoring: .standard)
        #if DEBUG
        // Debug builds: -demoScanLink <link> opens that link as if it had been opened from outside the app.
        if let text = UserDefaults.standard.string(forKey: "demoScanLink") {
            state.open(text)
        }
        #endif
        return state
    }

    /// Opens a link from outside the app (`onOpenURL`), e.g. holorepository://record/<id>?server=….
    func open(_ url: URL) {
        open(url.absoluteString)
    }

    private func open(_ text: String) {
        guard let link = ScanLink.parse(text) else {
            linkError = "This link isn't a HoloRepository scan link, so it can't be opened. Ask for a new QR code or link."
            return
        }
        linkError = nil
        pendingLink = link
    }
}
