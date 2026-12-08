//
//  ScanQRView.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import SwiftUI

/// The Scan QR tab for both roles: reads a scan link, then finds that record on the server. If the link names a
/// server, that server is used and saved in Settings, so a phone can reach a computer it hasn't been set up for.
struct ScanQRView: View {
    let role: AppRole
    /// Called with the record once the server has it.
    let onOpen: (APIRecord) -> Void

    @Environment(AppState.self) private var appState
    @State private var isLooking = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            QRScannerView(instructions: instructions) { link in
                guard !isLooking else { return }
                Task { await open(link) }
            }
            .disabled(isLooking)
            .overlay {
                if isLooking {
                    ProgressView("Finding the scan…")
                        .padding(Theme.Spacing.l)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                }
            }
            .navigationTitle("Scan QR")
            .alert("Can't open this scan", isPresented: Binding(get: { failure != nil },
                                                                 set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    private var instructions: String {
        switch role {
        case .doctor: "Scan the QR code for a scan, e.g. from the HoloRepository computer, to open it in the viewer."
        case .patient: "Scan the QR code your doctor shows you. Your scan is then saved in My scans on this phone."
        }
    }

    private func open(_ link: ScanLink) async {
        isLooking = true
        defer { isLooking = false }
        switch await ScanLinkResolver.resolve(link, appState: appState) {
        case .success(let record): onOpen(record)
        case .failure(let error): failure = error.message
        }
    }
}

/// Finds a scan link's record on the server. Used by Scan QR (and, in debug builds, `-demoScanLink`).
enum ScanLinkResolver {
    struct Failure: Error {
        let message: String
    }

    /// Uses the link's server if it names one, else the saved address; once the record is found there, that
    /// server is saved in Settings.
    static func resolve(_ link: ScanLink, appState: AppState) async -> Result<APIRecord, Failure> {
        let address = link.serverAddress ?? appState.serverAddress
        guard let url = HoloServerSettings.url(from: address) else {
            return .failure(Failure(message: HoloServerError.invalidAddress.localizedDescription))
        }
        do {
            guard let record = try await HoloServerClient(baseURL: url).record(id: link.recordID) else {
                return .failure(Failure(message: "The server at \(url.absoluteString) doesn't have this scan. It may have been deleted, or the code may be for a different server."))
            }
            if url.absoluteString != appState.serverAddress {
                appState.serverAddress = url.absoluteString
            }
            return .success(record)
        } catch {
            return .failure(Failure(message: "\(error.localizedDescription)\n\nServer: \(url.absoluteString)"))
        }
    }

    #if DEBUG
    /// Debug builds: `-demoScanLink <link>` opens that link as if it had been scanned, once per launch.
    static func takeDemoLink() -> ScanLink? {
        guard !demoLinkTaken, let text = UserDefaults.standard.string(forKey: "demoScanLink") else { return nil }
        demoLinkTaken = true
        return ScanLink.parse(text)
    }

    private static var demoLinkTaken = false
    #endif
}

#Preview {
    ScanQRView(role: .patient) { _ in }
        .environment(AppState(role: .patient))
        .patientStyle()
}
