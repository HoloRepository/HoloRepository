//
//  OpenPendingScanLink.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import SwiftUI

extension View {
    /// Opens `AppState.pendingLink` (a holorepository:// link opened from outside the app) once this role's tabs
    /// show: finds the record on the server, then calls `onOpen` with it and that server's address. Shows progress meanwhile, and an alert if the
    /// server doesn't have the scan or can't be reached.
    func opensPendingScanLinks(_ onOpen: @escaping (APIRecord, String) -> Void) -> some View {
        modifier(OpenPendingScanLink(onOpen: onOpen))
    }
}

private struct OpenPendingScanLink: ViewModifier {
    let onOpen: (APIRecord, String) -> Void

    @Environment(AppState.self) private var appState
    @State private var isOpening = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isOpening {
                    ProgressView("Opening the scan…")
                        .padding(Theme.Spacing.l)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                }
            }
            // Runs again for each new link; a newer link cancels the one being opened.
            .task(id: appState.pendingLink) {
                guard let link = appState.pendingLink else { return }
                isOpening = true
                let result = await ScanLinkResolver.resolve(link, appState: appState)
                guard !Task.isCancelled else { return }
                isOpening = false
                appState.pendingLink = nil
                switch result {
                case .success(let found): onOpen(found.record, found.serverAddress)
                case .failure(let failure): appState.linkError = failure.message
                }
            }
    }
}
