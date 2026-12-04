//
//  ServerScanViewerView.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import SwiftUI

/// Full-screen dark 3D viewer for one server record: downloads its coloured mesh, then shows it as one whole model.
/// The server's mesh has every organ in one piece, so organs can't be shown, hidden or named one by one yet.
struct ServerScanViewerView: View {
    let record: APIRecord

    private enum Phase: Equatable {
        case downloading
        case downloaded
        case failed(String)
    }

    @State private var bridge = ViewerBridge()
    @State private var phase: Phase = .downloading

    var body: some View {
        ZStack(alignment: .top) {
            Theme.viewerBackground
                .ignoresSafeArea()

            // Created straight away, so the page and NiiVue start while the mesh downloads.
            ModelWebView(bridge: bridge, accessibilityText: "3D model of server scan \(record.shortID)")
                .ignoresSafeArea()
                .overlay { status }

            header
        }
        // The viewer is always dark, whatever the phone's setting.
        .environment(\.colorScheme, .dark)
        .navigationTitle("3D viewer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.viewerBackground, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Spacer()
                Button {
                    bridge.resetView()
                } label: {
                    Label("Reset view", systemImage: "arrow.counterclockwise")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(!isShowing)
            }
        }
        .toolbarColorScheme(.dark, for: .bottomBar)
        .task { await download() }
    }

    private var isShowing: Bool {
        phase == .downloaded && bridge.loadedCaseID == record.id && bridge.loadError == nil
    }

    @ViewBuilder
    private var status: some View {
        if case .failed(let message) = phase {
            failure(message)
        } else if let error = bridge.loadError, phase == .downloaded {
            failure(error)
        } else if phase == .downloading {
            ProgressView("Downloading 3D model…")
        } else if bridge.loadedCaseID != record.id {
            ProgressView("Loading 3D model…")
        }
    }

    private func failure(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Can't show this scan", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try again") { Task { await download() } }
                .buttonStyle(.borderedProminent)
        }
        .background(Theme.viewerBackground)
    }

    private var header: some View {
        VStack(spacing: Theme.Spacing.xs) {
            Text("Scan \(record.shortID)")
                .font(.headline)
                .monospacedDigit()
            Text("From the HoloRepository server · whole model")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.top, Theme.Spacing.s)
        .accessibilityElement(children: .combine)
    }

    private func download() async {
        phase = .downloading
        guard let client = HoloServerSettings.client else {
            phase = .failed(HoloServerError.invalidAddress.localizedDescription)
            return
        }
        do {
            let meshName = try await ServerFileCache.mesh(for: record, using: client)
            phase = .downloaded
            bridge.loadServerMesh(caseID: record.id, meshName: meshName)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}
